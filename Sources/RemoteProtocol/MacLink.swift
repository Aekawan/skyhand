import Foundation

// The home screen's quiet connection to a paired Mac (Transport.control): how the Mac is doing, and a few things to
// do with it, without its picture. It runs beside a screen session and never takes the place of one.

/// How the Mac is right now, as the Mac itself says it. What a version doesn't know is left out.
public struct MacNow: Codable, Sendable, Equatable {
    /// The lock screen is up, or another user's.
    public var locked: Bool
    /// Skyhand's black cover is over the Mac's screens.
    public var hidden: Bool
    /// Displays the cover would not stay on, so people at the Mac see them. nil: none, or an older Mac.
    public var uncovered: Int?
    /// The screen's light is off (the Mac works on, unlocked or not). nil: this Mac's light can't be turned off from here.
    public var lightOff: Bool?
    public var muted: Bool?
    /// 0…100; nil on Macs without a battery.
    public var battery: Int?
    public var charging: Bool?
    /// Another display is connected; turning off the light leaves that one on.
    public var otherScreens: Bool?
    /// Where it can be reached now, so the phone keeps finding it.
    public var addresses: [String]?
    /// The relay it uses: `RelayServer.text` of its own, "" for Skyhand's; nil from an older Mac.
    public var relay: String?
    /// Coding agents at work, and those that wait for an answer.
    public var agentsWorking: Int?
    public var agentsWaiting: Int?
    /// Which desktop picture it has (`MacPicture.id`); nil: it can't be read, or an older Mac.
    public var picture: String?
    /// Which Mac it is, and its colour; nil: an older Mac, which only says so on the screen's connection.
    public var model: MacModel?
    /// The `MacOrder.Action`s this Mac takes.
    public var can: [String]

    public init(locked: Bool, hidden: Bool, lightOff: Bool? = nil, muted: Bool? = nil, can: [MacOrder.Action]) {
        self.locked = locked; self.hidden = hidden; self.lightOff = lightOff; self.muted = muted
        self.can = can.map(\.rawValue)
    }
    public func takes(_ a: MacOrder.Action) -> Bool { can.contains(a.rawValue) }
}

/// Something to do, from the phone.
public struct MacOrder: Codable, Sendable, Equatable {
    public enum Action: String, Sendable, CaseIterable {
        case lock, sleep
        /// Turned on or off.
        case hideScreen, lightOff, mute
    }
    public var id: String
    /// Not an enum here: a Mac that doesn't know the word says so instead of dropping the message.
    public var action: String
    public var on: Bool
    public init(id: String = UUID().uuidString, _ action: Action, on: Bool = true) {
        self.id = id; self.action = action.rawValue; self.on = on
    }
}

public struct MacOrderDone: Codable, Sendable, Equatable {
    public enum Problem: String, Sendable {
        /// It was tried, and the Mac is as it was (most often: Skyhand has no Accessibility permission there).
        case noEffect
        case unknown
    }
    public var id: String
    public var problem: String?
    public init(id: String, problem: Problem? = nil) { self.id = id; self.problem = problem?.rawValue }
}

/// One message on the connection, either way: exactly one of these is set, and an older version passes over what it
/// doesn't know.
public struct MacLinkFrame: Codable, Sendable, Equatable {
    public var now: MacNow?
    public var order: MacOrder?
    public var done: MacOrderDone?
    /// From the phone: send me your desktop picture. Then from the Mac: here it is.
    public var wantsPicture: Bool?
    public var picture: MacPicture?
    public init(now: MacNow) { self.now = now }
    public init(order: MacOrder) { self.order = order }
    public init(done: MacOrderDone) { self.done = done }
    public init(picture: MacPicture) { self.picture = picture }
    public static let wantsPicture: MacLinkFrame = { var f = MacLinkFrame(); f.wantsPicture = true; return f }()
    private init() {}
    static let purpose = "skyhand maclink v1"
}

extension SessionKeys {
    public func seal(_ f: MacLinkFrame) throws -> Data { try seal(JSONEncoder().encode(f), purpose: MacLinkFrame.purpose) }
    public func openMacLink(_ d: Data) throws -> MacLinkFrame { try JSONDecoder().decode(MacLinkFrame.self, from: open(d, purpose: MacLinkFrame.purpose)) }
}

/// The phone's side. Open until `close()`, or until the Mac can't be heard any more.
public final class MacLinkClient: @unchecked Sendable {
    public enum Problem: Error, Sendable, Equatable { case unreachable, notPaired, macTooOld }
    public struct Relay: Sendable {
        public var server: RelayServer, pass: Data?
        public init(_ server: RelayServer, pass: Data?) { self.server = server; self.pass = pass }
    }

    /// The Mac's address that answered; nil: through the relay.
    public let address: String?
    /// The Mac's state, now and each time it changes. Ends when the connection does.
    public let news: AsyncStream<MacNow>

    private let say: AsyncStream<MacNow>.Continuation
    private let queue = DispatchQueue(label: "skyhand.maclink.client")
    private let connection: MessageConnection
    private var keys: SessionKeys?
    private var ready: CheckedContinuation<Void, Error>?
    private var waiting: [String: CheckedContinuation<MacOrderDone.Problem?, Error>] = [:]
    private var pictureWaiting: [UUID: CheckedContinuation<MacPicture?, Never>] = [:]
    private var opened = false, challenged = false, closed = false
    private var heard = DispatchTime.now()
    private var timer: DispatchSourceTimer?
    static let pingEvery = 5.0, silence = 12.0, busyTimeout = 8.0

    private init(address: String?, _ c: (DispatchQueue) -> MessageConnection) {
        self.address = address
        connection = c(queue)
        connection.onlyHandshakeBeforeKeys = true
        (news, say) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Every address of the Mac, a moment apart; after a second without an answer also the relay. The first that
    /// answers with the right key wins.
    public static func connect(identity: DeviceIdentity, name: String, hostKey: Data, addresses: [String], port: UInt16, relay: Relay?) async throws -> MacLinkClient {
        try await withThrowingTaskGroup(of: Result<MacLinkClient, Problem>.self) { group in
            func attempt(after ms: Int, timeout: TimeInterval, _ make: @escaping @Sendable () -> MacLinkClient) {
                group.addTask {
                    if ms > 0 { try? await Task.sleep(for: .milliseconds(ms)) }
                    guard !Task.isCancelled else { return .failure(.unreachable) }
                    let c = make()
                    do { try await c.start(identity, name, hostKey, timeout); return .success(c) }
                    catch { return .failure(error as? Problem ?? .unreachable) }
                }
            }
            let direct = Array(addresses.prefix(8))
            for (i, a) in direct.enumerated() {
                attempt(after: i * 150, timeout: 3) { MacLinkClient(address: a) { MessageConnection(host: a, port: port, queue: $0) } }
            }
            if let relay {
                attempt(after: direct.isEmpty ? 0 : 1000, timeout: 8) {
                    MacLinkClient(address: nil) {
                        let c = MessageConnection.relay(relay.server, queue: $0)
                        c.preamble = SkyhandRelay.dialPreamble(hostID: SkyhandRelay.hostID(publicKey: hostKey), pass: relay.pass)
                        return c
                    }
                }
            }
            var best: MacLinkClient?, worst = Problem.unreachable
            while let r = try await group.next() {
                switch r {
                case .success(let c):
                    if best == nil, !Task.isCancelled { best = c; group.cancelAll() } else { c.close() }
                case .failure(let p): if p != .unreachable, worst != .notPaired { worst = p }
                }
            }
            guard let best else { throw worst }
            return best
        }
    }

    private func start(_ identity: DeviceIdentity, _ name: String, _ hostKey: Data, _ timeout: TimeInterval) async throws {
        let hs = ClientHandshake(identity: identity, pinnedHostKey: hostKey, pairingCode: nil, expectedFingerprint: nil)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
                queue.async {
                    guard !self.closed else { k.resume(throwing: Problem.unreachable); return }
                    self.ready = k
                    self.connection.onReady = { [weak self] in
                        self?.opened = true
                        self?.connection.send(.hello(hs.makeHello(clientName: name, transport: .control)))
                    }
                    self.connection.onMessage = { [weak self] in self?.handle($0, hs) }
                    self.connection.onClose = { [weak self] _ in
                        guard let self else { return }
                        // A Skyhand from before this can't read the hello, and hangs up on it. (So does the relay,
                        // when the Mac isn't there.)
                        self.finish(self.opened && !self.challenged && self.address != nil ? .macTooOld : .unreachable)
                    }
                    self.connection.start()
                    // Something answers at this address: a busy Mac gets longer to say who it is and how it is doing.
                    let began = DispatchTime.now()
                    self.queue.asyncAfter(deadline: began + timeout) { [weak self] in
                        guard let self, self.ready != nil else { return }
                        guard self.opened, timeout < Self.busyTimeout else { self.finish(.unreachable); return }
                        self.queue.asyncAfter(deadline: began + Self.busyTimeout) { [weak self] in if self?.ready != nil { self?.finish(.unreachable) } }
                    }
                }
            }
        } onCancel: { queue.async { if self.ready != nil { self.finish(.unreachable) } else if self.keys == nil { self.closed = true } } }
    }

    private func finish(_ p: Problem) {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        ready?.resume(throwing: p); ready = nil
        waiting.values.forEach { $0.resume(throwing: p) }; waiting = [:]
        give(nil)
        connection.close()
        say.finish()
    }

    private func handle(_ m: Message, _ hs: ClientHandshake) {
        heard = .now()
        switch m {
        case .ping(let t): connection.send(.pong(t))
        case .challenge(let c):
            guard keys == nil else { return }
            challenged = true
            do {
                let (auth, r) = try hs.respond(to: c)
                connection.send(.auth(auth))
                let ck = r.keys.channel(isHost: false)
                connection.enableEncryption(send: ck.tcpSend, receive: ck.tcpReceive)
                keys = r.keys
            } catch { finish(.notPaired) }
        case .sealed(let d):
            guard let f = try? keys?.openMacLink(d) else { return }
            if let now = f.now {
                say.yield(now)
                if let k = ready { ready = nil; keepAlive(); k.resume() }
            }
            if let done = f.done {
                waiting.removeValue(forKey: done.id)?.resume(returning: done.problem.map { .init(rawValue: $0) ?? .unknown })
            }
            if let p = f.picture { give(p) }
        case .error: finish(challenged ? .notPaired : .unreachable)
        default: break
        }
    }

    /// The phone may have changed network, or the Mac gone to sleep, without the connection noticing.
    private func keepAlive() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + Self.pingEvery, repeating: Self.pingEvery)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if Double(DispatchTime.now().uptimeNanoseconds - self.heard.uptimeNanoseconds) / 1e9 > Self.silence { self.finish(.unreachable) }
            else { self.connection.send(.ping(0)) }
        }
        t.resume()
        timer = t
    }

    /// Does something on the Mac; nil once it has happened.
    public func order(_ action: MacOrder.Action, on: Bool = true) async throws -> MacOrderDone.Problem? {
        try await withCheckedThrowingContinuation { k in
            queue.async {
                let o = MacOrder(action, on: on)
                guard !self.closed, let d = try? self.keys?.seal(MacLinkFrame(order: o)) else { k.resume(throwing: Problem.unreachable); return }
                self.waiting[o.id] = k
                self.connection.send(.sealed(d))
                self.queue.asyncAfter(deadline: .now() + 8) { self.waiting.removeValue(forKey: o.id)?.resume(throwing: Problem.unreachable) }
            }
        }
    }

    /// Its desktop picture (`MacNow.picture` says which one it has); nil when it doesn't come.
    public func picture() async -> MacPicture? {
        await withCheckedContinuation { k in
            queue.async {
                guard !self.closed, let d = try? self.keys?.seal(.wantsPicture) else { k.resume(returning: nil); return }
                let id = UUID()
                self.pictureWaiting[id] = k
                self.connection.send(.sealed(d))
                self.queue.asyncAfter(deadline: .now() + 30) { self.pictureWaiting.removeValue(forKey: id)?.resume(returning: nil) }
            }
        }
    }
    private func give(_ p: MacPicture?) { pictureWaiting.values.forEach { $0.resume(returning: p) }; pictureWaiting = [:] }

    public func close() { queue.async { self.finish(.unreachable) } }
}
