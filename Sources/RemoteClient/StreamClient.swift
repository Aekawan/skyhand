import CryptoKit
import CoreMedia
import Foundation
import Network
import RemoteMedia
import RemoteProtocol

public struct StreamStats: Sendable {
    public init() {}
    public var fps = 0.0
    public var mbps = 0.0
    public var keyframes = 0
    public var rttMs: Double?
    /// Seconds since anything arrived from the Mac (about 1 at most on a healthy link).
    public var quietSeconds = 0.0
    /// Capture → receive delay; only meaningful when host and viewer share a clock (same Mac).
    public var latencyAvgMs: Double?
    public var latencyMaxMs: Double?
    public var transport: Transport = .tcp
    public var udpLossPercent: Double?
    public var fecRecovered = 0
    public var framesLost = 0
}

public struct StreamClientConfig: Sendable {
    public var host: String
    public var port: UInt16
    /// This device's long-term key.
    public var identity: DeviceIdentity
    /// The host key saved when pairing; nil when pairing now.
    public var pinnedHostKey: Data?
    /// One-time code + expected host fingerprint from the host's QR / link (pairing only).
    public var pairingCode: Data?
    public var expectedHostFingerprint: String?
    public var transport: Transport
    public var clientName: String
    /// Drop this fraction of incoming UDP packets (testing).
    public var simulatedLoss: Double
    /// Lose the direct path this many seconds after it opened, once (testing).
    public var simulatedDirectDeath: TimeInterval?
    /// Set when `host`/`port` is a Skyhand relay: the Mac's relay id to dial (TCP only).
    public var relayHostID: String?
    /// How that relay's key is checked.
    public var relayTrust = RelayServer.Trust.build
    var relay: RelayServer { var s = RelayServer(host: host, port: port); s.trust = relayTrust; return s }
    /// Skyhand Pro pass for the relay (App Store signed transaction); nil = free (setup only).
    public var relayPass: Data?
    /// Give up connecting after this long (shorter for LAN addresses, which answer at once when reachable).
    public var connectTimeout: TimeInterval = StreamClient.connectTimeout
    /// No video: only sealed services (answer a notification in the background). The Mac sends no stream config.
    public var servicesOnly = false
    /// No video until it is asked for: the stream config comes only then. (An older Mac sends both at once.)
    public var screenLater = false

    public init(host: String, port: UInt16 = RemoteProtocolConstants.defaultPort, identity: DeviceIdentity,
                pinnedHostKey: Data?, pairingCode: Data? = nil, expectedHostFingerprint: String? = nil,
                transport: Transport = .udp, clientName: String, simulatedLoss: Double = 0) {
        self.host = host
        self.port = port
        self.identity = identity
        self.pinnedHostKey = pinnedHostKey
        self.pairingCode = pairingCode
        self.expectedHostFingerprint = expectedHostFingerprint
        self.transport = transport
        self.clientName = clientName
        self.simulatedLoss = simulatedLoss
    }

    /// Capture→receive latency is only meaningful when host and client share a clock.
    public var isLocalHost: Bool { ["127.0.0.1", "localhost", "::1"].contains(host) }
}

/// Client side of the protocol (used by the macOS test viewer and the iOS app):
/// TCP handshake, UDP media with FEC/reassembly/keyframe recovery, feedback, input, stats.
/// Every callback runs on `queue`.
public final class StreamClient: @unchecked Sendable {
    public let options: StreamClientConfig
    public let queue = DispatchQueue(label: "skyhand.client.net", qos: .userInteractive)

    /// The host proved its identity (and, when pairing, the device is now paired: save `hostKey`).
    public var onAuthenticated: ((ClientHandshake.Result) -> Void)?
    /// Pairing through iCloud: the Mac is asking its user to allow this device. The connection stays
    /// open (no connect timeout) until the answer, at most `approvalTimeout`.
    public var onAwaitingApproval: (() -> Void)?
    public static let approvalTimeout: TimeInterval = 150
    private var awaitingApproval = false
    /// What the app wanted to send while the Mac was still asking (it reads nothing encrypted until
    /// its user allows this device, and would hang up); sent once the stream starts.
    private var heldForApproval: [Message] = []

    private func deliver(_ message: Message) {
        if awaitingApproval {
            switch message {
            case .ping, .pong, .input, .requestKeyframe: break   // stale by the time the Mac answers
            default: if heldForApproval.count < 64 { heldForApproval.append(message) }
            }
            return
        }
        connection?.send(message)
    }
    public var onConfig: ((StreamConfig) -> Void)?
    /// Running (and, when asked for, installed) apps on the Mac.
    public var onAppList: ((AppList) -> Void)?
    /// The Mac's clipboard changed (text).
    public var onClipboard: ((String) -> Void)?
    public var onHostStatus: ((HostStatus) -> Void)?
    public var onNotification: ((HostNotification) -> Void)?
    /// The Mac's sound (format once, then AAC packets), when asked for with ServiceMessage.audio(on:).
    public var onAudio: ((AudioMessage) -> Void)?
    /// Sealed service replies (screen text, agents).
    public var onService: ((ServiceMessage) -> Void)?
    /// frame, its format, the CoreMedia description, and whether the format changed since the last frame.
    public var onFrame: ((VideoFrame, VideoFormat, CMVideoFormatDescription, Bool) -> Void)?
    public var onStats: ((StreamStats) -> Void)?
    public var onClose: ((String?) -> Void)?

    private var connection: MessageConnection?
    public private(set) var config: StreamConfig?
    private var format: VideoFormat?
    private var formatDescription: CMVideoFormatDescription?
    private var formatChanged = false
    private var lastKeyframeRequest = Date.distantPast
    private var serverError: String?
    /// What `onClose` says begins with this when it is the other side's words.
    public static let refused = "the Mac said: "
    private var timer: DispatchSourceTimer?
    /// Last time anything arrived from the host (frames, pongs); a dead path is noticed within seconds.
    private var lastReceived = Date()
    public static let connectTimeout: TimeInterval = 8
    /// For a Mac that has answered with its key: a busy one can take many seconds to start its picture. Hanging up on
    /// it said that it couldn't be reached, and gave it the same work again.
    public static let startTimeout: TimeInterval = 20
    /// Long enough to sit out a hiccup of Wi-Fi or the relay, and for the Mac to bring the video back
    /// through the relay (4 s) in the same session. 4 s here cut connections that were about to recover.
    public static let silenceTimeout: TimeInterval = 10
    /// From here on the app says that the signal is weak.
    public static let weakSignalAfter: TimeInterval = 3
    /// Raised while the app is briefly away (Notification Center, a banner, the app switcher): iOS may
    /// pause delivery for a few seconds, which is not a lost connection.
    public var silenceAllowance: TimeInterval {
        get { queue.sync { allowance } }
        set { queue.async { self.allowance = newValue; self.lastReceived = Date() } }
    }
    private var allowance: TimeInterval = StreamClient.silenceTimeout
    private var opened = false

    private var frames = 0, bytes = 0, keyframes = 0
    private var latencySum = 0.0, latencyMax = 0.0
    private var rttMs: Double?
    private var windowStart = Date()

    // UDP media path
    private var udp: NWConnection?
    private var sessionID: SessionID?
    private var udpSealer: DatagramSealer?
    private var udpOpener: DatagramOpener?
    private var keys: SessionKeys?
    private var handshake: ClientHandshake?
    private var reassembler = FrameReassembler()
    private var udpTimer: DispatchSourceTimer?
    private var udpGotVideo = false
    /// Through the relay: the UDP socket that asks the relay's meeting point for the Mac's public address.
    private var punchConn: NWConnection?
    private var punchTimer: DispatchSourceTimer?
    /// Addresses being tried for the direct path (public, then LAN); the first one that answers wins.
    private var udpCandidates: [NWConnection] = []
    private var udpChosenAt: Date?
    /// Last datagram on the direct path, and last picture over TCP: together they tell when the Mac went back to the relay.
    private var lastDatagram = Date.distantPast
    private var lastTCPVideo = Date.distantPast
    private var directDeaths = 0
    /// onClose reason when a relayed session couldn't open a direct path; retry through the relay over TCP.
    public static let directPathFailed = "direct path unavailable"
    /// Extra sockets toward the Mac when the phone's NAT may be "hard". Needs a raised open-files limit
    /// (iOS starts at 256): `raiseOpenFileLimit()`.
    public static let birthdaySockets = 256

    /// Lets the process hold the extra sockets the direct-path search opens.
    public static func raiseOpenFileLimit(to wanted: rlim_t = 4096) {
        var r = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &r) == 0, r.rlim_cur < wanted else { return }
        r.rlim_cur = min(wanted, r.rlim_max)
        setrlimit(RLIMIT_NOFILE, &r)
    }
    private var lastUDPHello = Date.distantPast
    private var lastUDPKeyframeRequest = Date.distantPast
    private var lastFeedback = Date()
    private var inputSeq: UInt32 = 0
    private var feedbackWindow = FrameReassembler.WindowStats()
    private var statsWindow = FrameReassembler.WindowStats()
    private var simulatedDrops = 0

    public init(config: StreamClientConfig) {
        self.options = config
    }

    public func start() {
        let conn = options.relayHostID != nil
            ? MessageConnection.relay(options.relay, queue: queue)
            : MessageConnection(host: options.host, port: options.port, queue: queue)
        if let id = options.relayHostID { conn.preamble = SkyhandRelay.dialPreamble(hostID: id, pass: options.relayPass) }
        conn.onlyHandshakeBeforeKeys = true
        connection = conn
        conn.onReady = { [weak self, weak conn] in
            guard let self, let conn else { return }
            self.opened = true
            remoteLog("client", "connected to \(self.options.host):\(self.options.port)")
            let hs = ClientHandshake(identity: self.options.identity, pinnedHostKey: self.options.pinnedHostKey,
                                     pairingCode: self.options.pairingCode,
                                     expectedFingerprint: self.options.expectedHostFingerprint)
            self.handshake = hs
            conn.send(.hello(hs.makeHello(clientName: self.options.clientName, transport: self.options.transport,
                                                 servicesOnly: self.options.servicesOnly, screenLater: self.options.screenLater)))
            self.startTimer()
        }
        conn.onMessage = { [weak self] in
            self?.lastReceived = Date()
            if case .videoFrame = $0 { self?.lastTCPVideo = Date() }
            self?.handle($0)
        }
        conn.onClose = { [weak self] error in
            guard let self else { return }
            self.timer?.cancel()
            self.udpTimer?.cancel()
            self.udp?.cancel()
            self.punchTimer?.cancel()
            self.punchConn?.cancel()
            self.udpCandidates.forEach { $0.cancel() }
            self.onClose?(self.serverError ?? error.map { "\($0)" })
        }
        conn.start()
        giveUp(conn, began: .now(), at: options.connectTimeout)
    }

    /// How long to wait for the stream depends on how far it got: an address where nothing answers is given up after
    /// `connectTimeout`, so the next one gets its turn.
    private func giveUp(_ conn: MessageConnection, began: DispatchTime, at limit: TimeInterval) {
        queue.asyncAfter(deadline: began + limit) { [weak self, weak conn] in
            guard let self, let conn, conn === self.connection, !conn.isClosed, self.config == nil,
                  !self.awaitingApproval, !((self.options.servicesOnly || self.options.screenLater) && self.keys != nil) else { return }
            // Through the relay it is the relay that has answered so far, not the Mac.
            let patience = self.keys != nil ? Self.startTimeout : self.opened && self.options.relayHostID == nil ? Self.connectTimeout : limit
            guard patience <= limit else { self.giveUp(conn, began: began, at: patience); return }
            self.fail("timed out connecting to \(self.options.host):\(self.options.port)")
        }
    }

    /// Closes with a reason (onClose receives it, so callers know it wasn't a user disconnect).
    private func fail(_ reason: String) {
        if serverError == nil { serverError = reason }
        remoteLog("client", reason)
        connection?.close()
    }

    /// Over UDP, continuous events (moves, scrolls) go once; discrete ones (clicks, keys, text)
    /// go three times over ~30 ms with the same sequence number, and the host applies them once.
    /// Closes the connection; `onClose` fires with nil.
    public func stop() {
        queue.async { self.connection?.close() }
    }

    public func send(_ event: InputEvent) {
        queue.async {
            guard self.keys != nil else { return }
            guard let udp = self.udp, let session = self.sessionID, let key = self.keys?.udpMACKey else {
                self.deliver(.input(event))
                return
            }
            self.inputSeq &+= 1
            guard let raw = try? UDPControlPacket.input(session, seq: self.inputSeq, event).encoded(macKey: key),
                  let packet = self.udpSealer?.seal(raw) else { return }
            udp.send(content: packet, completion: .idempotent)
            if !event.isContinuous {
                for delay in [8, 30] {
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(delay)) {
                        udp.send(content: packet, completion: .idempotent)
                    }
                }
            }
        }
    }

    /// Puts text on the Mac's clipboard.
    public func sendClipboard(_ text: String) {
        queue.async { self.deliver(.clipboard(text)) }
    }

    /// Sends a service request sealed with this connection's keys (dropped if not authenticated yet).
    public func send(_ message: ServiceMessage) {
        queue.async {
            guard let keys = self.keys, let sealed = try? keys.seal(message) else { return }
            self.deliver(.sealed(sealed))
        }
    }

    public func power(_ action: PowerAction) {
        queue.async { self.deliver(.power(action)) }
    }

    public func requestApps(includeInstalled: Bool) {
        queue.async { self.deliver(.requestApps(AppListRequest(includeInstalled: includeInstalled))) }
    }

    /// The host answers with an updated app list.
    public func perform(_ action: AppAction) {
        queue.async { self.deliver(.appAction(action)) }
    }

    /// Ask the host to stream another of its displays; a new streamConfig follows.
    public func selectDisplay(_ index: Int) {
        queue.async { self.deliver(.selectDisplay(index)) }
    }

    /// Throttled: the host answers with a keyframe (plus parameter sets).
    public func requestKeyframe() {
        queue.async {
            guard Date().timeIntervalSince(self.lastKeyframeRequest) > 0.5 else { return }
            self.lastKeyframeRequest = Date()
            self.deliver(.requestKeyframe)
        }
    }

    private func handle(_ message: Message) {
        switch message {
        case .challenge(let c):
            guard let hs = handshake, keys == nil else { return }
            do {
                let (auth, result) = try hs.respond(to: c)
                keys = result.keys
                connection?.send(.auth(auth))
                // From here on every frame both ways is encrypted; the host switches as soon as it verifies us.
                let ck = result.keys.channel(isHost: false)
                connection?.enableEncryption(send: ck.tcpSend, receive: ck.tcpReceive)
                udpSealer = DatagramSealer(key: ck.udpSend)
                udpOpener = DatagramOpener(key: ck.udpReceive)
                remoteLog("client", "host \"\(result.hostName)\" verified (\(KeyFingerprint.of(result.hostKey)))"
                          + (result.paired ? ", pairing" : ""))
                onAuthenticated?(result)
                if c.needsApproval == true, options.pairingCode != nil {
                    awaitingApproval = true
                    remoteLog("client", "waiting for this device to be allowed on the Mac")
                    onAwaitingApproval?()
                    queue.asyncAfter(deadline: .now() + Self.approvalTimeout) { [weak self] in
                        guard let self, self.config == nil, self.connection?.isClosed == false else { return }
                        self.fail("nobody answered on the Mac in time")
                    }
                }
            } catch {
                fail("handshake failed: \(error)")
            }

        case .streamConfig(let c):
            guard let keys else { return }
            config = c
            awaitingApproval = false
            let held = heldForApproval
            heldForApproval = []
            held.forEach { connection?.send($0) }
            remoteLog("client", "stream \(c.codec) \(c.width)x\(c.height) px (\(Int(c.pointWidth))x\(Int(c.pointHeight)) pt) @\(c.fps)fps")
            onConfig?(c)
            if c.transport == .tcp, options.relayHostID != nil, directRetries == 0 { scheduleDirectRetry() }
            // udpCandidates not empty: an in-session upgrade from the relay is choosing its path already.
            if c.transport == .udp, udp == nil, udpCandidates.isEmpty {
                guard let port = c.udpPort.flatMap({ UInt16(exactly: $0) }) else {
                    remoteLog("client", "host did not provide UDP parameters")
                    connection?.close()
                    return
                }
                if options.relayHostID != nil {
                    startPunch(session: keys.udpSessionID, macKey: keys.udpMACKey)
                } else {
                    startUDP(host: options.host, port: port, session: keys.udpSessionID)
                }
            }

        case .videoFormat(let f):
            guard f != format else { return }
            do {
                formatDescription = try MediaUtils.formatDescription(from: f)
                format = f
                formatChanged = true
            } catch {
                remoteLog("client", "bad parameter sets: \(error)")
                formatDescription = nil
                format = nil
            }

        case .videoFrame(let frame):
            frames += 1
            bytes += frame.data.count
            if frame.isKeyframe { keyframes += 1 }
            if options.isLocalHost {
                let ms = Double(Int64(MediaUtils.hostTimeMicros) - Int64(frame.captureTimeMicros)) / 1000
                latencySum += ms
                latencyMax = max(latencyMax, ms)
            }
            guard let format, let formatDescription else {
                requestKeyframe()
                return
            }
            onFrame?(frame, format, formatDescription, formatChanged)
            formatChanged = false

        case .appList(let list):
            onAppList?(list)

        case .clipboard(let text):
            onClipboard?(text)

        case .hostStatus(let s):
            onHostStatus?(s)

        case .notification(let n):
            onNotification?(n)

        case .audio(let a):
            bytes += { if case .packet(let d) = a { return d.count } else { return 0 } }()
            onAudio?(a)

        case .sealed(let data):
            guard let keys, let m = try? keys.openService(data) else { return }
            onService?(m)

        case .pong(let t):
            rttMs = Double(MediaUtils.hostTimeMicros &- t) / 1000

        case .ping(let t):
            // The Mac times the link too (over TCP a reply waits behind queued video: that's the lag it adapts to).
            deliver(.pong(t))

        case .error(let text):
            // Until the first sealed frame anyone in between can write this: marked as not our own words.
            serverError = Self.refused + String(text.prefix(300).filter { !$0.isNewline })
            remoteLog("client", "host error: \(text.prefix(300))")

        default:
            break
        }
    }

    // MARK: UDP

    /// Reached the Mac through the relay: find its public UDP address at the relay's meeting point, then
    /// stream straight to it (both sides send first, which opens both NATs). Video never touches the relay.
    /// No video after 6 s: the networks don't allow it, so close and let the caller retry over TCP.
    /// On the relay with video over TCP: ask the Mac to look for a direct path again, and look from
    /// this side too. Nothing changes unless a path opens; then the Mac moves video to it within this
    /// session. Safe to call repeatedly (ignored while a search is running or once direct).
    public func tryDirectPath() {
        queue.async { [self] in attemptDirect() }
    }

    /// Video on the relay: look for a direct path by itself, like Tailscale keeps trying while on DERP:
    /// 1 s after the stream starts, then 20 s, 1, 2 and every 5 minutes, for as long as the session lasts.
    private var directRetries = 0
    private func scheduleDirectRetry() {
        let waits: [Double] = [1, 20, 60, 120, 300]
        let wait = waits[min(directRetries, waits.count - 1)]
        directRetries += 1
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.connection != nil, self.config?.transport == .tcp else { return }
            self.attemptDirect()
            self.scheduleDirectRetry()
        }
    }

    private func attemptDirect() {
        do {
            guard options.relayHostID != nil, let keys, connection != nil, config?.transport == .tcp,
                  udp == nil, punchConn == nil, udpCandidates.isEmpty else { return }
            guard let sealed = try? keys.seal(ServiceMessage.tryDirect) else { return }
            deliver(.sealed(sealed))
            startPunch(session: keys.udpSessionID, macKey: keys.udpMACKey, background: true)
        }
    }

    private func startPunch(session: SessionID, macKey: SymmetricKey, background: Bool = false) {
        sessionID = session
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        let nw = NWConnection(host: NWEndpoint.Host(options.host), port: NWEndpoint.Port(rawValue: options.port)!,
                              using: params)
        punchConn = nw
        nw.start(queue: queue)
        receivePunch(nw, session: session)
        // Includes our LAN addresses, in case the Mac is behind the same router; nil until the socket
        // knows its local port.
        var hello: Data? {
            guard case .hostPort(_, let lp)? = self.punchConn?.currentPath?.localEndpoint else { return nil }
            let local = SkyhandRelay.localIPv4().map { "\($0):\(lp.rawValue)" }.joined(separator: ",")
            return Data("KP1 \(SkyhandRelay.punchID(macKey: macKey)) p \(local)".trimmingCharacters(in: .whitespaces).utf8)
        }
        let start = Date()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(300))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if self.udpGotVideo {
                remoteLog("client", "direct path open: video no longer goes through the relay")
                self.punchTimer?.cancel()
                self.punchConn?.cancel()
                self.punchConn = nil
                return
            }
            if Date().timeIntervalSince(start) > 11 {   // the Mac sprays for up to ~9 s
                self.punchTimer?.cancel()
                if background {
                    // Stay on the relay; the caller tries again later.
                    remoteLog("client", "no direct path this time; video stays on the relay")
                    self.punchTimer = nil
                    self.punchConn?.cancel()
                    self.punchConn = nil
                    self.udpTimer?.cancel()
                    self.udpTimer = nil
                    for c in self.udpCandidates { c.cancel() }
                    self.udpCandidates = []
                    self.udp?.cancel()
                    self.udp = nil
                } else {
                    self.fail(Self.directPathFailed)
                }
                return
            }
            if self.udpCandidates.isEmpty, self.udp == nil, let hello { self.punchConn?.send(content: hello, completion: .idempotent) }
        }
        t.resume()
        punchTimer = t
        remoteLog("client", "through the relay: looking for a direct path")
    }

    private func receivePunch(_ nw: NWConnection, session: SessionID) {
        nw.receiveMessage { [weak self, weak nw] data, _, _, error in
            guard let self, let nw, nw === self.punchConn else { return }
            if self.udp == nil, self.udpCandidates.isEmpty, let data, let text = String(data: data, encoding: .utf8),
               case .hostPort(_, let localPort)? = nw.currentPath?.localEndpoint {
                let candidates = SkyhandRelay.parsePeerLine(text)
                if !candidates.isEmpty {
                    remoteLog("client", "Mac is at " + candidates.map { "\($0.0):\($0.1)" }.joined(separator: ", ")
                              + "; sending to it directly")
                    self.startCandidates(candidates, session: session, localPort: localPort)
                }
            }
            if error == nil { self.receivePunch(nw, session: session) }
        }
    }

    /// One UDP socket per address, all from the port the relay saw. Hellos go to all of them; the first
    /// that gets anything back becomes the media path and the rest are closed.
    private func startCandidates(_ list: [(String, UInt16)], session: SessionID, localPort: NWEndpoint.Port) {
        sessionID = session
        for (host, port) in list {
            let params = NWParameters.udp
            params.serviceClass = .interactiveVideo
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = .hostPort(host: "0.0.0.0", port: localPort)
            let nw = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
            udpCandidates.append(nw)
            nw.start(queue: queue)
            receiveUDP(nw)
            // The same, from a socket the system picks: on IPv6-only carrier networks (NAT64/464XLAT)
            // a socket pinned to an IPv4 port can't reach an IPv4 address at all.
            let free = NWParameters.udp
            free.serviceClass = .interactiveVideo
            let nw2 = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: free)
            udpCandidates.append(nw2)
            nw2.start(queue: queue)
            receiveUDP(nw2)
            // And pinned to the relay-seen port on IPv6: on 464XLAT the carrier's NAT64 usually keeps
            // that port, so this socket goes out as exactly the address the Mac is already sending to.
            if !SkyhandRelay.isPrivate(host) {
                let v6 = NWParameters.udp
                v6.serviceClass = .interactiveVideo
                v6.allowLocalEndpointReuse = true
                v6.requiredLocalEndpoint = .hostPort(host: "::", port: localPort)
                let nw3 = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: v6)
                udpCandidates.append(nw3)
                nw3.start(queue: queue)
                receiveUDP(nw3)
            }
        }
        // Many carriers' NATs pick a new public port for every destination, so the port the relay saw
        // is not the one our packets to the Mac come from. Open many ports toward the Mac's public
        // address (the "birthday" trick); the Mac sprays probes at our likely ports, and with 256 of
        // ours and thousands of its probes, one almost surely meets.
        if let (host, port) = list.first(where: { !SkyhandRelay.isPrivate($0.0) }) {
            for _ in 0..<Self.birthdaySockets {
                let params = NWParameters.udp
                params.serviceClass = .interactiveVideo
                let nw = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
                udpCandidates.append(nw)
                nw.start(queue: queue)
                receiveUDP(nw)
            }
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.udpTick() }
        t.resume()
        udpTimer = t
    }

    private func choose(_ nw: NWConnection) {
        udp = nw
        udpChosenAt = Date()
        for other in udpCandidates where other !== nw { other.cancel() }
        udpCandidates = []
        remoteLog("client", "UDP media path → \(nw.endpoint) (direct)")
    }

    private func startUDP(host: String, port: UInt16, session: SessionID, localPort: NWEndpoint.Port? = nil) {
        sessionID = session
        let params = NWParameters.udp
        params.serviceClass = .interactiveVideo
        if let localPort {
            // Same local port the relay saw, so the Mac's packets come back through the hole we opened.
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = .hostPort(host: "0.0.0.0", port: localPort)
        }
        let nw = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
        udp = nw
        nw.stateUpdateHandler = { state in
            if case .failed(let error) = state { remoteLog("client", "UDP failed: \(error)") }
        }
        nw.start(queue: queue)
        receiveUDP(nw)
        remoteLog("client", "UDP media path → \(host):\(port), FEC 1/\(config?.fecGroupSize ?? 0)")

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.udpTick() }
        t.resume()
        udpTimer = t
    }

    private func receiveUDP(_ nw: NWConnection) {
        nw.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                if self.udp == nil, self.udpCandidates.contains(where: { $0 === nw }) { self.choose(nw) }
                guard self.udp === nw else { return }
                self.lastReceived = Date()
                self.handleDatagram(data)
            }
            if error == nil, nw.state != .cancelled { self.receiveUDP(nw) }
        }
    }

    private func handleDatagram(_ data: Data) {
        if options.simulatedLoss > 0, Double.random(in: 0..<1) < options.simulatedLoss {
            simulatedDrops += 1
            return
        }
        if let after = options.simulatedDirectDeath, directDeaths == 0, let at = udpChosenAt, Date().timeIntervalSince(at) > after { return }
        guard let plain = udpOpener?.open(data) else { return }   // forged, corrupted or replayed
        lastDatagram = Date()
        do {
            process(try reassembler.receive(plain, now: ProcessInfo.processInfo.systemUptime))
        } catch {
            remoteLog("client", "bad datagram: \(error)")
        }
    }

    private func process(_ events: [FrameReassembler.Event]) {
        for event in events {
            switch event {
            case .frame(let f):
                udpGotVideo = true
                if let format = f.format { handle(.videoFormat(format)) }
                handle(.videoFrame(f.frame))
            case .lost(let seq):
                remoteLog("client", "frame \(seq) lost (FEC could not repair) → requesting keyframe")
                sendFeedback(wantKeyframe: true)
            }
        }
    }

    private func udpTick() {
        guard let session = sessionID else { return }
        let now = Date()
        // Keep (re)sending hello until video flows (and for a second after picking a direct path, so the
        // Mac binds to that one); it also refreshes NAT/Tailscale state.
        let targets = udp.map { [$0] } ?? udpCandidates
        let settling = udpChosenAt.map { now.timeIntervalSince($0) < 1 } ?? false
        let interval = settling ? 0.1 : (targets.count > 64 ? 0.5 : 0.25)   // ~500 packets/s at most while searching
        if !udpGotVideo || settling, !targets.isEmpty, now.timeIntervalSince(lastUDPHello) > interval,
           let raw = try? UDPControlPacket.hello(session).encoded(macKey: keys!.udpMACKey),
           let hello = udpSealer?.seal(raw) {
            lastUDPHello = now
            for t in targets { t.send(content: hello, completion: .idempotent) }
        }
        guard udp != nil else { return }
        if options.relayHostID != nil, lastTCPVideo > lastDatagram, now.timeIntervalSince(lastDatagram) > 2, !settling {
            directPathDied()
            return
        }
        process(reassembler.poll(now: ProcessInfo.processInfo.systemUptime))
        if reassembler.isWaitingForKeyframe, udpGotVideo, now.timeIntervalSince(lastUDPKeyframeRequest) > 0.25 {
            sendFeedback(wantKeyframe: true)
        } else if now.timeIntervalSince(lastFeedback) >= 0.5 {
            sendFeedback(wantKeyframe: false)
        }
    }

    /// The direct path stopped carrying anything and the Mac has gone back to sending the picture through
    /// the relay: input goes that way again too, and the search for a direct path starts over.
    private func directPathDied() {
        remoteLog("client", "direct path lost: back on the relay")
        directDeaths += 1
        udpTimer?.cancel()
        udpTimer = nil
        udp?.cancel()
        udp = nil
        udpChosenAt = nil
        udpGotVideo = false
        punchTimer?.cancel()
        punchTimer = nil
        punchConn?.cancel()
        punchConn = nil
        reassembler = FrameReassembler()
        for wait in [5.0, 30] { queue.asyncAfter(deadline: .now() + wait) { [weak self] in self?.attemptDirect() } }
    }

    private func sendFeedback(wantKeyframe: Bool) {
        guard let session = sessionID, let udp else { return }
        let w = reassembler.takeWindowStats()
        statsWindow.packetsReceived += w.packetsReceived
        statsWindow.packetsExpected += w.packetsExpected
        statsWindow.recoveredByFEC += w.recoveredByFEC
        statsWindow.framesLost += w.framesLost
        // Packets we threw away on purpose still count as lost for the host.
        let f = UDPFeedback(packetsReceived: UInt32(clamping: w.packetsReceived),
                            packetsExpected: UInt32(clamping: max(w.packetsExpected, w.packetsReceived)),
                            framesLost: UInt32(clamping: w.framesLost),
                            rttMicros: UInt32(clamping: Int((rttMs ?? 0) * 1000)),
                            wantKeyframe: wantKeyframe)
        if let raw = try? UDPControlPacket.feedback(session, f).encoded(macKey: keys!.udpMACKey),
           let packet = udpSealer?.seal(raw) {
            udp.send(content: packet, completion: .idempotent)
        }
        lastFeedback = Date()
        if wantKeyframe { lastUDPKeyframeRequest = Date() }
    }

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
        windowStart = Date()
    }

    private func tick() {
        // Before the stream too, once the Mac answers pings (not while someone there still has to allow this device).
        if config != nil || (keys != nil && !awaitingApproval), Date().timeIntervalSince(lastReceived) > allowance {
            fail("connection lost (nothing from the host for \(Int(allowance)) s)")
            return
        }
        let dt = Date().timeIntervalSince(windowStart)
        var s = StreamStats()
        s.fps = Double(frames) / dt
        s.mbps = Double(bytes) * 8 / dt / 1_000_000
        s.keyframes = keyframes
        s.rttMs = rttMs
        s.quietSeconds = Date().timeIntervalSince(lastReceived)
        if udp != nil {
            s.transport = .udp
            let expected = statsWindow.packetsExpected  // simulated drops are already missing from `received`
            if expected > 0 {
                s.udpLossPercent = 100 * Double(expected - min(expected, statsWindow.packetsReceived)) / Double(expected)
            }
            s.fecRecovered = statsWindow.recoveredByFEC
            s.framesLost = statsWindow.framesLost
            statsWindow = FrameReassembler.WindowStats()
            simulatedDrops = 0
        }
        if options.isLocalHost, frames > 0 {
            s.latencyAvgMs = latencySum / Double(frames)
            s.latencyMaxMs = latencyMax
        }
        onStats?(s)
        frames = 0; bytes = 0; keyframes = 0; latencySum = 0; latencyMax = 0
        windowStart = Date()
        // Not before the keys: a Mac that is slow to say who it is would answer this in the clear, right behind its
        // challenge, where only encrypted messages are taken any more.
        if keys != nil { deliver(.ping(MediaUtils.hostTimeMicros)) }
    }
}

extension StreamStats {
    public var summary: String {
        var parts = [String(format: "%.0f fps", fps), String(format: "%.1f Mbps", mbps)]
        if let l = latencyAvgMs, let m = latencyMaxMs { parts.append(String(format: "capture→recv %.1f ms (max %.1f)", l, m)) }
        if let r = rttMs { parts.append(String(format: "rtt %.1f ms", r)) }
        if keyframes > 0 { parts.append("\(keyframes) keyframe(s)") }
        if transport == .udp {
            var u = "udp"
            if let l = udpLossPercent { u += String(format: " loss %.1f%%", l) }
            if fecRecovered > 0 { u += " · FEC fixed \(fecRecovered)" }
            if framesLost > 0 { u += " · lost \(framesLost) frame(s)" }
            parts.append(u)
        }
        return parts.joined(separator: " · ")
    }
}
