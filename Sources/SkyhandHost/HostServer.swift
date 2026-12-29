import AppKit
import CoreMedia
import Foundation
import Network
import RemoteMedia
import RemoteProtocol

/// One capture → encode pipeline, alive while a client is connected.
final class StreamSession: @unchecked Sendable {
    let source: FrameSource
    let encoder: VideoEncoder
    private(set) var config: StreamConfig

    /// `--test-pattern` pretends to have two displays (so display switching can be tested anywhere).
    static func displayInfos(options: HostOptions) async throws -> [DisplayInfo] {
        if options.testPattern {
            return [DisplayInfo(index: 0, name: "Test pattern", width: options.testPatternSize.width,
                                height: options.testPatternSize.height, isMain: true),
                    DisplayInfo(index: 1, name: "Test pattern 2", width: 1024, height: 768, isMain: false)]
        }
        return try await ScreenCaptureSource.displayInfos()
    }

    init(options: HostOptions, transport: Transport, displayIndex: Int, windowID: UInt32? = nil) async throws {
        let source: FrameSource
        let displays = (try? await Self.displayInfos(options: options)) ?? []
        let index = displays.indices.contains(displayIndex) ? displayIndex : 0
        var window: MacWindow?
        if let windowID, !options.testPattern {
            let w = try await WindowCaptureSource(windowID: windowID, scale: options.scale, fps: options.fps)
            window = w.info
            source = w
        } else if options.testPattern {
            let size = index == 0 ? options.testPatternSize : (width: 1024, height: 768)
            source = TestPatternSource(width: size.width, height: size.height, fps: options.fps)
        } else {
            source = try await ScreenCaptureSource(displayIndex: index, scale: options.scale, fps: options.fps)
        }
        self.source = source
        self.encoder = try VideoEncoder(width: source.pixelWidth, height: source.pixelHeight,
                                        codec: options.codec, fps: options.fps, bitrateMbps: options.bitrateMbps)
        let udp = transport == .udp
        self.config = StreamConfig(width: source.pixelWidth, height: source.pixelHeight,
                                   pointWidth: source.pointSize.width, pointHeight: source.pointSize.height,
                                   fps: options.fps, codec: options.codec, transport: transport,
                                   udpPort: udp ? Int(options.port) : nil,
                                   fecGroupSize: udp ? options.fecGroupSize : nil, hostName: HostIdentity.name,
                                   displays: displays, displayIndex: index)
        self.config.window = window
    }

    func start(onEncoded: @escaping (EncodedFrame) -> Void, onStopped: @escaping (Error?) -> Void) async throws {
        encoder.onEncoded = onEncoded
        source.onStopped = onStopped
        source.onFrame = { [encoder, pace, weak source] pixelBuffer, time in
            guard pace.takes(late: { [weak source] in source?.repeatLastFrame() }) else { return }
            encoder.encode(pixelBuffer, captureTime: time)
        }
        try await source.start()
    }

    let pace = FramePace()

    func requestKeyframe() {
        encoder.requestKeyframe()
        source.repeatLastFrame()
    }

    func stop() async {
        source.onFrame = nil
        await source.stop()
        encoder.invalidate()
    }
}

/// Lets fewer pictures through while the phone shows the screen small.
final class FramePace: @unchecked Sendable {
    private let lock = NSLock()
    private var interval: TimeInterval = 0
    private var last: TimeInterval = 0
    private var waiting = false

    func set(fps: Int?) {
        lock.lock(); defer { lock.unlock() }
        interval = fps.map { 1 / Double(min(60, max(1, $0))) } ?? 0
    }

    /// `late` shows the newest picture again once its time has come: pictures only arrive when something
    /// changes, so the last one must not be the one that was left out.
    func takes(late: @escaping @Sendable () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        let left = interval - (now - last)
        guard interval > 0, left > 0.002 else { last = now; return true }
        if !waiting {
            waiting = true
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + left) {
                self.lock.lock(); self.waiting = false; self.lock.unlock()
                late()
            }
        }
        return false
    }
}

/// Accepts one client at a time (a new connection replaces the old one).
///
/// TCP: authenticated handshake (paired devices only), stream config, keyframe requests, ping
/// (and video/input when the client asks for TCP).
/// UDP (same port): video fragments with FEC → client; MAC'd input + loss/RTT feedback → host.
final class HostServer: @unchecked Sendable {
    struct Status: Equatable {
        var deviceName: String?
        var transport: Transport?
        var fps: Double = 0
        var mbps: Double = 0
        var lastError: String?
        /// How the connected phone reaches this Mac.
        var route: Route?
    }

    enum Route: Equatable {
        case lan, tailscale, internet, relay

        static func of(_ conn: MessageConnection) -> Route {
            if conn.preamble != nil { return .relay }
            var host = conn.remoteDescription
            if let colon = host.lastIndex(of: ":") { host = String(host[..<colon]) }
            let p = host.split(separator: ".").compactMap { Int($0) }
            if p.count == 4, p[0] == 100, (64...127).contains(p[1]) { return .tailscale }
            return SkyhandRelay.isPrivate(host) ? .lan : .internet
        }
    }

    let options: HostOptions
    let state: HostState
    private let codes: PairingCodes
    private let power: PowerManager
    /// Called on the main queue whenever the connection status changes (and every 5 s while streaming).
    var onStatus: ((Status) -> Void)?
    /// Called on the main queue when a device pairs.
    var onPaired: ((String) -> Void)?
    /// Asks the person at the Mac whether a device pairing through iCloud for the first time may connect
    /// (name, key fingerprint, the device connected now, answer). Called on the main queue. nil: refuse.
    var askApproval: ((String, String, String?, @escaping (Bool) -> Void) -> Void)?
    /// Takes that question down again (main queue).
    var cancelApproval: (() -> Void)?
    var serverQueue: DispatchQueue { queue }
    let queue = DispatchQueue(label: "skyhand.server", qos: .userInteractive)
    private var listener: NWListener?
    private var udpListener: NWListener?
    private var statsTimer: DispatchSourceTimer?
    private let injector = InputInjector()
    private let apps = MainActor.assumeIsolated { AppManager() }
    let clipboard = MainActor.assumeIsolated { ClipboardSync() }
    private var extrasTimer: DispatchSourceTimer?
    private var lastStatusSent = Date.distantPast
    /// The colours of the desktop picture, read again each time a device connects.
    private var light: MacLight?
    private var lastMissingSent: [String] = []
    /// The connected phone's key: when it is unpaired on the Mac, the live session ends within a second.
    private(set) var clientDeviceKey: Data?
    private var videoPaused = false { didSet { if videoPaused != oldValue { videoPausedAt = videoPaused ? Date() : nil } } }
    private var videoPausedAt: Date?
    /// Last time the phone said anything over the control channel (it pings once a second).
    private var lastHeard = Date()
    /// The phone shows the screen small and asked for fewer pictures.
    private var videoPace: Int?
    /// This connection only answers or fetches something (no video, no screen wake, no lock when it goes).
    private(set) var servicesOnly = false
    /// The phone has not asked for the screen yet: it is only in the agent chats.
    private var screenLater = false
    /// The Mac was about to lock itself because the phone was gone when this device came.
    private var lockOwed = false
    /// Live Preview: the window being streamed instead of the whole display.
    private var windowID: UInt32?
    /// Read from the bridge's queue: whether a phone is connected, and when it last sent input.
    let shared = SharedFlags()
    final class SharedFlags: @unchecked Sendable {
        private let lock = NSLock()
        private var _connected = false
        private var _lastInput = Date.distantPast
        var connected: Bool { get { lock.lock(); defer { lock.unlock() }; return _connected }
                              set { lock.lock(); _connected = newValue; lock.unlock() } }
        var lastInput: Date { get { lock.lock(); defer { lock.unlock() }; return _lastInput }
                              set { lock.lock(); _lastInput = newValue; lock.unlock() } }
    }
    private var audio: AudioCapture?   // only touched on `queue`
    private lazy var portMapper = PortMapper(port: options.port)
    /// The port the router opened for us, if any (read-only, for Settings). Set up in `start()`.
    var portMapping: PortMapper.Mapping? { portMapper.mapping }
    private var leavingOnPurpose = false
    private var lockWork: DispatchWorkItem?
    private let files = FileService()   // only touched on `queue`
    private(set) lazy var watch: ScreenWatch = {
        let w = ScreenWatch(stateDirectory: state.directory)
        w.onCount = { [weak self] n in self?.queue.async { self?.sendService(.watchState(count: n)) } }
        return w
    }()

    // Everything below is only touched on `queue`.
    private(set) var client: MessageConnection?
    private(set) var authenticated = false
    /// The current client proved it holds the iCloud code and waits for "Allow" on the Mac.
    private var awaitingApproval = false
    /// One question on screen at a time; the number tells a stale answer from the current one.
    private var approvalBusy = false
    private var approvalToken = 0
    /// Devices answered "Don't Allow": not asked about again for 10 minutes.
    private var declined: [Data: Date] = [:]
    private var handshake: HostHandshake?
    private var keys: SessionKeys?
    private(set) var deviceName: String?
    private var status = Status()
    private var transport: Transport = .tcp
    private var displayIndex = 0
    private var session: StreamSession?
    private var stats = (frames: 0, bytes: 0, dropped: 0, since: Date())

    // TCP video
    private var dropping = false
    private var keyframeRequestedWhileDropping = false
    /// TCP sessions: bitrate follows the socket backlog (the relay over cellular, mostly).
    private var tcpRate: TCPBitrateController?
    private var tcpRttMs: Double?
    private var lastTcpPing = Date.distantPast

    // UDP
    private var sessionID: SessionID?
    private var mediaUDP: NWConnection?
    /// The Skyhand relay ("host", port), for punching a direct UDP path to phones that came through it.
    var relayEndpoint: (String, UInt16)?
    private var punchRelay: NWConnection?
    private var punchPeers: [NWConnection] = []
    private var punchTimer: DispatchSourceTimer?
    /// Spray socket for phones behind a NAT that changes ports per destination (see `spray`).
    private var sprayFD: Int32 = -1
    private var sprayReader: DispatchSourceRead?
    private var sprayPorts: [UInt16] = []
    private var sprayTarget: in_addr?
    private var peerSeenAt: Int?
    private var sprayTried = false
    private var pendingUDP: [ObjectIdentifier: NWConnection] = [:]
    private var frameSeq: UInt32 = 0
    private var lastKeyframeRequest = Date.distantPast
    private var bitrate: BitrateController?
    private var lastMoveSeq: UInt32?
    private var recentInputSeqs: [UInt32] = []
    private var highestInputSeq: UInt32?
    private var udpSealer: DatagramSealer?
    private var udpOpener: DatagramOpener?
    private var lastFeedback: UDPFeedback?
    /// The phone last said that video reached it over the direct path; frames sent that way since.
    private var directHeardAt = Date()
    private var framesSinceHeard = 0
    private var directWatch: DispatchSourceTimer?

    init(options: HostOptions, state: HostState, codes: PairingCodes, power: PowerManager) {
        self.options = options
        self.state = state
        self.codes = codes
        self.power = power
    }

    private func publish(_ change: (inout Status) -> Void) {
        var s = status
        change(&s)
        guard s != status else { return }
        status = s
        let snapshot = s
        DispatchQueue.main.async { self.onStatus?(snapshot) }
    }

    /// Bytes allowed in the TCP send queue before we drop frames (~250 ms of video, at least 512 KB).
    private var backlogLimit: Int { max(512 * 1024, Int(options.bitrateMbps * 1_000_000 / 8 / 4)) }

    func start() throws {
        let port = NWEndpoint.Port(rawValue: options.port)!

        let tcp = MessageConnection.tcpParameters()
        tcp.allowLocalEndpointReuse = true
        let udp = NWParameters.udp
        udp.allowLocalEndpointReuse = true
        udp.serviceClass = .interactiveVideo

        func makeListener(_ params: NWParameters) throws -> NWListener {
            if let bind = options.bindAddress {
                params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(bind), port: port)
                return try NWListener(using: params)
            }
            return try NWListener(using: params, on: port)
        }

        let listener = try makeListener(tcp)
        listener.stateUpdateHandler = { [options] state in
            switch state {
            case .ready: remoteLog("server", "listening on \(options.bindAddress ?? "*"):\(options.port) (TCP control + UDP media)")
            case .failed(let error):
                remoteLog("server", "TCP listener failed: \(error)")
                exit(1)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] nw in self?.accept(nw) }
        listener.start(queue: queue)
        self.listener = listener

        let udpListener = try makeListener(udp)
        udpListener.stateUpdateHandler = { state in
            if case .failed(let error) = state {
                remoteLog("server", "UDP listener failed: \(error)")
                exit(1)
            }
        }
        udpListener.newConnectionHandler = { [weak self] nw in
            // UDP only means something to a session: without one nothing is kept for a stranger's packets.
            guard let self, self.authenticated, self.pendingUDP.count < 64 else { nw.cancel(); return }
            self.acceptUDP(nw)
        }
        udpListener.start(queue: queue)
        self.udpListener = udpListener

        let clipboard = self.clipboard
        DispatchQueue.main.async {
            clipboard.onChange = { [weak self] text in
                guard let self else { return }
                self.queue.async {
                    guard self.authenticated, let conn = self.client else { return }
                    conn.send(.clipboard(text))
                }
            }
            clipboard.onItems = { [weak self] items in
                guard let self else { return }
                self.queue.async {
                    guard self.authenticated else { return }
                    remoteLog("clipboard", "sending \(items.count) item(s), \(items.map(\.data.count).reduce(0, +) / 1024) KB to the phone")
                    self.sendService(.clipboardItems(items))
                }
            }
            clipboard.onSkipped = { [weak self] why in
                guard let self else { return }
                self.queue.async { if self.authenticated { self.sendService(.clipboardSkipped(why)) } }
            }
            clipboard.start()
        }
        // Ask the router to open the media port (PCP / NAT-PMP / UPnP), and note how our NAT behaves.
        portMapper.start()
        DispatchQueue.global(qos: .utility).async {
            remoteLog("nat", "mac: \(NATProbe.run())")
        }
        let extras = DispatchSource.makeTimerSource(queue: queue)
        extras.schedule(deadline: .now() + 1, repeating: 1)
        extras.setEventHandler { [weak self] in self?.extrasTick() }
        extras.resume()
        extrasTimer = extras

        let statsTimer = DispatchSource.makeTimerSource(queue: queue)
        statsTimer.schedule(deadline: .now() + 5, repeating: 5)
        statsTimer.setEventHandler { [weak self] in self?.logStats() }
        statsTimer.resume()
        self.statsTimer = statsTimer
    }

    // MARK: TCP control

    /// Connections that arrived while a device is already in session. They must finish the handshake
    /// before they may take over, so a stranger who can reach the port can't knock the owner off.
    private struct Pending {
        let conn: MessageConnection
        var handshake: HostHandshake?
        var transport: Transport = .tcp
        var servicesOnly = false, screenLater = false
        var awaitingApproval = false
    }
    private var pending: [ObjectIdentifier: Pending] = [:]

    /// A phone that reached this Mac through the Skyhand relay: same handshake and encryption as a direct one.
    /// "Disconnect and pause" from the Mac's menu: no screen session, VPN or new connection until resumed.
    /// Stays paused across a restart, so a stranger can't just wait for the app to come back.
    var paused: Bool {
        get { UserDefaults.standard.bool(forKey: "remoteAccessPaused") }
        set { UserDefaults.standard.set(newValue, forKey: "remoteAccessPaused") }
    }

    /// Ends every session from this Mac (menu bar). `pause` also refuses new ones until resumed.
    func disconnectAll(pause: Bool) {
        queue.async {
            if pause { self.paused = true }
            remoteLog("server", pause ? "remote access paused on the Mac" : "disconnected on the Mac")
            if self.client != nil { self.teardownClient(reason: String(localized: "Disconnected on the Mac.")) }
            for p in self.pending.values { p.conn.close() }
            self.pending.removeAll()
            for c in self.unrouted.values { c.close() }
            self.unrouted.removeAll()
            self.links.closeAll()
        }
    }

    func resume() {
        queue.async {
            self.paused = false
            remoteLog("server", "remote access resumed on the Mac")
        }
    }

    /// Connections still in the handshake: capped so a flood can't exhaust the Mac (L4).
    private static let maxUnauthenticated = 16

    func acceptRelayed(_ nw: NWConnection, preamble: Data) {
        queue.async { self.accept(nw, preamble: preamble) }
    }

    /// The home screens of paired phones. A scripted run only pretends to do what they ask.
    private(set) lazy var links: MacLinkServer = {
        let l = MacLinkServer(state: state, queue: queue, hands: options.testPattern ? PretendHands(folder: state.directory) : ThisMacsHands())
        l.coverChanged = { [weak self] in
            guard PrivacyCurtain.shared.isOn, let self else { return }
            self.queue.async { self.leaveCurtainOut() }
        }
        if !ThisMac.model.family.hasScreen {
            DispatchQueue.main.async { MainActor.assumeIsolated { ConnectedDisplays.shared.listen { [weak l] in l?.refresh() } } }
        }
        return l
    }()
    private var unrouted: [ObjectIdentifier: MessageConnection] = [:]

    /// Every connection first says what it is: a phone's home screen goes to `MacLinkServer` and leaves any screen
    /// session alone; anything else is a screen session as before.
    private func accept(_ nw: NWConnection, preamble: Data? = nil) {
        if paused {
            nw.cancel()
            return
        }
        if unrouted.count + pending.count >= Self.maxUnauthenticated {
            remoteLog("server", "too many connections still in the handshake: refusing one")
            nw.cancel()
            return
        }
        let conn = MessageConnection(connection: nw, queue: queue)
        conn.preamble = preamble
        let routed = RoutedFlag()
        let id = ObjectIdentifier(conn)
        unrouted[id] = conn   // nothing else holds it until its first message says where it goes
        conn.onMessage = { [weak self, weak conn] message in
            guard let self, let conn, !routed.value else { return }
            routed.value = true
            self.unrouted[id] = nil
            if case .hello(let hello) = message, hello.transport == .tunnel {
                conn.close()
                return
            }
            if case .hello(let hello) = message, hello.transport == .control {
                self.links.adopt(conn, hello: hello)
                return
            }
            self.acceptScreen(conn, first: message)
        }
        conn.onClose = { [weak self] _ in self?.unrouted[id] = nil }
        conn.start()
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, !routed.value, let conn = self.unrouted.removeValue(forKey: id) else { return }
            conn.close()   // said nothing at all within 10 s
        }
    }

    private func acceptScreen(_ conn: MessageConnection, first: Message) {
        // Whoever is here stays until the newcomer has shown who it is, also while its own handshake is under way:
        // connecting is something anybody on the network can do.
        if client != nil {
            let id = ObjectIdentifier(conn)
            pending[id] = Pending(conn: conn)
            remoteLog("server", "another client connected from \(conn.remoteDescription); current \(authenticated ? "session" : "handshake") kept until it authenticates")
            conn.onMessage = { [weak self, weak conn] message in
                guard let self, let conn else { return }
                self.handlePending(message, from: conn)
            }
            conn.onClose = { [weak self] _ in
                guard let self else { return }
                if self.pending[id]?.awaitingApproval == true { self.withdrawApproval() }
                self.pending[id] = nil
            }
            handlePending(first, from: conn)
            queue.asyncAfter(deadline: .now() + 10) { [weak self, weak conn] in
                guard let self, let conn, let p = self.pending[id], !p.awaitingApproval else { return }
                self.pending[id] = nil
                self.reject(conn, "handshake not completed within 10 s")
            }
            return
        }
        attach(conn)
        remoteLog("server", "client connected from \(conn.remoteDescription)")
        handle(first, from: conn)

        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak conn] in
            guard let self, let conn, conn === self.client, !self.authenticated, !self.awaitingApproval else { return }
            self.reject(conn, "handshake not completed within 10 s")
        }
    }

    private func attach(_ conn: MessageConnection) {
        client = conn
        authenticated = false
        conn.onMessage = { [weak self, weak conn] message in
            guard let self, let conn, conn === self.client else { return }
            self.lastHeard = Date()
            self.handle(message, from: conn)
        }
        conn.onClose = { [weak self, weak conn] error in
            guard let self, let conn, conn === self.client else { return }
            remoteLog("server", "client disconnected: \(self.whyDisconnected(error))")
            self.teardownClient(reason: nil)
        }
    }

    private func handlePending(_ message: Message, from conn: MessageConnection) {
        let id = ObjectIdentifier(conn)
        guard var p = pending[id] else { return }
        switch message {
        case .hello(let hello):
            guard p.handshake == nil else { return }
            guard hello.version == RemoteProtocolConstants.version else {
                pending[id] = nil
                reject(conn, "protocol version mismatch (host \(RemoteProtocolConstants.version), client \(hello.version)) — update the app")
                return
            }
            let hs = HostHandshake(identity: state.identity, hostName: HostIdentity.name)
            do {
                conn.send(.challenge(try challenge(hs, for: hello)))
                p.handshake = hs
                p.transport = hello.transport ?? .tcp
                p.servicesOnly = hello.servicesOnly == true && !hello.pairing
                p.screenLater = hello.screenLater == true && !hello.pairing
                pending[id] = p
            } catch {
                pending[id] = nil
                reject(conn, "\(error)")
            }
        case .auth(let auth):
            guard let hs = p.handshake, !p.awaitingApproval else { return }
            let result: HostHandshake.Result
            do {
                result = try hs.verify(auth, isPaired: state.isPaired)
            } catch {
                pending[id] = nil
                if case HandshakeError.wrongPairingCode = error { codes.recordFailure() }
                reject(conn, "\(error)")
                return
            }
            let takeOver = { [weak self, weak conn] in
                guard let self, let conn, self.pending[id] != nil else { return }
                self.pending[id] = nil
                // A real paired device (or a valid pairing): it takes over the session.
                remoteLog("server", "new authenticated client: replacing the current one")
                self.teardownClient(reason: "replaced")
                self.attach(conn)
                self.handshake = hs
                self.transport = p.transport
                self.servicesOnly = p.servicesOnly
                self.screenLater = p.screenLater
                self.handle(.auth(auth), from: conn)
            }
            if let code = result.usedPairingCode, !codes.active.contains(code), !state.isPaired(result.deviceKey) {
                pending[id] = nil
                reject(conn, "the pairing code is no longer valid")
                return
            }
            guard needsApproval(result) else { takeOver(); return }
            // The session in progress stays until the person at the Mac says yes.
            p.awaitingApproval = true
            pending[id] = p
            requestApproval(result) { [weak self, weak conn] allowed, why in
                guard let self, let conn, self.pending[id] != nil else { return }
                if allowed {
                    self.state.addDevice(name: result.deviceName, key: result.deviceKey, iCloud: true)
                    takeOver()
                } else {
                    self.pending[id] = nil
                    self.reject(conn, why)
                }
            }
        default:
            break
        }
    }

    // MARK: Pairing through iCloud

    /// The challenge for a hello, telling a device that pairs through iCloud for the first time to wait
    /// for the answer on the Mac.
    private func challenge(_ hs: HostHandshake, for hello: Hello) throws -> Challenge {
        var c = try hs.challenge(for: hello, activeCodes: codes.active)
        if codes.isICloud(codeID: hello.pairingCodeID), let key = Base64URL.decode(hello.deviceKey), !state.isPaired(key) {
            c.needsApproval = true
        }
        return c
    }

    /// The device holds this Mac's iCloud code (so it is on the same Apple Account) but the Mac
    /// doesn't trust its key yet: someone at the Mac decides.
    private func needsApproval(_ result: HostHandshake.Result) -> Bool {
        guard let code = result.usedPairingCode, codes.isICloud(code) else { return false }
        return !state.isPaired(result.deviceKey)
    }

    static let approvalDeclined = "not allowed on the Mac"

    /// Shows "Allow this device?" on the Mac and calls back on `queue`, once, within two minutes.
    private func requestApproval(_ result: HostHandshake.Result, _ done: @escaping (Bool, String) -> Void) {
        if let at = declined[result.deviceKey], Date().timeIntervalSince(at) < 600 {
            done(false, Self.approvalDeclined)
            return
        }
        guard !approvalBusy else {
            done(false, "the Mac is asking about another device right now")
            return
        }
        guard let ask = askApproval else {
            remoteLog("pairing", "a device asked to pair through iCloud, but Skyhand has no menu bar to ask in: refused")
            done(false, "open Skyhand on the Mac to allow this device")
            return
        }
        approvalBusy = true
        approvalToken += 1
        let token = approvalToken
        // The device chose its name: one short line, so it can't write its own question.
        let name = String(result.deviceName.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }.map(Character.init).prefix(40))
        let fingerprint = KeyFingerprint.of(result.deviceKey), key = result.deviceKey
        remoteLog("pairing", "\"\(name)\" (\(fingerprint)) asks to pair through iCloud: waiting for an answer on the Mac")
        let finish: (Bool, String) -> Void = { [weak self] allowed, why in
            guard let self, self.approvalBusy, self.approvalToken == token else { return }
            self.approvalBusy = false
            if why == Self.approvalDeclined { self.declined[key] = Date() }
            remoteLog("pairing", allowed ? "\"\(name)\" allowed on the Mac" : "\"\(name)\" refused: \(why)")
            done(allowed, why)
        }
        let connected = status.deviceName
        DispatchQueue.main.async {
            ask(name, fingerprint, connected) { allowed in
                self.queue.async { finish(allowed, allowed ? "" : Self.approvalDeclined) }
            }
        }
        queue.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, self.approvalBusy, self.approvalToken == token else { return }
            DispatchQueue.main.async { self.cancelApproval?() }
            finish(false, "nobody answered on the Mac in time")
        }
    }

    /// The waiting device went away: take the question off the Mac's screen.
    private func withdrawApproval() {
        guard approvalBusy else { return }
        approvalBusy = false
        approvalToken += 1
        remoteLog("pairing", "the device waiting to be allowed went away")
        DispatchQueue.main.async { self.cancelApproval?() }
    }

    private func reject(_ conn: MessageConnection, _ reason: String) {
        remoteLog("server", "rejecting client: \(reason)")
        conn.send(.error(reason))
        // Give the error message a moment to flush before closing.
        queue.asyncAfter(deadline: .now() + 0.2) { conn.close() }
    }

    /// For the log: what the Mac knows about the end of a connection. The phone adds its side when it is
    /// back (`linkReport`), because a lost link looks the same from here as an app that was closed.
    private func whyDisconnected(_ error: Error?) -> String {
        var parts: [String]
        if leavingOnPurpose {
            parts = ["closed on the phone"]
        } else if let error {
            parts = ["the link broke (\(error))"]
        } else if servicesOnly {
            parts = ["a quick connection without video ended"]
        } else if screenLater {
            parts = ["the phone was in the agent chats, without the screen, and hung up"]
        } else if let since = videoPausedAt {
            parts = [String(format: "the phone hung up %.0f s after its video was paused (app in the background, usually)",
                            Date().timeIntervalSince(since))]
        } else {
            parts = ["the phone hung up without saying why (link lost, network changed, or app closed)"]
        }
        parts.append(String(format: "last heard %.1f s before", Date().timeIntervalSince(lastHeard)))
        parts.append(client?.preamble == nil ? "direct" : transport == .udp ? "control through the relay, video direct" : "through the relay")
        if let f = lastFeedback {
            parts.append(String(format: "loss %.0f%%, rtt %.0f ms", f.lossRate * 100, Double(f.rttMicros) / 1000))
        }
        return parts.joined(separator: "; ")
    }

    private func teardownClient(reason: String?) {
        let wasAuthenticated = authenticated && !servicesOnly
        shared.connected = false
        if let conn = client {
            client = nil
            if let reason { conn.send(.error(reason)) }
            conn.close()
        }
        authenticated = false
        if awaitingApproval {
            awaitingApproval = false
            withdrawApproval()
        }
        handshake = nil
        keys = nil
        udpSealer = nil
        udpOpener = nil
        files.cancelAll()
        setAudio(false, for: nil)
        // Someone who never saw the screen leaves nothing open behind them; but what the one before left still counts.
        if (wasAuthenticated && !screenLater) || lockOwed { scheduleLockOnLeave(now: leavingOnPurpose) }
        lockOwed = false
        screenLater = false
        leavingOnPurpose = false
        servicesOnly = false
        windowID = nil
        injector.targetRect = nil
        injector.beforeClick = nil
        deviceName = nil
        power.setClientActive(false)
        publish { $0 = Status(lastError: $0.lastError) }
        dropping = false
        tcpRate = nil
        tcpRttMs = nil
        sessionID = nil
        stopPunch()
        directWatch?.cancel()
        directWatch = nil
        mediaUDP?.cancel()
        mediaUDP = nil
        pendingUDP.values.forEach { $0.cancel() }
        pendingUDP.removeAll()
        bitrate = nil
        lastMoveSeq = nil
        recentInputSeqs.removeAll()
        highestInputSeq = nil
        lastFeedback = nil
        injector.releaseAll()
        if let session {
            self.session = nil
            Task { await session.stop() }
        }
    }

    /// The handshake is done and the device is trusted (paired before, just paired with a QR code, or
    /// just allowed on the Mac): switch to the encrypted channel and start its session.
    private func admit(_ result: HostHandshake.Result, _ conn: MessageConnection) {
        if let code = result.usedPairingCode, codes.redeem(code) {
            state.addDevice(name: result.deviceName, key: result.deviceKey)
            remoteLog("pairing", "paired \"\(result.deviceName)\" (\(KeyFingerprint.of(result.deviceKey)))")
            let name = result.deviceName
            DispatchQueue.main.async { self.onPaired?(name) }
        } else {
            // Paired before, or through iCloud (added when it was allowed on the Mac). Nobody else: its code
            // was used, withdrawn or switched off while it was connecting.
            guard state.isPaired(result.deviceKey) else {
                reject(conn, "the pairing code is no longer valid")
                return
            }
            state.touch(result.deviceKey)
        }
        // Everything from here on, both ways, is encrypted and authenticated per frame.
        let ck = result.keys.channel(isHost: true)
        conn.enableEncryption(send: ck.tcpSend, receive: ck.tcpReceive)
        udpSealer = DatagramSealer(key: ck.udpSend)
        udpOpener = DatagramOpener(key: ck.udpReceive)
        authenticated = true
        lockOwed = lockWork != nil
        lockWork?.cancel()
        lockWork = nil
        videoPaused = false
        videoPace = nil
        if transport == .udp, conn.preamble != nil, let relay = relayEndpoint, !servicesOnly {
            startPunch(relay: relay, id: SkyhandRelay.punchID(macKey: result.keys.udpMACKey))
        }
        lastStatusSent = .distantPast
        displayIndex = options.displayIndex
        keys = result.keys
        deviceName = state.name(of: result.deviceKey) ?? result.deviceName
        clientDeviceKey = result.deviceKey
        if transport == .udp {
            sessionID = result.keys.udpSessionID
            frameSeq = 0
            bitrate = options.adaptiveBitrate
                ? BitrateController(maxMbps: options.bitrateMbps, minMbps: options.minBitrateMbps,
                                    rttThroughRelay: conn.preamble != nil) : nil
        }
        windowID = nil
        shared.connected = true
        if servicesOnly {
            // Answering a notification from the background: no video, no screen wake.
            remoteLog("server", "\"\(deviceName ?? "?")\" authenticated for a quick answer (no video)")
            videoPaused = true
            return
        }
        remoteLog("server", "\"\(deviceName ?? "?")\" authenticated, transport \(transport)\(screenLater ? ", no screen yet" : "")")
        if !screenLater { power.setClientActive(true) }
        if !options.testPattern { DispatchQueue.global(qos: .utility).async { ScreenText.warmUp() } }
        Task.detached(priority: .utility) { [weak self] in
            guard let light = await DesktopLight.read() else { return }
            self?.queue.async {
                guard let self, self.light != light else { return }
                self.light = light
                self.lastStatusSent = .distantPast   // tell the phone now, not in 15 s
            }
        }
        let t = transport, name = deviceName
        let route = Route.of(conn)
        publish { $0 = Status(deviceName: name, transport: t, route: route) }
        if screenLater { videoPaused = true } else { startSession(for: conn) }
        // Regions still being watched from an earlier session.
        watch.count { n in self.queue.async { self.sendService(.watchState(count: n)) } }
    }

    private func handle(_ message: Message, from conn: MessageConnection) {
        switch message {
        case .hello(let hello):
            guard !authenticated, handshake == nil else { return }
            guard hello.version == RemoteProtocolConstants.version else {
                reject(conn, "protocol version mismatch (host \(RemoteProtocolConstants.version), client \(hello.version)) — update the app")
                return
            }
            let hs = HostHandshake(identity: state.identity, hostName: HostIdentity.name)
            do {
                conn.send(.challenge(try challenge(hs, for: hello)))
                handshake = hs
                transport = hello.transport ?? .tcp
                servicesOnly = hello.servicesOnly == true && !hello.pairing
                screenLater = hello.screenLater == true && !hello.pairing
            } catch {
                reject(conn, "\(error)")
            }

        case .auth(let auth):
            guard !authenticated, !awaitingApproval, let hs = handshake else { return }
            let result: HostHandshake.Result
            do {
                result = try hs.verify(auth, isPaired: state.isPaired)
            } catch {
                if case HandshakeError.wrongPairingCode = error { codes.recordFailure() }
                reject(conn, "\(error)")
                return
            }
            if needsApproval(result) {
                // Nothing is sent and nothing is trusted until the person at the Mac says yes.
                awaitingApproval = true
                requestApproval(result) { [weak self, weak conn] allowed, why in
                    guard let self, let conn, conn === self.client, self.awaitingApproval else { return }
                    self.awaitingApproval = false
                    if allowed {
                        self.state.addDevice(name: result.deviceName, key: result.deviceKey, iCloud: true)
                        self.admit(result, conn)
                    } else {
                        self.reject(conn, why)
                    }
                }
                return
            }
            admit(result, conn)

        case .input(let event):
            guard authenticated else { return }
            shared.lastInput = Date()
            injector.handle(event)

        case .requestKeyframe:
            requestKeyframe()

        case .clipboard(let text):
            guard authenticated else { return }
            let clipboard = self.clipboard
            DispatchQueue.main.async { clipboard.set(text) }

        case .power(let action):
            guard authenticated else { return }
            DispatchQueue.main.async { PowerControl.perform(action) }

        case .requestApps(let req):
            guard authenticated else { return }
            sendAppList(to: conn, includeInstalled: req.includeInstalled)

        case .appAction(let action):
            guard authenticated else { return }
            let apps = self.apps
            DispatchQueue.main.async {
                apps.perform(action)
                // Give the app a moment to come forward, then send the updated list.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    self.queue.async { if conn === self.client { self.sendAppList(to: conn, includeInstalled: false) } }
                }
            }

        case .selectDisplay(let index):
            guard authenticated, index != displayIndex || session == nil || windowID != nil else { return }
            remoteLog("server", "switching to display \(index)")
            displayIndex = index
            windowID = nil
            injector.releaseAll()
            if let old = session {
                session = nil
                Task { await old.stop() }
            }
            startSession(for: conn)

        case .ping(let t):
            conn.send(.pong(t))

        case .pong(let t):
            tcpRttMs = Double(MediaUtils.hostTimeMicros &- t) / 1000

        case .sealed(let data):
            guard authenticated, let keys else { return }
            do {
                handleService(try keys.openService(data), from: conn)
            } catch {
                remoteLog("server", "bad sealed message: \(error)")
            }

        default:
            break
        }
    }

    // MARK: Sealed services (screen text, agents)

    /// Tell the phone the Mac's controls changed on their own (e.g. the curtain lifted at the Mac). Main thread.
    @MainActor
    func pushControls() {
        let st = MacControls.state()
        queue.async { self.sendService(.controlsState(st)) }
        links.refresh()
    }

    /// The stream's capture filter is fixed at start: restart it so it leaves the curtain out (on the server's queue).
    private func leaveCurtainOut() {
        guard !videoPaused, let old = session, let conn = client else { return }
        session = nil
        Task {
            await old.stop()
            self.queue.async { if conn === self.client, !self.videoPaused { self.startSession(for: conn) } }
        }
    }

    /// Lock the Mac after the phone leaves (if switched on): at once when the user disconnected,
    /// after a grace period when the link was lost, unless a device is back by then.
    private func scheduleLockOnLeave(now: Bool) {
        lockWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.authenticated else { return }
            self.lockWork = nil
            DispatchQueue.main.async { LockOnLeave.lockNow(now ? "the phone disconnected" : "the phone has been gone for 2 minutes") }
        }
        lockWork = work
        queue.asyncAfter(deadline: .now() + (now ? 0.3 : LockOnLeave.graceSeconds), execute: work)
    }

    /// The Mac's sound to the phone, while it asks for it.
    private func setAudio(_ on: Bool, for conn: MessageConnection?) {
        if !on {
            guard let old = audio else { return }
            audio = nil
            Task { await old.stop() }
            return
        }
        guard audio == nil, let conn else { return }
        let capture = AudioCapture()
        capture.onFormat = { [weak self, weak conn] format in
            self?.queue.async { if let conn, conn === self?.client { conn.send(.audio(.format(format))) } }
        }
        capture.onPacket = { [weak self, weak conn] packet in
            self?.queue.async { if let conn, conn === self?.client { conn.send(.audio(.packet(packet))) } }
        }
        audio = capture
        Task {
            do { try await capture.start() } catch {
                remoteLog("audio", "could not start: \(error.localizedDescription)")
                self.queue.async { if self.audio === capture { self.audio = nil } }
            }
        }
    }

    func sendService(_ message: ServiceMessage) {
        guard authenticated, let conn = client, let keys, let sealed = try? keys.seal(message) else { return }
        conn.send(.sealed(sealed))
    }

    private func handleService(_ message: ServiceMessage, from conn: MessageConnection) {
        switch message {
        case .ocrRequest(let id, let rect):
            let display = displayIndex, window = windowID
            Task {
                let reply: ServiceMessage
                do {
                    let part = try await ScreenText.place(rect, displayIndex: display, windowID: window)
                    let text = try await ScreenText.recognize(displayIndex: part.display, rect: part.rect)
                    reply = .ocrResult(id: id, text: text, error: nil)
                } catch {
                    remoteLog("text", "a selected area could not be read: \(error.localizedDescription)")
                    reply = .ocrResult(id: id, text: nil, error: error.localizedDescription)
                }
                self.queue.async { if conn === self.client { self.sendService(reply) } }
            }
        case .openURL(let s):
            // Only web links: no file://, no custom schemes that could launch arbitrary apps.
            guard let url = URL(string: s), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
            DispatchQueue.main.async { NSWorkspace.shared.open(url) }
        case .controlsRequest:
            DispatchQueue.main.async {
                let st = MacControls.state()
                self.queue.async { if conn === self.client { self.sendService(.controlsState(st)) } }
            }
        case .setControl(let control, let value):
            DispatchQueue.main.async {
                MacControls.set(control, value)
                let st = MacControls.state()
                self.queue.async {
                    guard conn === self.client else { return }
                    self.sendService(.controlsState(st))
                    if control == .curtain, st.curtain == true { self.leaveCurtainOut() }
                }
            }
        case .snapshotRequest(let id, let rect):
            let display = displayIndex, window = windowID
            Task {
                let reply: ServiceMessage
                do {
                    let part = try await ScreenText.place(rect, displayIndex: display, windowID: window)
                    let img = try await ScreenText.capture(displayIndex: part.display, rect: part.rect)
                    guard let data = ScreenText.encode(img) else { throw ScreenText.Failure(String(localized: "Couldn't convert the image")) }
                    reply = .snapshotResult(id: id, image: data, error: nil)
                } catch {
                    reply = .snapshotResult(id: id, image: nil, error: error.localizedDescription)
                }
                self.queue.async { if conn === self.client { self.sendService(reply) } }
            }
        case .watchStart(let id, let rect, let label, let until):
            let display = displayIndex, window = windowID
            Task {
                do {
                    let part = try await ScreenText.place(rect, displayIndex: display, windowID: window)
                    self.queue.async { self.watch.start(id: id, rect: part.rect, display: part.display, label: label, untilText: until) }
                } catch { remoteLog("watch", "not started: \(error.localizedDescription)") }
            }
        case .longCaptureRequest(let id, let rect):
            let display = displayIndex, window = windowID
            Task {
                let reply: ServiceMessage
                do {
                    let part = try await ScreenText.place(rect, displayIndex: display, windowID: window)
                    let r = try await LongCapture.run(displayIndex: part.display, rect: part.rect)
                    reply = .longCaptureResult(id: id, image: ScreenText.encode(r.image), text: r.text, pages: r.pages, error: nil)
                } catch {
                    reply = .longCaptureResult(id: id, image: nil, text: nil, pages: 0, error: error.localizedDescription)
                }
                self.queue.async { if conn === self.client { self.sendService(reply) } }
            }
        case .watchStop(let id):
            watch.stop(id: id)
        case .audio(let on):
            setAudio(on, for: conn)
        case .leaving:
            leavingOnPurpose = true
        case .clipboardItems(let items):
            guard items.map(\.data.count).reduce(0, +) <= ClipItem.maxTotalBytes else { return }
            let clipboard = self.clipboard
            DispatchQueue.main.async {
                let saved = clipboard.set(items)
                remoteLog("clipboard", "from the phone: \(saved.map(\.lastPathComponent).joined(separator: ", "))")
            }
        case .clipboardSkipped:
            break
        case .insertText(let id, let text, let enter):
            guard authenticated, text.utf8.count <= 1_000_000 else { return }
            let clipboard = self.clipboard
            DispatchQueue.main.async {
                clipboard.insert(text, enter: enter) { error in
                    self.queue.async { if conn === self.client { self.sendService(.insertTextDone(id: id, error: error)) } }
                }
            }
        case .showPermissionSetup:
            guard authenticated else { return }
            remoteLog("host", "permission setup shown on the Mac from the phone")
            DispatchQueue.main.async { PermissionGuide.shared.showWindow() }
        case .insertTextDone:
            break
        case .tryDirect:
            guard authenticated, transport == .tcp, conn.preamble != nil, let relay = relayEndpoint, let keys else { return }
            remoteLog("punch", "on the relay: trying for a direct path again")
            sessionID = keys.udpSessionID
            startPunch(relay: relay, id: SkyhandRelay.punchID(macKey: keys.udpMACKey))
        case .natReport(let text):
            remoteLog("nat", "phone: \(text)")
            DispatchQueue.global(qos: .utility).async { remoteLog("nat", "mac: \(NATProbe.run())") }
        case .linkReport(let text):
            guard authenticated else { return }
            remoteLog("server", "phone: " + String(text.map { $0.isNewline ? " " : $0 }.prefix(300)))
        case .videoPace(let fps):
            videoPace = fps
            session?.pace.set(fps: fps)
        case .video(let on):
            if on, videoPaused, !servicesOnly {
                videoPaused = false
                if screenLater { screenLater = false; power.setClientActive(true) }
                remoteLog("server", "video resumed")
                startSession(for: conn)
            } else if !on, !videoPaused {
                videoPaused = true
                remoteLog("server", "video paused")
                injector.releaseAll()
                if let old = session {
                    session = nil
                    Task { await old.stop() }
                }
            }
        case .windowListRequest:
            Task {
                let list = await WindowCatalog.listWithPreviews()
                self.queue.async { if conn === self.client { self.sendService(.windowList(list)) } }
            }
        case .selectWindow(let id):
            guard authenticated, !servicesOnly, id != windowID || session == nil else { return }
            remoteLog("server", id.map { "Live Preview: window \($0)" } ?? "Live Preview off: whole display")
            windowID = id
            injector.releaseAll()
            if let id { DispatchQueue.main.async { WindowCatalog.raise(id) } }
            if !videoPaused {
                if let old = session {
                    session = nil
                    Task { await old.stop() }
                }
                startSession(for: conn)
            }
        case .fileList(let path):
            sendService(files.list(path))
        case .fileRead(let path, let offset, let length):
            sendService(files.read(path, offset: offset, length: length))
        case .fileWrite(let id, let dir, let name, let offset, let data, let final):
            sendService(files.write(uploadID: id, directory: dir, name: name, offset: offset, data: data, final: final))
        case .ocrResult, .fileListing, .fileData, .fileWriteAck,
             .snapshotResult, .watchState, .longCaptureResult, .controlsState, .windowList:
            break
        }
    }

    /// Every second: deliver queued notifications; every 15 s: send the Mac's status.
    private func extrasTick() {
        links.tick()
        if authenticated, let key = clientDeviceKey, !state.isPaired(key) {
            remoteLog("server", "device was unpaired: ending its session now")
            teardownClient(reason: "this iPhone was removed on the Mac")
            return
        }
        guard authenticated, session != nil || videoPaused, let conn = client else { return }
        let stateDir = state.directory
        for (n, url) in NotifyInbox.pending(stateDirectory: stateDir) {
            conn.send(.notification(n))
            try? FileManager.default.removeItem(at: url)
            remoteLog("notify", "delivered \"\(n.title)\"")
        }
        // A permission just turned on (or off) on the Mac: tell the phone now, not in 15 s.
        let missing = SkyhandPermission.allCases.filter { $0.isRequired && !$0.isGranted }.map(\.rawValue)
        if Date().timeIntervalSince(lastStatusSent) >= 15 || missing != lastMissingSent {
            lastStatusSent = Date()
            lastMissingSent = missing
            var status = HostStatusReader.read(keepingAwake: power.preventsSleep)
            status.light = light
            conn.send(.hostStatus(status))
        }
    }

    private func sendAppList(to conn: MessageConnection, includeInstalled: Bool) {
        let apps = self.apps
        DispatchQueue.main.async {
            let list = apps.list(includeInstalled: includeInstalled)
            self.queue.async {
                guard conn === self.client, self.authenticated else { return }
                conn.send(.appList(list))
            }
        }
    }

    private func requestKeyframe() {
        guard Date().timeIntervalSince(lastKeyframeRequest) > 0.15 else { return }
        lastKeyframeRequest = Date()
        session?.requestKeyframe()
    }

    // MARK: Direct path through NATs

    /// Phone came through the relay: open a direct UDP path from the media port. Both sides tell the
    /// relay's meeting point their public address, then send to each other, which opens both NATs.
    /// The phone's sealed UDP hello then binds the media path exactly like on the same Wi-Fi.
    private func startPunch(relay: (String, UInt16), id: String) {
        stopPunch()
        let nw = NWConnection(host: NWEndpoint.Host(relay.0), port: NWEndpoint.Port(rawValue: relay.1)!,
                              using: punchParameters())
        punchRelay = nw
        nw.start(queue: queue)
        receivePunch(nw)
        // Also offer the LAN addresses: a phone behind the same router can't reach our public address.
        // And the port the router opened for us, if it did: that one lets the phone in from any port.
        var locals = SkyhandRelay.localIPv4().map { "\($0):\(options.port)" }
        if let m = portMapper.mapping, let ip = m.externalIP, ip != "0.0.0.0" { locals.append("\(ip):\(m.externalPort)") }
        let local = locals.joined(separator: ",")
        let hello = Data("KP1 \(id) h \(local)".trimmingCharacters(in: .whitespaces).utf8)
        var ticks = 0
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(100))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            ticks += 1
            if let media = self.mediaUDP {
                remoteLog("punch", "direct path open to \(media.endpoint)")
                self.publish { $0.route = .internet }
                self.stopPunch(keepPeer: true)
                return
            }
            if self.peerSeenAt == nil, !self.punchPeers.isEmpty { self.peerSeenAt = ticks }
            // No answer a second after the plain attempt: the phone's NAT probably picks a new port per
            // destination. Spray probes at its likely ports while it opens many ports toward us.
            if let seen = self.peerSeenAt, ticks - seen >= 10 { self.spray() }
            if ticks > 150 {   // 15 s: the phone falls back to the relay by itself
                remoteLog("punch", "no direct path (NAT did not allow it); staying on the relay")
                self.stopPunch()
                return
            }
            if ticks % 3 == 1 { self.punchRelay?.send(content: hello, completion: .idempotent) }
            // A tiny probe: opens this NAT toward the phone. The phone ignores it (not a valid datagram).
            for peer in self.punchPeers { peer.send(content: Data([0]), completion: .idempotent) }
        }
        t.resume()
        punchTimer = t
    }

    private func punchParameters() -> NWParameters {
        let p = NWParameters.udp
        p.allowLocalEndpointReuse = true
        p.serviceClass = .interactiveVideo
        p.requiredLocalEndpoint = .hostPort(host: "0.0.0.0", port: NWEndpoint.Port(rawValue: options.port)!)
        return p
    }

    private func receivePunch(_ nw: NWConnection) {
        nw.receiveMessage { [weak self, weak nw] data, _, _, error in
            guard let self, let nw, nw === self.punchRelay else { return }
            if let data, let text = String(data: data, encoding: .utf8), self.punchPeers.isEmpty {
                let candidates = SkyhandRelay.parsePeerLine(text)
                if !candidates.isEmpty {
                    remoteLog("punch", "phone is at " + candidates.map { "\($0.0):\($0.1)" }.joined(separator: ", ")
                              + "; opening a direct path")
                }
                for (host, port) in candidates {
                    let peer = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!,
                                            using: self.punchParameters())
                    self.punchPeers.append(peer)
                    self.acceptUDP(peer, grace: 15)
                }
            }
            if error == nil { self.receivePunch(nw) }
        }
    }

    /// Probes from the media port to many ports of the phone's public IP: nearby ports first (carriers
    /// usually hand each phone a block of ports), then random ones. When one lands on a port the phone
    /// opened toward us, the phone answers and the normal hello binds the media path.
    private func spray() {
        if sprayFD < 0 {
            guard !sprayTried else { return }
            sprayTried = true
            guard let first = punchPeers.first, case .hostPort(let h, let p) = first.endpoint,
                  case .ipv4(let v4) = h else { return }
            var addr = in_addr()
            v4.rawValue.withUnsafeBytes { raw in memcpy(&addr, raw.baseAddress!, 4) }
            sprayTarget = addr
            let base = Int(p.rawValue)
            var ports: [UInt16] = []
            for d in 1...1500 {
                for q in [base + d, base - d] where (1024...65535).contains(q) { ports.append(UInt16(q)) }
            }
            var rest = Set(ports)
            while ports.count < 5000 {
                let q = UInt16.random(in: 1024...65535)
                if rest.insert(q).inserted { ports.append(q) }
            }
            sprayPorts = ports.reversed()   // popLast takes the nearest first

            let fd = socket(AF_INET, SOCK_DGRAM, 0)
            guard fd >= 0 else { return }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
            var local = sockaddr_in()
            local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            local.sin_family = sa_family_t(AF_INET)
            local.sin_port = options.port.bigEndian
            let bound = withUnsafePointer(to: &local) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0 else { close(fd); remoteLog("punch", "spray socket: bind failed (\(errno))"); return }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            sprayFD = fd
            // An answer may land on this socket: open a proper connection to whoever answered, so the
            // phone's next hello (it repeats them) reaches the server's normal UDP path.
            let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            reader.setEventHandler { [weak self] in
                guard let self else { return }
                var buf = [UInt8](repeating: 0, count: 2048)
                var from = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
                }
                guard n > 0, from.sin_addr.s_addr == self.sprayTarget?.s_addr else { return }
                let port = UInt16(bigEndian: from.sin_port)
                guard !self.punchPeers.contains(where: {
                    if case .hostPort(_, let p) = $0.endpoint { return p.rawValue == port } else { return false }
                }) else { return }
                var ip = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var a = from.sin_addr
                inet_ntop(AF_INET, &a, &ip, socklen_t(INET_ADDRSTRLEN))
                remoteLog("punch", "phone answered from port \(port)")
                let peer = NWConnection(host: NWEndpoint.Host(String(cString: ip)), port: NWEndpoint.Port(rawValue: port)!,
                                        using: self.punchParameters())
                self.punchPeers.append(peer)
                self.acceptUDP(peer, grace: 15)
                peer.send(content: Data([0]), completion: .idempotent)
            }
            reader.setCancelHandler { close(fd) }
            reader.resume()
            sprayReader = reader
            remoteLog("punch", "no answer yet: probing the phone's nearby ports")
        }
        guard let target = sprayTarget else { return }
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_addr = target
        var probe: UInt8 = 0
        for _ in 0..<60 {   // 600 probes a second
            guard let port = sprayPorts.popLast() else { return }
            dest.sin_port = port.bigEndian
            _ = withUnsafePointer(to: &dest) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(sprayFD, &probe, 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private func stopPunch(keepPeer: Bool = false) {
        punchTimer?.cancel()
        punchTimer = nil
        sprayReader?.cancel()   // closes the socket
        sprayReader = nil
        sprayFD = -1
        sprayPorts = []
        sprayTarget = nil
        peerSeenAt = nil
        sprayTried = false
        punchRelay?.cancel()
        punchRelay = nil
        for peer in punchPeers where !(keepPeer && peer === mediaUDP) && peer !== mediaUDP { peer.cancel() }
        punchPeers = []
    }

    // MARK: UDP

    private func acceptUDP(_ nw: NWConnection, grace: Double = 5) {
        pendingUDP[ObjectIdentifier(nw)] = nw
        nw.stateUpdateHandler = { [weak self, weak nw] state in
            guard let self, let nw else { return }
            switch state {
            case .failed, .cancelled:
                self.pendingUDP[ObjectIdentifier(nw)] = nil
                if self.mediaUDP === nw { self.mediaUDP = nil }
            default: break
            }
        }
        nw.start(queue: queue)
        receiveUDP(nw)
        // Endpoints that never prove they belong to the current client are dropped.
        queue.asyncAfter(deadline: .now() + grace) { [weak self, weak nw] in
            guard let self, let nw, self.mediaUDP !== nw else { return }
            self.pendingUDP[ObjectIdentifier(nw)] = nil
            nw.cancel()
        }
    }

    private func receiveUDP(_ nw: NWConnection) {
        nw.receiveMessage { [weak self, weak nw] data, _, _, error in
            guard let self, let nw else { return }
            if let data, !data.isEmpty { self.handleUDP(data, from: nw) }
            if error == nil, nw.state != .cancelled { self.receiveUDP(nw) }
        }
    }

    private func handleUDP(_ data: Data, from nw: NWConnection) {
        guard authenticated, let key = keys?.udpMACKey, let sessionID, let plain = udpOpener?.open(data),
              let packet = try? UDPControlPacket.decode(plain, macKey: key), packet.session == sessionID else { return }
        switch packet {
        case .hello:
            if mediaUDP !== nw {
                mediaUDP?.cancel()
                mediaUDP = nw
                pendingUDP[ObjectIdentifier(nw)] = nil
                remoteLog("server", "UDP media path bound to \(nw.endpoint)")
            }
            if transport == .tcp {
                upgradeToDirect()
            } else {
                requestKeyframe()
            }

        case .input(_, let seq, let event):
            if event.isContinuous {
                // Only apply moves/scrolls newer than the last one; stale ones are superseded.
                if let last = lastMoveSeq, !seqLess(last, seq) { return }
                lastMoveSeq = seq
            } else {
                // Discrete events arrive up to 3× (redundancy); apply each once.
                // Too old to still be in the recent list: a replay, not a redundant copy.
                if let h = highestInputSeq, seqLess(seq, h &- 192) { return }
                if recentInputSeqs.contains(seq) { return }
                if highestInputSeq.map({ seqLess($0, seq) }) ?? true { highestInputSeq = seq }
                recentInputSeqs.append(seq)
                if recentInputSeqs.count > 256 { recentInputSeqs.removeFirst(64) }
            }
            shared.lastInput = Date()
            injector.handle(event)

        case .feedback(_, let feedback):
            lastFeedback = feedback
            if feedback.packetsReceived > 0 || framesSinceHeard < 3 {
                directHeardAt = Date()
                framesSinceHeard = 0
            }
            if feedback.wantKeyframe { requestKeyframe() }
            // Keep the controller's state after every update, not only when the rate changes: its calm
            // timer, loss average and base RTT live there. Dropping them meant the rate could only fall.
            if var controller = bitrate {
                let changed = controller.update(feedback)
                bitrate = controller
                if let mbps = changed {
                    session?.encoder.setBitrate(mbps: mbps)
                    remoteLog("server", String(format: "bitrate → %.1f Mbps (loss %.1f%%, frames lost %d, rtt %.1f ms)",
                                               mbps, feedback.lossRate * 100, feedback.framesLost,
                                               Double(feedback.rttMicros) / 1000))
                }
            }
        }
    }

    // MARK: Streaming

    /// The session started on the relay (video over TCP through the server) and a direct UDP path has
    /// just proved itself with a sealed hello: move video to it. Same session keys, same TCP control
    /// channel; only the video encoder restarts (one keyframe), so the phone keeps its picture.
    private func upgradeToDirect() {
        guard let conn = client, authenticated, transport == .tcp else { return }
        remoteLog("server", "relay → direct: video now goes straight to the phone, not through the server")
        transport = .udp
        frameSeq = 0
        bitrate = options.adaptiveBitrate
            ? BitrateController(maxMbps: options.bitrateMbps, minMbps: options.minBitrateMbps, rttThroughRelay: true) : nil
        tcpRate = nil
        publish { $0.transport = .udp; $0.route = .internet }
        watchDirectPath(conn)
        restartSession(for: conn)
    }

    private func restartSession(for conn: MessageConnection) {
        if let old = session {
            session = nil
            Task { await old.stop() }
        }
        if !videoPaused { startSession(for: conn) }
    }

    /// The phone reports on the direct path twice a second. Nothing for 4 s, or reports that none of the
    /// video arrives, means the path is gone (a router dropped it, say) while the relay link still works:
    /// the picture goes back through the relay, instead of standing still until the phone notices.
    private func watchDirectPath(_ conn: MessageConnection) {
        directHeardAt = Date()
        framesSinceHeard = 0
        directWatch?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self, weak conn] in
            guard let self, let conn, self.client === conn, self.transport == .udp else { return }
            guard Date().timeIntervalSince(self.directHeardAt) > 4 else { return }
            self.fallBackToRelay(conn)
        }
        t.resume()
        directWatch = t
    }

    private func fallBackToRelay(_ conn: MessageConnection) {
        remoteLog("server", "direct → relay: the phone no longer gets video directly")
        directWatch?.cancel()
        directWatch = nil
        stopPunch()
        mediaUDP?.cancel()
        mediaUDP = nil
        transport = .tcp
        bitrate = nil
        lastFeedback = nil
        dropping = false
        publish { $0.transport = .tcp; $0.route = .relay }
        restartSession(for: conn)
    }

    private func startSession(for conn: MessageConnection, tries: Int = 0) {
        var options = self.options
        let transport = self.transport
        if conn.preamble != nil, transport == .tcp {
            // Video through the Skyhand relay: every byte crosses the server. 3 Mbps / 30 fps keeps text sharp
            // (full resolution, frames only when the screen changes) at a fraction of the data.
            options.bitrateMbps = min(options.bitrateMbps, 3)
            options.fps = min(options.fps, 30)
            remoteLog("server", "through the relay: capped at 3 Mbps, 30 fps")
        }
        tcpRate = transport == .tcp ? TCPBitrateController(maxMbps: options.bitrateMbps, minMbps: 0.3) : nil
        let displayIndex = self.displayIndex
        let windowID = self.windowID
        Task {
            let session: StreamSession
            do {
                session = try await StreamSession(options: options, transport: transport, displayIndex: displayIndex, windowID: windowID)
            } catch {
                if windowID != nil {
                    // The window closed (or can't be captured): back to the whole display.
                    remoteLog("server", "Live Preview: \(error.localizedDescription); showing the whole display")
                    queue.async {
                        guard conn === self.client, self.windowID == windowID else { return }
                        self.windowID = nil
                        self.startSession(for: conn)
                    }
                    return
                }
                // A Mac that has just woken up may have none for a moment.
                let noDisplay = error is ScreenCaptureSource.NoDisplay
                queue.asyncAfter(deadline: .now() + (noDisplay && tries < 5 ? 1 : 0)) {
                    guard noDisplay else { self.reject(conn, "cannot start capture: \(error)"); return }
                    guard conn === self.client, self.session == nil, self.displayIndex == displayIndex, self.windowID == windowID else { return }
                    if tries < 5 { self.startSession(for: conn, tries: tries + 1) } else { self.reject(conn, "no display on the Mac") }
                }
                return
            }
            let stillCurrent = queue.sync { conn === self.client && self.displayIndex == displayIndex && self.windowID == windowID }
            guard stillCurrent else {
                await session.stop()
                return
            }
            let windowSource = session.source as? WindowCaptureSource
            queue.sync {
                self.session = session
                session.pace.set(fps: self.videoPace)
                self.injector.displayID = session.source.displayID
                if let windowSource, let id = windowID {
                    self.injector.targetRect = { [weak windowSource] in windowSource?.inputRect }
                    self.injector.beforeClick = {
                        guard !WindowCatalog.isFront(id) else { return }
                        WindowCatalog.raise(id)
                        usleep(60_000)   // let the window server bring it forward before the click lands
                    }
                    windowSource.onResize = {
                        self.queue.async {
                            guard self.session === session, conn === self.client else { return }
                            self.session = nil
                            Task { await session.stop() }
                            self.startSession(for: conn)
                        }
                    }
                } else {
                    self.injector.targetRect = nil
                    self.injector.beforeClick = nil
                }
                self.stats = (0, 0, 0, Date())
                conn.send(.streamConfig(session.config))
            }
            do {
                try await session.start(
                    // The server lives for the whole process, so capturing it strongly is fine.
                    // A frame still on its way from the encoder this session replaced would break the new picture.
                    onEncoded: { frame in self.queue.async { if self.session === session { self.deliver(frame) } } },
                    onStopped: { error in
                        self.queue.async {
                            guard self.session === session else { return }
                            if windowID != nil, self.windowID == windowID {
                                // The window went away: carry on with the whole display.
                                remoteLog("server", "Live Preview window closed; showing the whole display")
                                self.session = nil
                                self.windowID = nil
                                Task { await session.stop() }
                                self.startSession(for: conn)
                                return
                            }
                            self.teardownClient(reason: "capture stopped: \(error?.localizedDescription ?? "unknown")")
                        }
                    })
            } catch {
                queue.async {
                    guard self.session === session else { return }
                    self.teardownClient(reason: "cannot start capture: \(error.localizedDescription)")
                }
            }
        }
    }

    private func deliver(_ encoded: EncodedFrame) {
        guard client != nil, authenticated, session != nil else { return }
        if transport == .udp {
            deliverUDP(encoded)
        } else {
            deliverTCP(encoded)
        }
    }

    /// UDP: fragment + FEC, paced in bursts of 32 packets so a big keyframe doesn't overflow
    /// socket/router buffers in one go. No waiting on the network — loss is repaired by FEC
    /// or answered by the client with a keyframe request, and bitrate adapts to its feedback.
    private func deliverUDP(_ encoded: EncodedFrame) {
        guard let udp = mediaUDP else {
            stats.dropped += 1
            return
        }
        let datagrams: [Data]
        do {
            guard let sealer = udpSealer else { return }
            datagrams = try VideoPacketizer.datagrams(seq: frameSeq, frame: encoded.frame, format: encoded.format,
                                                      fecGroupSize: options.fecGroupSize).compactMap { sealer.seal($0) }
        } catch {
            remoteLog("server", "packetize failed: \(error)")
            return
        }
        frameSeq &+= 1
        framesSinceHeard += 1
        stats.frames += 1
        stats.bytes += datagrams.reduce(0) { $0 + $1.count }

        let burst = 32
        for (n, start) in stride(from: 0, to: datagrams.count, by: burst).enumerated() {
            let chunk = datagrams[start..<min(start + burst, datagrams.count)]
            let send = {
                udp.batch {
                    for d in chunk { udp.send(content: d, completion: .idempotent) }
                }
            }
            if n == 0 { send() } else { queue.asyncAfter(deadline: .now() + .microseconds(n * 600), execute: send) }
        }
    }

    /// TCP: sends a frame, or drops it when the link can't keep up. The kernel's send buffer hides
    /// most of the queue, so the Mac also pings the phone: a late reply means video is piling up
    /// somewhere (the relay over cellular, typically). Then skip frames until the queue drains, and
    /// resume with a keyframe (frames after a dropped one reference data the phone never got).
    private func deliverTCP(_ encoded: EncodedFrame) {
        guard let conn = client, let session else { return }
        let backlog = conn.queuedBytes
        if var rc = tcpRate {
            if Date().timeIntervalSince(lastTcpPing) >= 0.5 {
                lastTcpPing = Date()
                conn.send(.ping(MediaUtils.hostTimeMicros))
            }
            rc.observe(rttMs: tcpRttMs)
            if let mbps = rc.update(backlog: backlog) {
                session.encoder.setBitrate(mbps: mbps)
                remoteLog("server", String(format: "bitrate → %.1f Mbps (tcp backlog %d KB, lag %.0f ms)",
                                           mbps, backlog / 1024, rc.lagMs))
            }
            tcpRate = rc
        }
        let lag = tcpRate?.lagMs ?? 0
        let limit = tcpRate.map { min(backlogLimit, $0.laggingBytes * 3) } ?? backlogLimit
        let clear = backlog < limit / 4 && lag < 120

        if dropping {
            guard encoded.frame.isKeyframe, clear else {
                stats.dropped += 1
                if clear, !keyframeRequestedWhileDropping {
                    keyframeRequestedWhileDropping = true
                    session.requestKeyframe()
                }
                return
            }
        } else {
            let congested = encoded.frame.isKeyframe ? (backlog > limit * 2 || lag > 600) : (backlog > limit || lag > 300)
            if congested {
                dropping = true
                keyframeRequestedWhileDropping = false
                stats.dropped += 1
                return
            }
        }

        dropping = false
        if let format = encoded.format { conn.send(.videoFormat(format)) }
        conn.send(.videoFrame(encoded.frame))
        stats.frames += 1
        stats.bytes += encoded.frame.data.count
    }

    private func logStats() {
        guard client != nil, authenticated, session != nil else { return }
        let dt = Date().timeIntervalSince(stats.since)
        guard dt > 0 else { return }
        let fps = Double(stats.frames) / dt
        let mbps = Double(stats.bytes) * 8 / dt / 1_000_000
        var line = String(format: "[%@] sent %.1f fps, %.2f Mbps on the wire, dropped %d",
                          transport.rawValue, fps, mbps, stats.dropped)
        if transport == .tcp {
            line += ", backlog \((client?.queuedBytes ?? 0) / 1024) KB"
        } else if let f = lastFeedback {
            line += String(format: ", client loss %.1f%%, rtt %.1f ms", f.lossRate * 100, Double(f.rttMicros) / 1000)
            if let b = bitrate { line += String(format: ", target %.1f Mbps", b.currentMbps) }
            if mediaUDP == nil { line += ", waiting for client UDP hello" }
        }
        remoteLog("server", line)
        publish { $0.fps = fps; $0.mbps = mbps }
        stats = (0, 0, 0, Date())
    }
}

/// Set once a new connection's first message has picked where it goes.
private final class RoutedFlag: @unchecked Sendable { var value = false }
