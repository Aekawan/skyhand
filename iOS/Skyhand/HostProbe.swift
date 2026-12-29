import Foundation
import Network
import RemoteClient
import RemoteProtocol
import UIKit

/// "Is the Mac reachable right now?" A plain TCP connect to each saved address this network can reach (all at
/// once, 2 s), and when none answers, whether the Mac is connected to the Skyhand server. No handshake.
enum HostProbe {
    /// Straight to the Mac.
    static func isOnline(_ host: SavedHost, port: UInt16? = nil) async -> Bool {
        let usable = host.addresses.filter(NetworkNow.canTry)
        return await withTaskGroup(of: Bool.self) { group in
            for address in usable.prefix(8) { group.addTask { await tryConnect(address, port ?? host.port) } }
            for await up in group where up { group.cancelAll(); return true }
            return false
        }
    }

    /// Through the Skyhand server; false when it is switched off.
    static func isOnRelay(_ host: SavedHost) async -> Bool {
        guard let relay = RelaySettings.server(for: host), let key = host.hostKeyData else { return false }
        return await RelayPresence.isOnline(relay, hostID: SkyhandRelay.hostID(publicKey: key))
    }

    private static func tryConnect(_ address: String, _ port: UInt16) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let conn = NWConnection(host: NWEndpoint.Host(address), port: nwPort, using: .tcp)
        return await withCheckedContinuation { cont in
            let lock = NSLock()
            var done = false
            func finish(_ ok: Bool) {
                lock.lock(); defer { lock.unlock() }
                guard !done else { return }
                done = true
                conn.cancel()
                cont.resume(returning: ok)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                case .waiting: finish(false)
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { finish(false) }
        }
    }
}

/// What the home screen knows about each saved Mac. The one in the middle is held on to: a connection without the
/// Mac's picture (MacLink) that tells how it is and takes orders. The others are looked up every 10 seconds.
@MainActor
final class HostWatch: ObservableObject {
    struct Status: Equatable {
        /// nil: not known yet.
        var online: Bool?
        /// Only the unlock helper answers: the Mac waits at its login window.
        var loginWindow = false
        var waking = false
        /// What the Mac says about itself. Set only while the connection to it is open.
        var now: MacNow?
        /// The address that connection goes to; nil: through Skyhand's server.
        var address: String?
        /// Skyhand on the Mac is from before it could be looked after from here.
        var tooOld = false
        /// It hangs up on us, though it has been looked after from here before: remote access is paused there.
        var refuses = false
        /// Put to sleep from this screen.
        var resting = false
        /// The order being carried out.
        var doing: MacOrder.Action?
    }
    @Published private var known: [SavedHost.ID: Status] = [:]
    /// Why the last order didn't work, until the next one.
    @Published var trouble: String?
    /// The iPhone itself has no network.
    @Published private(set) var offline = false
    /// Goes up with each change of network: whatever was known about reaching a Mac is out of date.
    @Published private(set) var network = 0
    /// The server is asked at most every 30 seconds per Mac.
    private var relay: [SavedHost.ID: (at: Date, online: Bool)] = [:]
    private var links: [SavedHost.ID: MacLinkClient] = [:]
    private let paths = NWPathMonitor()
    private var interfaces: [String]?

    init() {
        paths.pathUpdateHandler = { [weak self] path in
            let names = path.availableInterfaces.map(\.name), ok = path.status == .satisfied
            NetworkNow.onLAN = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor in self?.networkIs(names, ok) }
        }
        paths.start(queue: DispatchQueue(label: "skyhand.home.path"))
    }
    deinit { paths.cancel() }

    private func networkIs(_ names: [String], _ ok: Bool) {
        if offline == ok { offline = !ok }
        defer { interfaces = names }
        guard let before = interfaces, before != names else { return }
        relay = [:]
        network += 1
    }

    subscript(_ host: SavedHost) -> Status { known[host.id] ?? Status() }
    func status(_ host: SavedHost?) -> Status? { host.map { self[$0] } }
    private func change(_ id: SavedHost.ID, _ f: (inout Status) -> Void) {
        var s = known[id] ?? Status()
        f(&s)
        if known[id] != s { known[id] = s }
    }

    #if DEBUG
    /// Screenshots: a made-up status that no probe replaces.
    func demo(_ status: Status, for host: SavedHost) { if known[host.id] != status { known[host.id] = status } }
    #endif

    /// `hold`: stay connected to it for as long as this runs.
    func watch(_ host: SavedHost, hold: Bool, hosts: HostStore) async {
        // Awake the last time: one look without an answer may be a hiccup, so look again before saying it sleeps.
        var missed = Self.asleep.contains(host.id) ? 1 : 0
        // Without the server nobody would tell that it is up again: look for ourselves when Skyhand is opened again.
        if self[host].resting, !RelaySettings.enabled, Date().timeIntervalSince(restedAt[host.id] ?? .distantPast) > 90 { stopResting(host) }
        while !Task.isCancelled {
            let host = hosts.host(host.id) ?? host   // its addresses may have become known since
            if self[host].resting {
                await rest(host)
            } else {
                // The quick question goes out at the same time, for the answer when the Mac can't be held on to.
                let look = Task { await probe(host) }
                if hold, let c = await open(host) {
                    look.cancel()
                    missed = 0
                    let since = Date()
                    await stay(c, host, hosts)
                    // Straight back in, unless the Mac keeps hanging up.
                    if Date().timeIntervalSince(since) < 5 { try? await Task.sleep(for: .seconds(2)) }
                    continue
                }
                let seen = await look.value
                guard !Task.isCancelled else { return }
                missed = seen.up || seen.login ? 0 : missed + 1
                if seen.up || seen.login { Self.asleep.remove(host.id); if seen.up { Seen.note(host.id) } } else if missed > 1 { Self.asleep.insert(host.id) }
                change(host.id) {
                    $0.loginWindow = seen.login
                    $0.online = seen.up ? true : missed > 1 || seen.login ? false : nil
                }
            }
            try? await Task.sleep(for: .seconds(missed == 1 ? 1 : 10))
        }
    }

    // MARK: Holding on to it

    private func open(_ host: SavedHost) async -> MacLinkClient? {
        guard let key = host.hostKeyData, !AppLock.shared.locked else { return nil }
        var relay: MacLinkClient.Relay?
        if let server = RelaySettings.server(for: host) {
            relay = .init(server, pass: nil)
        }
        do {
            let c = try await MacLinkClient.connect(identity: DeviceKeychain.identity(), name: UIDevice.current.name, hostKey: key,
                                                    addresses: host.addresses.filter(NetworkNow.canTry), port: host.port, relay: relay)
            guard !Task.isCancelled else { c.close(); return nil }
            return c
        } catch {
            // Hung up without a word: a Skyhand from before this does that, and one whose owner paused remote access.
            let hungUp = error as? MacLinkClient.Problem == .macTooOld, before = Seen.linked(host.id)
            if !Task.isCancelled { change(host.id) { $0.tooOld = hungUp && !before; $0.refuses = hungUp && before } }
            return nil
        }
    }

    /// Until the connection ends, or this screen goes away.
    private func stay(_ c: MacLinkClient, _ host: SavedHost, _ hosts: HostStore) async {
        links[host.id] = c
        Seen.noteLinked(host.id)
        Self.asleep.remove(host.id)
        var asked: String?
        for await now in c.news {
            change(host.id) {
                $0.online = true; $0.loginWindow = false; $0.tooOld = false; $0.refuses = false
                $0.now = now; $0.address = c.address
            }
            if let a = now.addresses { hosts.learnAddresses(host.id, a) }
            hosts.learnRelay(host.id, now.relay)
            let known = hosts.host(host.id)?.model
            if let m = now.model?.keeping(known), m != known { hosts.update(host.id) { $0.model = m } }
            // Another desktop picture than the one we have: asked for once, and nothing waits for it.
            if let p = now.picture, p != asked, p != hosts.host(host.id)?.picture {
                asked = p
                Task { if let p = await c.picture(), MacPictures.save(p, for: host.id) { hosts.update(host.id) { $0.picture = p.id } } }
            }
        }
        c.close()
        Seen.note(host.id)
        // A newer connection may have taken its place already.
        guard links[host.id] === c else { return }
        links[host.id] = nil
        // Not connected any more, so nothing here says that it is: ask again.
        change(host.id) { $0.now = nil; $0.address = nil; $0.doing = nil; $0.online = $0.resting ? false : nil }
    }

    func order(_ action: MacOrder.Action, on: Bool = true, _ host: SavedHost) {
        guard let c = links[host.id], self[host].doing == nil else { return }
        trouble = nil
        change(host.id) { $0.doing = action }
        Task {
            var problem: String?
            do {
                if let p = try await c.order(action, on: on) {
                    problem = p == .unknown ? String(localized: "Update Skyhand on the Mac to do this from here.")
                        : action == .lock ? String(localized: "The Mac didn’t lock. Check that Skyhand has Accessibility permission on the Mac.")
                        : String(localized: "The Mac didn’t do it. Try again.")
                }
            } catch { problem = String(localized: "The connection dropped before the Mac answered. Try again.") }
            change(host.id) { $0.doing = nil }
            trouble = problem
            if action == .sleep, problem == nil { slept(host, c) }
            UINotificationFeedbackGenerator().notificationOccurred(problem == nil ? .success : .error)
        }
    }

    // MARK: Asleep by order

    private func slept(_ host: SavedHost, _ c: MacLinkClient) {
        Self.asleep.insert(host.id)
        relay[host.id] = nil
        restedAt[host.id] = Date()
        change(host.id) { $0.resting = true; $0.online = false; $0.now = nil; $0.address = nil }
        c.close()
    }
    private var restedAt: [SavedHost.ID: Date] = [:]

    /// Knocking at its door could wake it again, so only the server is asked, which would hear from it first. The server
    /// needs a minute or so to notice that it is gone.
    private func rest(_ host: SavedHost) async {
        guard let at = restedAt[host.id], Date().timeIntervalSince(at) > 90 else { return }
        if await onRelay(host), !Task.isCancelled { stopResting(host) }
    }
    func stopResting(_ host: SavedHost) {
        restedAt[host.id] = nil
        change(host.id) { $0.resting = false }
    }

    // MARK: Asking

    private func probe(_ host: SavedHost) async -> (up: Bool, login: Bool) {
        if await HostProbe.isOnline(host) { return (true, false) }
        if await HostProbe.isOnline(host, port: host.port + 1) { return (false, true) }
        return (await onRelay(host), false)
    }

    private func onRelay(_ host: SavedHost) async -> Bool {
        if RelaySettings.enabled, let r = relay[host.id], Date().timeIntervalSince(r.at) < 30 { return r.online }
        let up = await HostProbe.isOnRelay(host)
        if !Task.isCancelled { relay[host.id] = (Date(), up) }
        return up
    }

    /// Macs that didn't answer the last time we looked, also when this screen has been away since.
    private static var asleep: Set<SavedHost.ID> = []
    func wasAsleep(_ host: SavedHost) -> Bool { Self.asleep.contains(host.id) }

    // MARK: Waking

    private var wakes: [SavedHost.ID: Task<Void, Never>] = [:]

    /// It is out of reach, and a wake-up call from here can get to it: that only goes round the Wi-Fi it is on.
    func canWake(_ host: SavedHost) -> Bool {
        let s = self[host]
        return s.online == false && !s.loginWindow && !s.waking && host.wake.map(WakeSender.isNear) == true
    }

    func cancelWake(_ host: SavedHost) {
        wakes.removeValue(forKey: host.id)?.cancel()
        change(host.id) { $0.waking = false }
    }

    /// Wake-on-LAN, then look for the Mac every couple of seconds for half a minute. `awake` runs once it can
    /// be connected to: not at its login window, and not when this was cancelled.
    func wake(_ host: SavedHost, awake: (() -> Void)? = nil) {
        guard let info = host.wake, !self[host].waking else { return }
        WakeSender.wake(info)
        stopResting(host)
        change(host.id) { $0.waking = true }
        relay[host.id] = nil
        wakes[host.id] = Task {
            for _ in 0..<15 {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                let seen = await probe(host)
                guard !Task.isCancelled else { return }
                if seen.up || seen.login {
                    Self.asleep.remove(host.id)
                    change(host.id) { $0.online = seen.up; $0.loginWindow = seen.login }
                    break
                }
                WakeSender.wake(info)
            }
            wakes[host.id] = nil
            change(host.id) { $0.waking = false }
            if self[host].online == true { awake?() }
        }
    }

    /// When each Mac last answered.
    enum Seen {
        private static let key = "macSeen.v1"
        static func note(_ id: SavedHost.ID) {
            var d = UserDefaults.standard.dictionary(forKey: key) ?? [:]
            d[id.uuidString] = Date().timeIntervalSince1970
            UserDefaults.standard.set(d, forKey: key)
        }
        /// Macs that have a Skyhand which can be looked after from the home screen.
        private static let linkedKey = "macLinked.v1"
        static func noteLinked(_ id: SavedHost.ID) {
            if !linked(id) { UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: linkedKey) ?? []) + [id.uuidString], forKey: linkedKey) }
        }
        static func linked(_ id: SavedHost.ID) -> Bool { UserDefaults.standard.stringArray(forKey: linkedKey)?.contains(id.uuidString) == true }
        static func at(_ id: SavedHost.ID) -> Date? {
            (UserDefaults.standard.dictionary(forKey: key)?[id.uuidString] as? Double).map { Date(timeIntervalSince1970: $0) }
        }
    }
}
