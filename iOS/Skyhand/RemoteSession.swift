import AVFoundation
import LocalAuthentication
import Network
import Combine
import RemoteClient
import RemoteMedia
import RemoteProtocol
import UIKit
import UniformTypeIdentifiers

enum InputMode: String, CaseIterable {
    /// Finger moves the pointer relatively, like a laptop trackpad (precise on a small screen).
    case trackpad
    /// Tap where you want to click.
    case direct
}

/// Owns the StreamClient, the decoded-video sink and the virtual cursor, and keeps the
/// connection alive: tries each of the Mac's addresses, reconnects with backoff when the link
/// drops, and reconnects at once when the phone switches network (Wi-Fi ⇄ cellular).
@MainActor
final class RemoteSession: ObservableObject {
    enum State: Equatable {
        case idle
        case connecting(String)
        case streaming
        /// The link dropped (or the app was in the background); trying again automatically.
        case reconnecting(String)
        case failed(String)

        var showsStream: Bool {
            switch self {
            case .connecting, .streaming, .reconnecting: return true
            default: return false
            }
        }
    }

    private enum Target {
        case host(SavedHost)
        case pairing(PairingInvite)
        /// A Mac found through iCloud, connecting for the first time: pairs with the code from its
        /// iCloud entry, over the same paths as a paired Mac.
        case iCloud(SavedHost, code: Data)

        var name: String {
            switch self {
            case .host(let h), .iCloud(let h, _): return h.name
            case .pairing(let i): return i.hostName
            }
        }
        var addresses: [String] {
            switch self {
            // Direct paths first (same Wi-Fi, Tailscale), the relay last.
            case .host(let h), .iCloud(let h, _):
                let relay = RelaySettings.server(for: h) == nil ? [] : [RelaySettings.marker]
                // Skip paths this phone can't use right now, so a reconnect on mobile data goes straight to
                // the relay instead of waiting out home-network addresses first.
                let usable = h.addresses.filter(NetworkNow.canTry)
                return (usable.isEmpty && relay.isEmpty ? h.addresses : usable) + relay
            case .pairing(let i): return i.addresses
            }
        }
        var port: UInt16 {
            switch self {
            case .host(let h), .iCloud(let h, _): return h.port
            case .pairing(let i): return i.port
            }
        }
        /// Not paired yet: give up after a few tries instead of retrying for ever.
        var isPairing: Bool {
            if case .host = self { return false }
            return true
        }
    }

    @Published private(set) var state: State = .idle
    /// Connection stats arrive every second. They live in their own object so only the stats chip
    /// redraws; published here they redrew the whole stream screen, and an open menu flickered and
    /// jumped back to its top each time.
    let statsFeed = StatsFeed()
    var stats: StreamStats { statsFeed.stats }
    @Published private(set) var streamConfig: StreamConfig?
    @Published var inputMode: InputMode = .trackpad
    @Published var showStats = false
    /// The on-screen keyboard is up: the screen moves above it and floating controls step aside.
    @Published var typing = false
    /// The "send to Mac" sheet (text, secrets, 2FA codes, quick replies, snippets).
    @Published var showSend = false
    /// The "type here" box at the bottom of the screen.
    @Published var typeBoxOpen = false
    var insertWaiters: [String: (Bool) -> Void] = [:]
    /// This session goes through the Skyhand relay (not the same Wi-Fi or Tailscale).
    @Published private(set) var viaRelay = false
    /// Free relay time left today for this Mac, while the picture comes through Skyhand's server without Pro;
    /// nil when there is no limit (a direct path, Pro, or a relay that sets none).
    @Published private(set) var relaySecondsLeft: Int?
    private var relayWarnedAt = Int.max
    private var relayAskedAt = Date.distantPast
    /// The networks didn't allow a direct path this time: stream through the relay over TCP.
    private var relayDirectFailed = false

    /// The Mac's sound plays on the phone (on by default; follows the ring/silent switch).
    @Published var macSound = UserDefaults.standard.object(forKey: "macSound") as? Bool ?? true
    let audioPlayer = MacAudioPlayer()

    /// How this phone's NAT behaves on the current network (checked when the relay is involved).
    @Published private(set) var phoneNAT: NATProbe.Kind?

    /// The address this session is using (a Mac address, or the relay marker).
    @Published private(set) var connectedAddress: String?

    enum Route { case lan, tailscale, directOverInternet, relayed }
    /// How the picture is travelling: same Wi-Fi, Tailscale, straight across the internet, or via the Skyhand server.
    var route: Route {
        if viaRelay { return stats.transport == .udp ? .directOverInternet : .relayed }
        return connectedAddress.map(TailscaleCheck.isTailscale) == true ? .tailscale : .lan
    }
    /// The Mac's picture is on this screen (or it is connected and has none to send): the home screen makes way.
    @Published private(set) var showsPicture = false {
        didSet { if showsPicture { Self.closedScreen = false } }
    }
    /// Connected for the agent chats alone: the Mac sends no picture and the home screen stays.
    @Published private(set) var withoutPicture = false
    /// Something in those chats is to be seen on the Mac's screen: go there once they close.
    private var screenWanted = false
    /// The Mac's screen was closed by hand the last time. Skyhand then opens on the home screen, connected.
    static var closedScreen: Bool {
        get { UserDefaults.standard.bool(forKey: "closedScreen") }
        set { UserDefaults.standard.set(newValue, forKey: "closedScreen") }
    }
    /// Set after a successful pairing, so the host list can highlight it.
    @Published private(set) var justPaired: String?
    /// Pairing through iCloud: the Mac is asking its user to allow this iPhone.
    @Published private(set) var awaitingApproval = false
    /// What the last failed attempt was, so the home screen can offer the right next step
    /// (try this Mac again, or scan a fresh pairing code).
    @Published private(set) var failedHost: SavedHost?
    @Published private(set) var failedWhilePairing = false
    /// The Mac answered that it doesn't have this iPhone in its list: only pairing again helps, trying again doesn't.
    @Published private(set) var failedNotPaired = false

    /// Normalized pointer position on the Mac screen (0…1).
    private(set) var cursor = CGPoint(x: 0.5, y: 0.5)
    /// Set by the screen view; receives decoded-ready sample buffers on the main thread.
    var videoSink: ((CMSampleBuffer, _ flush: Bool) -> Void)?
    /// Whether the layer behind `videoSink` has a picture on it, not just one on its way.
    var videoReady: (() -> Bool)?
    /// Takes the last picture off that layer.
    var clearPicture: (() -> Void)?
    private var waitsForPicture = false
    /// A small view of the screen on another page. While set, the pictures go there instead.
    var peekSink: ((CMSampleBuffer, _ flush: Bool) -> Void)? {
        didSet {
            guard (peekSink == nil) != (oldValue == nil) else { return }
            // The other view starts from a whole picture, not from changes to one it never had.
            sinkWaitsForKeyframe = true
            requestKeyframe()
        }
    }
    private var sinkWaitsForKeyframe = false
    /// Set by the screen view; shows/hides the soft keyboard.
    var toggleKeyboard: (() -> Void)?
    /// Set by the screen view; back to the whole screen.
    var resetZoom: (() -> Void)?
    /// Set by the screen view; moves the zoomed view by this many screen points (zooms in first if needed).
    var panView: ((CGPoint) -> Void)?
    /// Set by the screen view; a point in window coordinates → normalized Mac coordinates (through the zoom).
    var normalizeWindowPoint: ((CGPoint) -> CGPoint)?
    /// Live Preview (and, in the full build, Agent Bridge's permission questions and Guardian).
    let bridge = BridgeStore()
    /// A window to open live once connected (from tapping an agent's notification).
    var pendingWindowID: UInt32?
    let files = FileStore()
    @Published var ocr: OCRState = .idle
    var snapshotUse: SnapshotUse = .copy
    /// The part last read for its text, so that it can be tried again or used as a picture.
    var readArea: (rect: NormRect, purpose: OCRState.Purpose)?
    var readID = ""
    /// Why the Mac couldn't read it, kept while the iPhone tries.
    var readProblem: String?
    /// Screen parts the Mac is watching for changes.
    @Published var watchCount = 0
    /// Mac screen brightness / keyboard light / sound, as last reported.
    @Published var macControls: MacControlsState?
    /// Brightness and keyboard light before "Hide screen", to bring back.
    var beforeDark: (Double?, Double?)?
    @Published var screenHidden = false
    /// A box was chosen for "watch": the setup sheet asks how.
    @Published var watchSetup: NormRect?
    /// Result of a long (scrolling) capture.
    @Published var longCapture: LongCaptureResult?
    /// Screen parts saved for reuse (watch them again with one tap).
    @Published var savedSpots: [SavedSpot] = SavedSpot.load() {
        didSet { SavedSpot.store(savedSpots) }
    }
    /// Set by the screen view: zoom so this window rectangle fills the screen.
    var zoomToWindowRect: ((CGRect) -> Void)?
    /// Video stopped on the Mac (agent page), to save data; restored on close.
    @Published var videoPaused = false
    /// Keeps the pointer in sight when zoomed (set by the screen view).
    var followCursor: (() -> Void)?
    /// Left button held down by the control pad's "drag" toggle.
    @Published private(set) var dragLocked = false
    /// Current zoom of the screen view (1 = whole Mac screen visible).
    @Published var zoom: CGFloat = 1
    /// ⌘ is held on the Mac while the app switcher is open.
    @Published private(set) var appSwitcherOpen = false

    /// Apps open on the Mac (refreshed when the apps sheet opens and after each action).
    @Published private(set) var runningApps: [RunningAppInfo] = []
    @Published private(set) var installedApps: [InstalledAppInfo] = []
    @Published private(set) var canListWindows = true
    @Published private(set) var appsLoaded = false
    #if DEBUG
    /// Screenshots: demo apps, nothing from a real Mac.
    func demoApps(running: [RunningAppInfo], installed: [InstalledAppInfo]) {
        runningApps = running; installedApps = installed; canListWindows = true; appsLoaded = true
    }

    /// Screenshots: a failed attempt, with the text the real reason gives.
    func demoFailure(_ reason: String, host: SavedHost?) {
        failedHost = host
        failedWhilePairing = host == nil
        failedNotPaired = reason.contains("not paired")
        state = .failed(Self.friendly(reason))
    }

    /// `MenuWatch`: the stream screen without a Mac.
    func demoStreaming(width: Int = 1920, height: Int = 1080) {
        showsPicture = true
        streamConfig = StreamConfig(width: width, height: height, pointWidth: Double(width), pointHeight: Double(height), fps: 60, codec: .hevc,
                                    displays: [DisplayInfo(index: 0, name: "Built-in", width: width, height: height, isMain: true),
                                               DisplayInfo(index: 1, name: "Studio Display", width: 2560, height: 1440, isMain: false)],
                                    displayIndex: 0)
        state = .streaming
    }

    /// `MenuWatch`: what changes by itself during a live connection, one kind after the other.
    /// Nothing here is shown in a menu, so an open menu must not notice any of it.
    func demoLiveUpdates(_ n: Int) {
        statsFeed.stats.fps = Double(30 + n % 30)
        switch n % 8 {
        case 0: hostStatus = HostStatus(batteryPercent: n % 100, charging: false, onACPower: false, diskFreeBytes: 1, diskTotalBytes: 2,
                                        uptimeSeconds: n, macOSVersion: "27", screenLocked: false, keepingAwake: false)
        case 1: relaySecondsLeft = n % 16 == 1 ? 1200 : nil
        case 2: viaRelay.toggle()
        case 3: let apps = runningApps; runningApps = apps
        case 4: toast = n % 16 == 4 ? "clipboard" : nil
        case 5: macControls = MacControlsState(brightness: nil, keyboard: nil, volume: Double(n % 10) / 10, muted: false, curtain: screenHidden)
        case 6: let c = streamConfig; streamConfig = c
        default:
            objectWillChange.send()
        }
    }
    #endif

    /// Battery, disk, lock state of the Mac (every 15 s while connected).
    @Published private(set) var hostStatus: HostStatus?
    /// Shown briefly at the top when the Mac's clipboard arrives on the phone.
    @Published var toast: String?

    var displays: [DisplayInfo] { streamConfig?.displays ?? [] }
    var displayIndex: Int { streamConfig?.displayIndex ?? 0 }

    let hosts: HostStore
    private let identity = DeviceKeychain.identity()
    private var client: StreamClient?
    var clientForServices: StreamClient? { client }
    private var target: Target?
    private var addressIndex = 0
    private var failures = 0
    /// Once a session has streamed, drops are retried indefinitely (until the user disconnects).
    private var hasStreamed = false
    private var retryWork: DispatchWorkItem?
    private var suspended = false
    private let pathMonitor = NWPathMonitor()
    private var lastInterfaces: [String] = []

    var transport: Transport {
        Transport(rawValue: UserDefaults.standard.string(forKey: "transport") ?? "") ?? .udp
    }

    init(hosts: HostStore) {
        self.hosts = hosts
        DeviceKeychain.removeLegacyToken()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let interfaces = path.availableInterfaces.map(\.name)
            let ok = path.status == .satisfied
            NetworkNow.onLAN = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor in self?.networkChanged(interfaces: interfaces, satisfied: ok) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "skyhand.path"))
    }

    var deviceFingerprint: String { identity.fingerprint }
    var targetName: String? { target?.name }
    /// The saved Mac being shown (nil while pairing).
    var currentHost: SavedHost? {
        if case .host(let h) = target { return hosts.host(h.id) ?? h }
        return nil
    }

    /// The saved Mac this is about, also while it is being paired through iCloud.
    var connectingHost: SavedHost? {
        switch target {
        case .host(let h)?, .iCloud(let h, _)?: return hosts.host(h.id) ?? h
        default: return nil
        }
    }

    /// `via`: the address known to work right now; nil: try them in order. `withoutPicture`: for the agent chats alone.
    func connect(to host: SavedHost, via: String? = nil, withoutPicture: Bool = false) {
        let host = hosts.host(host.id) ?? host
        if host.needsICloudPairing {
            guard !AppLock.shared.locked else { return }   // it asks for Face ID itself
            if let q = RelayQuestion(about: host) { relayQuestion = q; return }
            pairThroughICloud(host)
        } else {
            start(.host(host), via: via, withoutPicture: withoutPicture)
        }
    }

    /// Closing the agent chats that were opened from the home screen: on to the Mac's screen if something in them
    /// asked for it, else the connection has done its work.
    func agentsClosed() {
        guard withoutPicture else { return }
        if case .failed = state { withoutPicture = false; videoPaused = false; return }   // the home screen says why
        guard screenWanted, state.showsStream else { disconnect(); return }
        withoutPicture = false
        videoPaused = true
        setVideoPaused(false)
        if streamConfig != nil { dontWaitForPicture() }   // else the config is still to come, and does it
    }

    func wantScreen() { screenWanted = true }

    /// First connection to a Mac found through iCloud. Face ID (or the passcode) first, so someone who
    /// picks up this iPhone unlocked can't add it to the Mac; then the Mac asks its own user.
    private func pairThroughICloud(_ host: SavedHost) {
        guard let code = hosts.iCloudCode(for: host), let host = hosts.host(host.id) else {
            failedHost = nil
            failedWhilePairing = false
            state = .failed(String(localized: "\(host.name) is no longer in your iCloud Keychain. Turn on “Show this Mac on my Apple Account devices” in Skyhand on the Mac, or pair with a QR code."))
            return
        }
        guard host.needsICloudPairing else { start(.host(host)); return }   // the Mac lists this iPhone already
        let ctx = LAContext()
        ctx.evaluatePolicy(.deviceOwnerAuthentication,
                           localizedReason: String(localized: "Pair this iPhone with \(host.name)")) { [weak self] ok, error in
            Task { @MainActor in
                guard let self else { return }
                if ok {
                    self.start(.iCloud(host, code: code))
                } else if (error as? LAError)?.code == .passcodeNotSet {
                    // No passcode means no Face ID either: nothing here shows it is the owner holding the iPhone.
                    self.failedHost = nil
                    self.state = .failed(String(localized: "Set a passcode on this iPhone first: pairing through your Apple Account asks for Face ID or the passcode. Or pair with a QR code."))
                }
            }
        }
    }


    /// A Mac on a server of its owner's own: this iPhone's owner is told first (ConnectView shows the question).
    @Published var relayQuestion: RelayQuestion?

    func pair(with invite: PairingInvite, serverAgreed: Bool = false) {
        guard invite.relay == nil || serverAgreed else { relayQuestion = RelayQuestion(invite); return }
        start(.pairing(invite))
    }

    private func start(_ t: Target, via: String? = nil, withoutPicture: Bool = false) {
        disconnect()
        target = t
        self.withoutPicture = withoutPicture
        if withoutPicture { videoPaused = true }
        addressIndex = via.flatMap { t.addresses.firstIndex(of: $0) } ?? 0
        failures = 0
        relayDirectFailed = false
        hasStreamed = false
        showsPicture = false
        lastDrop = nil
        justPaired = nil
        failedHost = nil
        failedWhilePairing = false
        failedNotPaired = false
        awaitingApproval = false
        state = .connecting(t.name)
        UIApplication.shared.isIdleTimerDisabled = true
        startClient()
    }

    /// No picture (screen recording not allowed there, or paused): don't wait for one.
    private func dontWaitForPicture() {
        guard let client, !showsPicture, !withoutPicture else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.client === client, !self.withoutPicture else { return }
            self.showsPicture = true
        }
    }

    /// The home screen goes once the picture is really drawn under it; the 1.5 s limit after connecting still holds.
    private func showWhenDrawn(_ client: StreamClient) {
        waitsForPicture = true
        Task { @MainActor [weak self] in
            var steady = 0   // a few turns in a row: the first layout of the Mac's screen is done too
            while let self, self.client === client, !self.showsPicture, steady < 4 {
                steady = self.videoReady?() ?? true ? steady + 1 : 0
                try? await Task.sleep(for: .milliseconds(30))
            }
            guard let self else { return }
            self.waitsForPicture = false
            if self.client === client { self.showsPicture = true }
        }
    }

    private func isConnected(via address: String) {
        state = .streaming
        hasStreamed = true
        failures = 0
        if case .host(let h)? = target { hosts.markConnected(h.id, via: address) }
        connectedServices()
        if viaRelay { checkNAT() }
        reportLastDrop()
    }

    func disconnect() {
        if showsPicture { Self.closedScreen = true }
        if withoutPicture { withoutPicture = false; videoPaused = false }
        screenWanted = false
        // Tell the Mac this is on purpose (it may lock itself now rather than wait for us to come back).
        if state == .streaming { client?.send(ServiceMessage.leaving) }
        endGrace(suspend: false)
        pausedForBackground = false
        retryWork?.cancel()
        retryWork = nil
        target = nil
        showsPicture = false
        suspended = false
        stopClient()
        bridge.reset()
        state = .idle
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var graceWork: DispatchWorkItem?
    private var interfacesAtSuspend: [String] = []
    private var pausedForBackground = false

    /// Notification Center, a banner, Control Center, the app switcher: the app is still on screen.
    /// Keep everything open and just tolerate a pause in delivery.
    func becomeInactive() {
        client?.silenceAllowance = 30
    }

    /// The app left the screen. Keep the connection for a short grace period (iOS allows about 30 s
    /// of background time), so a quick look at another app or the lock screen resumes instantly.
    func enterBackground() {
        guard target != nil, !suspended, client != nil else { suspend(); return }
        client?.silenceAllowance = 30
        // Nothing to look at: stop the video (no data, no relay traffic) but keep the session.
        if !videoPaused { setVideoPaused(true); pausedForBackground = true }
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "kite-grace") { [weak self] in
                self?.endGrace(suspend: true)
            }
        }
        let work = DispatchWorkItem { [weak self] in self?.endGrace(suspend: true) }
        graceWork?.cancel()
        graceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: work)
    }

    private func endGrace(suspend doSuspend: Bool) {
        graceWork?.cancel()
        graceWork = nil
        if doSuspend {
            if pausedForBackground { videoPaused = false; pausedForBackground = false }   // a new connection starts with video on
            suspend()
        }
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    /// App went to the background for longer: iOS would freeze the sockets anyway, so close cleanly
    /// but remember where we were.
    func suspend() {
        guard target != nil else { return }
        suspended = true
        retryWork?.cancel()
        stopClient()
        interfacesAtSuspend = lastInterfaces
        noteDrop("Skyhand was in the background")
        if hasStreamed { state = .reconnecting(String(localized: "Paused while in the background")) }
    }

    func resume() {
        guard !AppLock.shared.locked else { return }   // called again once it is opened
        endGrace(suspend: false)
        if !suspended, let client {
            // Still connected: back to normal, and a fresh keyframe so the picture is sharp at once.
            client.silenceAllowance = StreamClient.silenceTimeout
            if pausedForBackground { pausedForBackground = false; setVideoPaused(false) }   // also asks for a keyframe
            else { client.requestKeyframe() }
            return
        }
        guard suspended, let t = target else { return }
        suspended = false
        // Same network as before: reuse what worked (the last good address, and skip a direct-path
        // attempt that already failed here). A new network may allow a direct path.
        if lastInterfaces != interfacesAtSuspend { relayDirectFailed = false }
        state = hasStreamed ? .reconnecting(String(localized: "Reconnecting…")) : .connecting(t.name)
        startClient()
    }

    private func stopClient() {
        if appSwitcherOpen { closeAppSwitcher(cancel: true) }
        if dragLocked { setDragLock(false) }
        awaitingApproval = false
        guard let client else { return }
        self.client = nil
        audioPlayer.stop()
        client.stop()
        streamConfig = nil
    }

    /// Ask two STUN servers how this phone's NAT maps ports, show it in the stats, and tell the Mac
    /// (its log then has both sides' NAT types next to the direct-path attempt).
    private func checkNAT() {
        Task.detached(priority: .utility) { [weak self] in
            let result = NATProbe.run()
            let v6 = SkyhandRelay.globalIPv6().isEmpty ? "no global IPv6" : "has global IPv6"
            let clat = SkyhandRelay.localIPv4().contains { $0.hasPrefix("192.0.0.") } ? ", IPv6-only network (464XLAT)" : ""
            await MainActor.run {
                guard let self else { return }
                self.phoneNAT = result.kind
                self.send(.natReport("\(result); \(v6)\(clat)"))
            }
        }
    }

    /// On the relay, but Tailscale can now reach the Mac (the user just switched it on):
    /// move to Tailscale. Checked when the app comes back and every few seconds while relayed.
    func upgradeToTailscaleIfPossible() {
        guard case .host? = target, viaRelay, client != nil, !suspended,
              let index = target?.addresses.firstIndex(where: TailscaleCheck.isTailscale),
              TailscaleCheck.phoneHasTailscaleAddress() else { return }
        retryWork?.cancel()
        stopClient()
        addressIndex = index
        failures = 0
        state = .reconnecting(String(localized: "Found a direct path. Switching…"))
        startClient()
    }

    private var hasPro: Bool {
        false
    }

    private func askRelayTimeLeft() async -> Int? {
        // Somebody's own server has whatever rules its owner gave it; what is said here is about Skyhand's.
        guard case .host(let h)? = target, let relay = RelaySettings.server(for: h), !relay.isOwn, let key = h.hostKeyData else { return nil }
        return await RelayAllowance.secondsLeft(relay, hostID: SkyhandRelay.hostID(publicKey: key))
    }

    /// Called every few seconds while a session is on screen: asks the relay once a minute how much free
    /// time is left, and says so before it runs out.
    func checkRelayTime() {
        guard client != nil, route == .relayed, !hasPro else {
            if relaySecondsLeft != nil { relaySecondsLeft = nil }   // setting it redraws every view, even to the same value
            return
        }
        guard Date().timeIntervalSince(relayAskedAt) > 60 else { return }
        relayAskedAt = Date()
        let asking = client
        Task {
            let left = await askRelayTimeLeft()
            guard client === asking, route == .relayed else { return }
            relaySecondsLeft = left
            guard let left else { return }
            if left > 300 { relayWarnedAt = .max }
            // Once at 5 minutes and once at the last one.
            for limit in [60, 300] where left <= limit {
                if relayWarnedAt > limit {
                    relayWarnedAt = limit
                    let minutes = max(1, (left + 59) / 60)
                    showToast(left == 0
                        ? String(localized: "Today’s free time through Skyhand’s server is used up. Looking for a direct connection…")
                        : String(localized: "\(minutes) min of free time through Skyhand’s server left today"))
                }
                break
            }
        }
    }

    private func networkChanged(interfaces: [String], satisfied: Bool) {
        defer { lastInterfaces = interfaces }
        guard target != nil, !suspended, satisfied, !lastInterfaces.isEmpty, interfaces != lastInterfaces else { return }
        // A new network path: the old sockets are bound to an interface that may be gone.
        retryWork?.cancel()
        relayDirectFailed = false   // a new network may allow a direct path
        noteDrop("the phone's network changed (\(lastInterfaces.joined(separator: "+")) → \(interfaces.joined(separator: "+")))")
        stopClient()
        if hasStreamed { state = .reconnecting(String(localized: "Network changed. Reconnecting…")) }
        startClient()
    }

    private func startClient() {
        guard let target else { return }
        // Not before the owner has opened Skyhand (AppLock): resume() goes on from here.
        guard !AppLock.shared.locked else { suspended = true; return }
        let address = target.addresses[addressIndex % max(1, target.addresses.count)]
        var config = StreamClientConfig(host: address, port: target.port, identity: identity, pinnedHostKey: nil,
                                        transport: transport, clientName: UIDevice.current.name)
        // Home addresses and IPv6 either answer at once or not at all (a firewall drops it): don't wait long.
        if SkyhandRelay.isPrivate(address) || SkyhandRelay.isIPv6(address) { config.connectTimeout = 3 }
        switch target {
        case .host(let h), .iCloud(let h, _):
            if case .iCloud(_, let code) = target {
                // Same handshake as a QR code: the code from the Mac's iCloud entry, and its key must match.
                config.pairingCode = code
                config.expectedHostFingerprint = h.fingerprint
            } else {
                config.pinnedHostKey = h.hostKeyData
            }
            if address == RelaySettings.marker, let relay = RelaySettings.server(for: h), let key = h.hostKeyData {
                config.host = relay.host
                config.port = relay.port
                config.relayTrust = relay.trust
                // Like Tailscale: picture first through the relay, then the client looks for a direct path
                // in the background and moves video to it inside the same session (about a second later).
                config.transport = .tcp
                config.relayHostID = SkyhandRelay.hostID(publicKey: key)
            }
        case .pairing(let invite):
            config.pairingCode = invite.code
            config.expectedHostFingerprint = invite.hostFingerprint
        }
        config.screenLater = withoutPicture
        viaRelay = config.relayHostID != nil
        relayAskedAt = .distantPast
        connectedAddress = address
        let client = StreamClient(config: config)
        self.client = client

        client.onAuthenticated = { [weak self] result in
            Task { @MainActor in
                guard let self, self.client === client, case .pairing(let invite)? = self.target else { return }
                // Paired: remember the Mac (public key + addresses) and stop using the one-time code. Under the name
                // the user said yes to, not one the Mac comes up with afterwards.
                let saved = self.hosts.upsert(name: invite.hostName.isEmpty ? result.hostName : invite.hostName, addresses: invite.addresses,
                                              port: invite.port, hostKey: result.hostKey, relay: invite.relay)
                self.target = .host(saved)
                self.justPaired = saved.name
            }
        }
        client.onAwaitingApproval = { [weak self] in
            Task { @MainActor in
                guard let self, self.client === client else { return }
                self.awaitingApproval = true
            }
        }
        client.onConfig = { [weak self] config in
            Task { @MainActor in
                guard let self, self.client === client else { return }
                self.awaitingApproval = false
                if case .iCloud(let h, _)? = self.target {
                    // The Mac allowed this iPhone: an ordinary paired Mac from here on.
                    self.hosts.confirmICloudPaired(h.id)
                    self.target = .host(self.hosts.host(h.id) ?? h)
                    self.justPaired = h.name
                }
                self.streamConfig = config
                self.isConnected(via: address)
                self.dontWaitForPicture()
            }
        }
        client.onClipboard = { [weak self] text in
            Task { @MainActor in
                guard let self, self.client === client else { return }
                // Copy on the Mac → paste on the phone, and not on from there to the user's other devices.
                UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
                let preview = text.count > 40 ? "\(text.prefix(40))…" : text
                self.showToast(String(localized: "From Mac clipboard: \(preview)"))
            }
        }
        client.onHostStatus = { [weak self] status in
            Task { @MainActor in
                guard let self, self.client === client else { return }
                // Without the screen the Mac sends no stream config; this is its first word then.
                if self.withoutPicture, self.state != .streaming { self.isConnected(via: address) }
                self.hostStatus = status
                if case .host(let h)? = self.target {
                    if let a = status.addresses { self.hosts.learnAddresses(h.id, a) }
                    self.hosts.learnRelay(h.id, status.relay)
                }
                if case .host(let h)? = self.target {
                    self.hosts.update(h.id) {
                        if let m = status.model { $0.model = m.keeping($0.model) }
                        if let l = status.light { $0.light = l.isValid ? l : nil }   // sent but empty: too dark there
                    }
                }
            }
        }
        let player = audioPlayer
        client.onAudio = { message in player.handle(message) }
        client.onNotification = { notification in
            Task { @MainActor in Notifications.show(notification) }
        }
        client.onService = { [weak self] message in
            Task { @MainActor in
                guard let self, self.client === client else { return }
                self.handleService(message)
            }
        }
        client.onAppList = { [weak self] list in
            Task { @MainActor in
                guard let self, self.client === client else { return }
                self.runningApps = list.running
                if let installed = list.installed { self.installedApps = installed }
                self.canListWindows = list.canListWindows
                self.appsLoaded = true
            }
        }
        client.onFrame = { [weak self] frame, _, desc, changed in
            // Build the sample buffer off the main thread; hand it to the layer on main.
            guard let sample = try? MediaUtils.sampleBuffer(for: frame, format: desc) else { return }
            Task { @MainActor in
                guard let self, self.client === client else { return }
                var flush = changed
                if self.sinkWaitsForKeyframe {
                    guard frame.isKeyframe else { return }
                    self.sinkWaitsForKeyframe = false
                    flush = true
                }
                (self.peekSink ?? self.videoSink)?(sample, flush)
                if !self.showsPicture, !self.withoutPicture, !self.waitsForPicture, self.state == .streaming { self.showWhenDrawn(client) }
            }
        }
        client.onStats = { [weak self] stats in
            Task { @MainActor in
                guard let self, self.client === client else { return }
                self.statsFeed.stats = stats
                if stats.quietSeconds >= StreamClient.weakSignalAfter, UIApplication.shared.applicationState == .active {
                    self.showToast(String(localized: "Weak signal. Waiting for the Mac…"))
                }
            }
        }
        client.onClose = { [weak self] reason in
            Task { @MainActor in
                guard let self, self.client === client else { return }
                self.client = nil
                self.streamConfig = nil
                self.files.connectionLost()
                if self.ocr.busyText != nil { self.ocr = .idle }   // its answer will not come any more
                self.connectionEnded(reason ?? "connection closed")
            }
        }
        client.start()
    }

    private func noteFailure(_ t: Target) {
        switch t {
        case .host(let h), .iCloud(let h, _): failedHost = hosts.host(h.id) ?? h; failedWhilePairing = false
        case .pairing: failedHost = nil; failedWhilePairing = true
        }
    }

    /// Dismiss a failure message on the home screen.
    func clearFailure() {
        if case .failed = state { state = .idle }
        failedHost = nil
        failedWhilePairing = false
        failedNotPaired = false
    }

    /// Why the last connection ended, told to the Mac once we are back: its log then has both sides.
    private var lastDrop: (reason: String, at: Date)?

    private func noteDrop(_ reason: String) {
        guard hasStreamed, lastDrop == nil else { return }   // the first reason, not those of failed retries
        let s = statsFeed.stats
        var text = "\(reason); \(viaRelay ? "control through the relay" : "direct"), video over \(s.transport.rawValue)"
        if let r = s.rttMs { text += String(format: ", rtt %.0f ms", r) }
        if let l = s.udpLossPercent { text += String(format: ", loss %.0f%%", l) }
        lastDrop = (text, Date())
    }

    private func reportLastDrop() {
        guard let d = lastDrop else { return }
        lastDrop = nil
        send(.linkReport(String(format: "back after %.0f s; the connection before ended: ", Date().timeIntervalSince(d.at)) + d.reason))
    }

    private func connectionEnded(_ reason: String) {
        guard let target, !suspended else { return }
        noteDrop(reason)
        if reason == StreamClient.directPathFailed, !relayDirectFailed {
            // Same relay, straight away, video through the Skyhand server this time.
            relayDirectFailed = true
            startClient()
            return
        }
        awaitingApproval = false
        if let left = relaySecondsLeft, left <= 90, viaRelay, reason != Self.relayTimeUsedUp {
            // Probably the relay closing a session whose free time ran out: ask, instead of reconnecting for ever.
            relaySecondsLeft = nil
            state = .reconnecting(String(localized: "Connection lost. Reconnecting…"))
            Task {
                let now = await askRelayTimeLeft()
                guard self.target != nil, client == nil, !suspended else { return }
                connectionEnded(now == 0 ? Self.relayTimeUsedUp : reason)
            }
            return
        }
        if Self.isPermanent(reason) {
            var message = Self.friendly(reason)
            if case .host(let h) = target, h.iCloud != nil, reason.contains("not paired") { hosts.syncICloud() }
            if case .host(let h) = target, h.iCloud != nil, reason.contains("not paired"), hosts.host(h.id) == nil {
                // Unpaired on the Mac: it leaves this iPhone too (the pairing sheet can add it back). The refusal alone
                // proves nothing, anyone in between can write it: the Mac's own list in iCloud has to say so.
                hosts.removedOnMacNotice = nil   // said here
                message = String(localized: "This iPhone was removed on \(h.name), so it was removed here too. To use it again, add it from Pair a Mac.")
            }
            if case .iCloud = target, reason.contains("pairing code") {
                message = String(localized: "The Mac’s entry in iCloud has changed. Wait a minute for iCloud to catch up, then connect again.")
            }
            noteFailure(target)
            failedNotPaired = reason.contains("not paired")
            if let h = failedHost, hosts.host(h.id) == nil { failedHost = nil }
            self.target = nil
            state = .failed(message)
            UIApplication.shared.isIdleTimerDisabled = false
            return
        }
        failures += 1
        addressIndex += 1
        let addresses = max(1, target.addresses.count)
        // Pairing gives up after trying every address twice. A paired Mac is retried until the
        // user cancels: it may be waking up, or Tailscale may still be connecting.
        if target.isPairing, failures >= addresses * 2 {
            noteFailure(target)
            self.target = nil
            state = .failed(Self.friendly(reason))
            UIApplication.shared.isIdleTimerDisabled = false
            return
        }
        // Quick retries across addresses, then back off to at most 5 s.
        let round = failures / addresses
        let delay = failures % addresses != 0 ? 0.1 : min(5, 0.5 * pow(2, Double(round)))
        state = hasStreamed || failures >= addresses ? .reconnecting(Self.friendly(reason)) : .connecting(target.name)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.target != nil, self.client == nil, !self.suspended else { return }
                self.startClient()
            }
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private static let relayTimeUsedUp = "free relay time used up"

    /// Failures that retrying cannot fix.
    private static func isPermanent(_ reason: String) -> Bool {
        ["not paired", "host key changed", "pairing code", "version mismatch", "signature check",
         "not allowed on the Mac", "nobody answered on the Mac", "asking about another device",
         "open Skyhand on the Mac", "no display on the Mac", relayTimeUsedUp].contains {
            reason.contains($0)
        }
    }

    func requestKeyframe() { client?.requestKeyframe() }

    // MARK: Clipboard, power

    /// Puts text from the phone on the Mac's clipboard.
    func sendClipboard(_ text: String) {
        client?.sendClipboard(text)
        showToast(String(localized: "Sent clipboard to Mac"))
    }

    func power(_ action: PowerAction) {
        client?.power(action)
    }

    func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.toast == text { self?.toast = nil }
        }
    }

    func refreshApps() {
        client?.requestApps(includeInstalled: installedApps.isEmpty)
    }

    func perform(_ action: AppAction) {
        client?.perform(action)
    }

    /// Live Preview: stream only this window (nil = the whole display again).
    func selectWindow(_ id: UInt32?) {
        resetZoom?()
        cursor = CGPoint(x: 0.5, y: 0.5)
        send(.selectWindow(id))
    }

    func selectDisplay(_ index: Int) {
        guard index != displayIndex else { return }
        resetZoom?()
        cursor = CGPoint(x: 0.5, y: 0.5)
        client?.selectDisplay(index)
    }

    // MARK: Shortcuts

    enum Shortcut: CaseIterable {
        case spotlight, missionControl, appWindows, spaceLeft, spaceRight, showDesktop, copy, paste, undo, closeWindow

        var title: String {
            switch self {
            case .spotlight: return String(localized: "Spotlight (search and open apps)")
            case .missionControl: return String(localized: "Mission Control (all windows)")
            case .appWindows: return String(localized: "This app’s windows")
            case .spaceLeft: return String(localized: "Space to the left")
            case .spaceRight: return String(localized: "Space to the right")
            case .showDesktop: return String(localized: "Show desktop")
            case .copy: return String(localized: "Copy ⌘C")
            case .paste: return String(localized: "Paste ⌘V")
            case .undo: return String(localized: "Undo ⌘Z")
            case .closeWindow: return String(localized: "Close window ⌘W")
            }
        }

        var symbol: String {
            switch self {
            case .spotlight: return "magnifyingglass"
            case .missionControl: return "rectangle.3.group"
            case .appWindows: return "macwindow.on.rectangle"
            case .spaceLeft: return "arrow.left.square"
            case .spaceRight: return "arrow.right.square"
            case .showDesktop: return "menubar.dock.rectangle"
            case .copy: return "doc.on.doc"
            case .paste: return "doc.on.clipboard"
            case .undo: return "arrow.uturn.backward"
            case .closeWindow: return "xmark.square"
            }
        }

        /// macOS default shortcuts.
        var chord: (UInt16, Modifiers) {
            switch self {
            case .spotlight: return (KeyMap.space, .command)
            case .missionControl: return (KeyMap.up, .control)
            case .appWindows: return (KeyMap.down, .control)
            case .spaceLeft: return (KeyMap.left, .control)
            case .spaceRight: return (KeyMap.right, .control)
            case .showDesktop: return (103, [])                 // F11
            case .copy: return (8, .command)
            case .paste: return (9, .command)
            case .undo: return (6, .command)
            case .closeWindow: return (13, .command)
            }
        }
    }

    func run(_ shortcut: Shortcut) {
        let (code, mods) = shortcut.chord
        chord(code, mods)
    }

    /// Presses the modifier keys themselves too: system shortcuts (Spotlight, Mission Control,
    /// the app switcher) only react to real modifier presses, not just flags on the key.
    func chord(_ code: UInt16, _ mods: Modifiers) {
        let keys = KeyMap.modifierKeys(mods)
        var held: Modifiers = []
        for (m, k) in keys {
            held.insert(m)
            send(.key(keyCode: k, down: true, modifiers: held))
        }
        send(.key(keyCode: code, down: true, modifiers: mods))
        send(.key(keyCode: code, down: false, modifiers: mods))
        for (m, k) in keys.reversed() {
            held.remove(m)
            send(.key(keyCode: k, down: false, modifiers: held))
        }
    }

    // MARK: App switcher (⌘Tab held open)

    func openAppSwitcher() {
        guard !appSwitcherOpen else { return appSwitcherNext() }
        appSwitcherOpen = true
        send(.key(keyCode: KeyMap.command, down: true, modifiers: .command))
        appSwitcherNext()
    }

    func appSwitcherNext() {
        send(.key(keyCode: KeyMap.tab, down: true, modifiers: .command))
        send(.key(keyCode: KeyMap.tab, down: false, modifiers: .command))
    }

    func appSwitcherPrevious() {
        send(.key(keyCode: KeyMap.shift, down: true, modifiers: [.command, .shift]))
        send(.key(keyCode: KeyMap.tab, down: true, modifiers: [.command, .shift]))
        send(.key(keyCode: KeyMap.tab, down: false, modifiers: [.command, .shift]))
        send(.key(keyCode: KeyMap.shift, down: false, modifiers: .command))
    }

    /// Releases ⌘: the Mac switches to the highlighted app.
    func closeAppSwitcher(cancel: Bool = false) {
        guard appSwitcherOpen else { return }
        if cancel {
            send(.key(keyCode: KeyMap.escape, down: true, modifiers: .command))
            send(.key(keyCode: KeyMap.escape, down: false, modifiers: .command))
        }
        send(.key(keyCode: KeyMap.command, down: false, modifiers: []))
        appSwitcherOpen = false
    }

    // MARK: Input

    func send(_ event: InputEvent) { client?.send(event) }

    func moveCursor(to p: CGPoint) {
        cursor = CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
        send(.mouseMove(x: cursor.x, y: cursor.y))
    }

    func moveCursor(by d: CGPoint) {
        moveCursor(to: CGPoint(x: cursor.x + d.x, y: cursor.y + d.y))
    }

    private var lastClick: (time: Date, button: MouseButton, count: Int)?

    /// Click at the current cursor; consecutive quick clicks become double/triple clicks on the Mac.
    func click(_ button: MouseButton = .left) {
        let now = Date()
        var count = 1
        if let last = lastClick, last.button == button, now.timeIntervalSince(last.time) < 0.4 {
            count = min(last.count + 1, 3)
        }
        lastClick = (now, button, count)
        send(.mouseDown(button: button, x: cursor.x, y: cursor.y, clickCount: count))
        send(.mouseUp(button: button, x: cursor.x, y: cursor.y, clickCount: count))
    }

    private var heldCount: [MouseButton: Int] = [:]

    /// A button pressed and held on the pad: down now, up on release. Quick repeats still count as
    /// double / triple clicks, and moving the pointer in between drags.
    func buttonDown(_ button: MouseButton) {
        let now = Date()
        var count = 1
        if let last = lastClick, last.button == button, now.timeIntervalSince(last.time) < 0.4 {
            count = min(last.count + 1, 3)
        }
        lastClick = (now, button, count)
        heldCount[button] = count
        send(.mouseDown(button: button, x: cursor.x, y: cursor.y, clickCount: count))
    }

    func buttonUp(_ button: MouseButton) {
        guard let count = heldCount.removeValue(forKey: button) else { return }
        send(.mouseUp(button: button, x: cursor.x, y: cursor.y, clickCount: count))
    }

    func press(_ button: MouseButton, down: Bool) {
        send(down ? .mouseDown(button: button, x: cursor.x, y: cursor.y, clickCount: 1)
                  : .mouseUp(button: button, x: cursor.x, y: cursor.y, clickCount: 1))
    }

    func setDragLock(_ on: Bool) {
        guard on != dragLocked else { return }
        dragLocked = on
        press(.left, down: on)
    }

    func scroll(dx: Double, dy: Double) {
        send(.scroll(dx: dx, dy: dy))
    }

    func key(_ code: UInt16, modifiers: Modifiers = []) {
        send(.key(keyCode: code, down: true, modifiers: modifiers))
        send(.key(keyCode: code, down: false, modifiers: modifiers))
    }

    func type(_ text: String) {
        send(.text(text))
    }

    /// Pastes `text` into the focused field on the Mac (Return after it if `enter`).
    func insertText(_ text: String, enter: Bool, done: @escaping (Bool) -> Void) {
        let id = UUID().uuidString
        insertWaiters[id] = done
        send(.insertText(id: id, text: text, enter: enter))
        // No answer (link dropped): let the user try again, text kept.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, let w = self.insertWaiters.removeValue(forKey: id) else { return }
            self.showToast(String(localized: "The Mac didn’t respond. Try sending again."))
            w(false)
        }
    }

    /// Spaces (desktops) and Mission Control, the same as the trackpad swipes on the Mac.
    func space(_ direction: Int) {
        chord(direction < 0 ? KeyMap.left : KeyMap.right, .control)
    }

    func missionControl() { chord(KeyMap.up, .control) }
    func appExpose() { chord(KeyMap.down, .control) }

    private static func friendly(_ reason: String) -> String {
        if reason.contains("not paired") {
            return String(localized: "This Mac doesn’t have this iPhone in its list any more, so pair it again. On the Mac, choose “Pair a new device” from the Skyhand menu, then scan the code here.")
        }
        if reason.contains("host key changed") {
            return String(localized: "The Mac’s key has changed. If you just reinstalled Skyhand, pair again. If not, another device may be pretending to be your Mac.")
        }
        if reason.contains("pairing code") { return String(localized: "The pairing code is wrong or has expired. Open a new QR code from the menu on the Mac.") }
        if reason.contains("not allowed on the Mac") { return String(localized: "This iPhone was not allowed on the Mac. Try again in a few minutes and choose Allow on the Mac’s screen.") }
        if reason.contains("nobody answered on the Mac") { return String(localized: "Nobody chose Allow on the Mac in time. Connect again when you are at the Mac.") }
        if reason.contains("asking about another device") { return String(localized: "The Mac is asking about another device right now. Answer that on the Mac, then try again.") }
        if reason.contains("open Skyhand on the Mac") { return String(localized: "Open Skyhand on the Mac, then connect again so it can ask to allow this iPhone.") }
        if reason.contains("no display on the Mac") {
            return String(localized: "The Mac has no picture to send because no display is connected to it. Connect one, then try again.")
        }
        if reason == relayTimeUsedUp {
            return String(localized: "Today’s 30 free minutes through Skyhand’s server are used up. A direct connection, such as the same Wi-Fi, still works without a limit. Skyhand Pro has no limit.")
        }
        if reason.contains("version mismatch") { return String(localized: "The app and the Mac are on different versions. Update both.") }
        if reason.contains("timed out") || reason.contains("Connection refused") || reason.contains("ECONNREFUSED") {
            return String(localized: "Can’t reach the Mac. Check that the Mac is on and connected to the internet, and that Skyhand is running.")
        }
        // "connection closed": the Mac hung up (Skyhand restarting there); the others: the network did.
        if ["connection lost", "connection closed", "Connection reset", "ECONNRESET", "ECONNABORTED", "ENOTCONN", "ETIMEDOUT",
            "Operation timed out", "Socket is not connected"].contains(where: reason.contains) { return String(localized: "Connection lost. Reconnecting…") }
        // Words from the other side that Skyhand doesn't know: anyone in between can write them, so they aren't shown.
        if reason.hasPrefix(StreamClient.refused) { return String(localized: "The Mac ended the connection. Try again in a moment.") }
        return reason
    }
}

/// See `RemoteSession.statsFeed`.
@MainActor
final class StatsFeed: ObservableObject {
    @Published var stats = StreamStats()
}
