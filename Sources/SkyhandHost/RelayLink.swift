import CryptoKit
import Foundation
import Network
import RemoteProtocol

/// Keeps this Mac reachable through the Skyhand relay when the phone can't reach it directly.
/// The relay only learns the Mac's public key and pipes bytes; everything after the handshake is
/// end-to-end encrypted, and the handshake is checked against the keys saved at pairing.
final class RelayLink: @unchecked Sendable {
    private let relay: RelayServer
    private var place: String { "\(relay.host):\(relay.port)" }
    private let identity: DeviceIdentity
    private let server: HostServer
    private let queue = DispatchQueue(label: "skyhand.relay")
    private var control: NWConnection?
    private var buffer = Data()
    private var lastHeard = Date()
    private var failures = 0
    private var stopped = false

    init(relay: RelayServer, identity: DeviceIdentity, server: HostServer) {
        self.relay = relay
        self.identity = identity
        self.server = server
    }

    func start() {
        queue.async { self.connect() }
        // The relay pings every 25 s; silence for 70 s means the link is dead (e.g. Wi-Fi changed).
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 30, repeating: 30)
        t.setEventHandler { [weak self] in
            guard let self, let c = self.control, Date().timeIntervalSince(self.lastHeard) > 70 else { return }
            remoteLog("relay", "no word from the relay for 70 s, reconnecting")
            c.cancel()
        }
        t.resume()
        timer = t
    }

    /// Sessions that already run through this relay have connections of their own and go on.
    func stop() {
        queue.async {
            self.stopped = true
            self.timer?.cancel()
            self.timer = nil
            self.control?.cancel()
        }
    }
    private var timer: DispatchSourceTimer?

    private func connect() {
        guard !stopped else { return }
        if RelayStatus.shared.snapshot?.address != place { RelayStatus.shared.set(online: false, address: place) }
        buffer.removeAll()
        lastHeard = Date()
        let c = relay.connection()
        control = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, c === self.control else { return }
            switch state {
            case .ready:
                let key = Base64URL.encode(self.identity.publicKey)
                self.send(c, "HOST \(key)")
                self.read(c)
            case .failed, .waiting:
                c.cancel()
            case .cancelled:
                self.retry()
            default: break
            }
        }
        c.start(queue: queue)
    }

    private func retry() {
        control = nil
        guard !stopped else { return }
        RelayStatus.shared.set(online: false, address: place)
        failures += 1
        let delay = min(60, pow(2, Double(min(failures, 6))))
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }

    private func send(_ c: NWConnection, _ line: String) {
        c.send(content: Data((line + "\n").utf8), completion: .contentProcessed { _ in })
    }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak c] data, _, done, error in
            guard let self, let c, c === self.control else { return }
            if let data { self.buffer.append(data) }
            if self.buffer.count > 4096 { c.cancel(); return }
            while let nl = self.buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: self.buffer[self.buffer.startIndex..<nl], as: UTF8.self)
                self.buffer.removeSubrange(self.buffer.startIndex...nl)
                self.handle(line, on: c)
            }
            if error != nil || done { c.cancel() } else { self.read(c) }
        }
    }

    private func handle(_ line: String, on c: NWConnection) {
        lastHeard = Date()
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first {
        case "CHALLENGE" where parts.count == 2:
            // Sign only what a relay challenge looks like (64 hex digits), never arbitrary relay-chosen text (L8).
            guard SkyhandRelay.isChallenge(parts[1]) else {
                remoteLog("relay", "refused a malformed challenge")
                c.cancel(); return
            }
            guard let sig = try? identity.privateKey.signature(for: Data("kite-relay:\(parts[1])".utf8)) else {
                c.cancel(); return
            }
            send(c, Base64URL.encode(sig))
        case "OK" where !stopped:
            failures = 0
            RelayStatus.shared.set(online: true, address: place,
                                   id: String(SkyhandRelay.hostID(publicKey: identity.publicKey).prefix(8)))
            remoteLog("relay", "reachable through \(place) as \(SkyhandRelay.hostID(publicKey: identity.publicKey).prefix(8))")
        case "CONNECT" where parts.count == 2:
            let sid = parts[1]
            guard sid.count == 32, sid.allSatisfy(\.isHexDigit) else { return }
            remoteLog("relay", "a device is connecting through the relay")
            server.acceptRelayed(relay.connection(), preamble: Data("ACCEPT \(sid)\n".utf8))
        case "PING":
            break
        default:
            remoteLog("relay", "relay said: \(line.prefix(80))")
        }
    }
}

private extension RelayServer {
    func connection() -> NWConnection {
        NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: RelayTLS.parameters(self))
    }
}

/// Which relay this Mac uses, and changing it while Skyhand runs.
final class RelayControl: @unchecked Sendable {
    static let shared = RelayControl()

    enum Choice: Equatable {
        /// The one this build comes with.
        case skyhand
        /// The owner's own, from the settings.
        case own(RelayServer)
        /// Given with --relay, or in the `relay` file somebody wrote by hand. nil: "off".
        case given(RelayServer?, option: Bool)

        var server: RelayServer? {
            switch self {
            case .skyhand: RelayServer(option: SkyhandRelay.defaultAddress)
            case .own(let s): s
            case .given(let s, _): s
            }
        }
        /// What goes into a pairing code.
        var own: RelayServer? { server.flatMap { $0.isOwn ? $0 : nil } }
        /// What the phones hear about it (`MacNow.relay`): nothing about an address that was typed in for a test or
        /// by hand, which they could not check the key of.
        var told: String? {
            switch self {
            case .skyhand: ""
            case .own(let s): s.text
            case .given: own?.text
            }
        }
    }

    private let lock = NSLock()
    private var _choice = Choice.skyhand
    private var link: RelayLink?
    private var mac: (directory: URL, identity: DeviceIdentity, server: HostServer)?
    var choice: Choice { lock.withLock { _choice } }

    /// --relay, else what the settings say (`own-relay`; empty: Skyhand's), else the `relay` file, else the default.
    static func choice(option: String?, stateDirectory: URL) -> Choice {
        func read(_ name: String) -> String? {
            (try? String(contentsOf: stateDirectory.appendingPathComponent(name), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func given(_ s: String, option: Bool) -> Choice { .given(s.lowercased() == "off" ? nil : RelayServer(option: s), option: option) }
        if let option { return given(option, option: true) }
        if let s = read("own-relay") {
            if s.isEmpty { return .skyhand }
            if let own = RelayServer(own: s) { return .own(own) }
            remoteLog("relay", "the own-relay file has no address in it that can be read: using the usual relay")
        }
        return read("relay").map { given($0, option: false) } ?? .skyhand
    }

    func start(option: String?, directory: URL, identity: DeviceIdentity, server: HostServer) {
        mac = (directory, identity, server)
        run(Self.choice(option: option, stateDirectory: directory))
    }

    /// The owner's own relay, or nil for Skyhand's. At once, and at every start from now on.
    func use(_ own: RelayServer?) throws {
        guard let mac else { return }
        try Data((own?.text ?? "").utf8).write(to: mac.directory.appendingPathComponent("own-relay"), options: .atomic)
        remoteLog("relay", "the relay was changed in the settings to \(own.map { "\($0.host):\($0.port)" } ?? "the usual one")")
        run(own.map { .own($0) } ?? .skyhand)
    }

    #if DEBUG
    /// For pictures of the settings: nothing connects.
    func pretend(_ choice: Choice) { lock.withLock { _choice = choice } }
    #endif

    private func run(_ choice: Choice) {
        guard let mac else { return }
        let relay = choice.server
        let new = relay.map { RelayLink(relay: $0, identity: mac.identity, server: mac.server) }
        let old = lock.withLock { let old = link; link = new; _choice = choice; return old }
        old?.stop()
        mac.server.serverQueue.async { mac.server.relayEndpoint = relay.map { ($0.host, $0.port) } }
        if new == nil { RelayStatus.shared.clear() }
        new?.start()
    }
}

/// Whether an address typed into the settings is a relay this Mac can use, before it leaves the one it has.
enum RelayCheck {
    enum Problem: Error, Equatable {
        case noAnswer
        /// It answered, and its key or certificate could not be checked, or isn't the one given.
        case notTrusted
        /// It answered in a secure connection, but not as a relay does.
        case notARelay
    }

    static func run(_ relay: RelayServer, identity: DeviceIdentity, timeout: TimeInterval = 10) async -> Problem? {
        let queue = DispatchQueue(label: "skyhand.relay-check")
        let c = relay.connection()
        return await withCheckedContinuation { done in
            // Everything below runs on `queue`, so `answered` is never raced.
            nonisolated(unsafe) var answered = false
            let finish: @Sendable (Problem?) -> Void = { p in
                guard !answered else { return }
                answered = true
                c.cancel()
                done.resume(returning: p)
            }
            c.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    // Only as far as its question: signed for real once the owner has changed over.
                    c.send(content: Data("HOST \(Base64URL.encode(identity.publicKey))\n".utf8), completion: .idempotent)
                    c.receive(minimumIncompleteLength: 10, maximumLength: 256) { data, _, _, _ in
                        let words = String(decoding: data ?? Data(), as: UTF8.self).split(whereSeparator: \.isWhitespace)
                        finish(words.count == 2 && words[0] == "CHALLENGE" && SkyhandRelay.isChallenge(String(words[1])) ? nil : .notARelay)
                    }
                case .waiting(let e), .failed(let e):
                    if case .tls = e { finish(.notTrusted) } else { finish(.noAnswer) }
                default: break
                }
            }
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(.noAnswer) }
        }
    }
}

/// What the menu shows about the relay. Written on the relay queue, read on the main thread.
final class RelayStatus: @unchecked Sendable {
    static let shared = RelayStatus()
    private let lock = NSLock()
    private var _online = false
    private var _address: String?
    private var _id: String?

    func set(online: Bool, address: String, id: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        _online = online
        _address = address
        if let id { _id = id }
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        _online = false; _address = nil
    }

    /// nil when the relay is turned off.
    var snapshot: (online: Bool, address: String, id: String?)? {
        lock.lock(); defer { lock.unlock() }
        return _address.map { (_online, $0, _id) }
    }
}
