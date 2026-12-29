import AppKit
import Foundation
import RemoteProtocol

/// The iPhone's home screen, Mac side: tells paired phones how this Mac is doing and takes a few orders from them,
/// without the screen. Connections come from HostServer (Transport.control) and need the same pairing as a screen
/// session. They stand beside one: they don't end it, don't wake or hold the display, and don't lock the Mac when they
/// go. While one is open its phone hears of every change within a few seconds.
final class MacLinkServer: @unchecked Sendable {
    private let state: HostState
    /// The host server's queue: everything here changes only there.
    private let queue: DispatchQueue
    private let hands: MacHands
    /// The cover went up or down by an order from here (on the main thread).
    var coverChanged: (@MainActor () -> Void)?
    /// Coding agents at work and waiting for an answer; nil in a build without them.
    var agents: ((_ done: @escaping @Sendable (_ working: Int, _ waiting: Int) -> Void) -> Void)?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var last: MacNow?
    /// The desktop picture as last read, when that was, and what was chosen then.
    private var picture: MacPicture?, pictureAt = Date.distantPast, pictureOf: Date?, pictureMissed = true, readingPicture = false
    private var ticks = 0
    static let maxPeers = 8

    private final class Peer {
        let c: MessageConnection, hs: HostHandshake
        var keys: SessionKeys?, device = Data(), name = "", heard = Date()
        init(_ c: MessageConnection, _ hs: HostHandshake) { self.c = c; self.hs = hs }
    }

    init(state: HostState, queue: DispatchQueue, hands: MacHands) { self.state = state; self.queue = queue; self.hands = hands }

    // MARK: Connections (on the server's queue)

    func adopt(_ c: MessageConnection, hello: Hello) {
        guard hello.version == RemoteProtocolConstants.version, !hello.pairing, peers.count < Self.maxPeers else { refuse(c, "not available"); return }
        let peer = Peer(c, HostHandshake(identity: state.identity, hostName: HostIdentity.name)), id = ObjectIdentifier(peer)
        guard let challenge = try? peer.hs.challenge(for: hello, activeCodes: []) else { c.close(); return }
        peers[id] = peer
        c.onMessage = { [weak self, weak peer] m in if let self, let peer { self.handle(m, peer) } }
        c.onClose = { [weak self] _ in
            guard let self, let p = self.peers.removeValue(forKey: id), p.keys != nil else { return }
            remoteLog("link", "\"\(p.name)\" left the home screen")
        }
        c.send(.challenge(challenge))
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak peer] in
            guard let self, let peer, peer.keys == nil else { return }
            self.drop(peer)
        }
    }

    private func refuse(_ c: MessageConnection, _ why: String) {
        c.send(.error(why))
        queue.asyncAfter(deadline: .now() + 0.2) { c.close() }
    }
    private func drop(_ p: Peer) { p.c.close(); peers[ObjectIdentifier(p)] = nil }

    private func handle(_ m: Message, _ peer: Peer) {
        peer.heard = Date()
        switch m {
        case .auth(let a) where peer.keys == nil:
            guard let r = try? peer.hs.verify(a, isPaired: state.isPaired) else {
                remoteLog("link", "refused a device that is not paired")
                peers[ObjectIdentifier(peer)] = nil
                refuse(peer.c, "not paired")
                return
            }
            let ck = r.keys.channel(isHost: true)
            peer.c.enableEncryption(send: ck.tcpSend, receive: ck.tcpReceive)
            peer.keys = r.keys; peer.device = r.deviceKey
            peer.name = state.name(of: r.deviceKey) ?? r.deviceName
            state.touch(r.deviceKey)
            remoteLog("link", "\"\(peer.name)\" connected without the screen")
            look(tell: peer)
            lookAtPicture()
        case .sealed(let d):
            // Not before this device is known to be paired: until then there are no keys to open it with.
            guard let keys = peer.keys, let f = try? keys.openMacLink(d) else { return }
            if let order = f.order { carryOut(order, peer) }
            if f.wantsPicture == true, let picture, state.isPaired(peer.device) { send(.init(picture: picture), peer) }
        case .ping(let t): peer.c.send(.pong(t))
        default: break
        }
    }

    private func send(_ f: MacLinkFrame, _ peer: Peer) {
        guard let d = try? peer.keys?.seal(f) else { return }
        peer.c.send(.sealed(d))
    }

    private func carryOut(_ order: MacOrder, _ peer: Peer) {
        guard state.isPaired(peer.device) else { drop(peer); return }
        guard let action = MacOrder.Action(rawValue: order.action) else { send(.init(done: .init(id: order.id, problem: .unknown)), peer); return }
        remoteLog("link", "\(order.action)\(order.on ? "" : " off") requested by \"\(peer.name)\"")
        let hands = self.hands, changed = coverChanged
        DispatchQueue.main.async { [weak self, weak peer] in
            MainActor.assumeIsolated {
                let covered = hands.now().hidden
                hands.carryOut(action, on: order.on) { problem in
                    if hands.now().hidden != covered { changed?() }
                    self?.queue.async {
                        guard let self, let peer else { return }
                        // The new state first: when the phone hears "done", what it shows is already right.
                        self.look(tell: nil) { self.send(.init(done: .init(id: order.id, problem: problem)), peer) }
                    }
                }
            }
        }
    }

    /// Reads the state and tells every phone if it changed; `tell` hears it in any case.
    private func look(tell new: Peer?, then: (() -> Void)? = nil) {
        let hands = self.hands
        DispatchQueue.main.async { [weak self, weak new] in
            let now = MainActor.assumeIsolated { hands.now() }
            self?.queue.async {
                guard let self else { return }
                let finish = { [weak self, weak new] (now: MacNow) in
                    guard let self else { return }
                    var now = now
                    now.picture = self.picture?.id
                    let changed = now != self.last
                    self.last = now
                    for p in self.peers.values where p.keys != nil && (changed || p === new) { self.send(.init(now: now), p) }
                    then?()
                }
                guard let agents = self.agents, now.agentsWorking == nil else { finish(now); return }
                agents { working, waiting in
                    self.queue.async {
                        var n = now
                        n.agentsWorking = working; n.agentsWaiting = waiting
                        finish(n)
                    }
                }
            }
        }
    }

    /// Reads the desktop picture when another one was chosen, when it couldn't be read before, and once an hour (some
    /// change with the time of day). Only while a phone is here.
    private func lookAtPicture() {
        let age = Date().timeIntervalSince(pictureAt), chosen = hands.pictureChosen()
        guard !readingPicture, pictureMissed ? age > 30 : chosen != pictureOf || age > 3600 else { return }
        // Just changed: macOS fades from one to the other.
        let fading = picture != nil && chosen != pictureOf, hands = self.hands
        readingPicture = true
        Task.detached(priority: .utility) { [weak self] in
            if fading { try? await Task.sleep(for: .seconds(2)) }
            let p = await hands.picture()
            self?.queue.async {
                guard let self else { return }
                self.readingPicture = false; self.pictureAt = Date(); self.pictureMissed = p == nil
                guard let p else { return }   // locked, or not allowed: the one from before stays
                self.pictureOf = chosen
                guard p != self.picture else { return }
                self.picture = p
                remoteLog("link", "desktop picture read (\(p.jpeg.count / 1000) KB)")
                self.refresh()
            }
        }
    }

    /// Tests: read it again at the next look.
    func forgetPicture() { queue.async { self.pictureAt = .distantPast } }

    /// Something is known to have changed (any thread).
    func refresh() { queue.async { if self.peers.values.contains(where: { $0.keys != nil }) { self.look(tell: nil) } } }

    /// Every second: an unpaired device is cut off at once, and so is one that went silent (it says something every 5 s).
    func tick() {
        for p in peers.values where p.keys != nil {
            if !state.isPaired(p.device) {
                remoteLog("link", "device was unpaired: closing its connection")
                drop(p)
            } else if Date().timeIntervalSince(p.heard) > 20 { drop(p) }
        }
        ticks += 1
        if ticks % 3 == 0 {
            refresh()
            if peers.values.contains(where: { $0.keys != nil }) { lookAtPicture() }
        }
    }

    /// On the server's queue.
    func closeAll() { peers.values.forEach { drop($0) } }
}

// MARK: - What the orders do

/// This Mac as far as the home screen is concerned.
@MainActor protocol MacHands: AnyObject, Sendable {
    func now() -> MacNow
    /// The desktop picture; nil when it can't be read. `pictureChosen` changes when another one is chosen.
    nonisolated func picture() async -> MacPicture?
    nonisolated func pictureChosen() -> Date?
    /// `done`: once it has happened, or with why not.
    func carryOut(_ action: MacOrder.Action, on: Bool, done: @escaping @MainActor (MacOrderDone.Problem?) -> Void)
}

@MainActor final class ThisMacsHands: MacHands {
    nonisolated init() {}
    nonisolated func picture() async -> MacPicture? { await DesktopLight.picture() }
    nonisolated func pictureChosen() -> Date? { DesktopLight.chosen() }

    func now() -> MacNow {
        let c = MacControls.state(), s = HostStatusReader.power(), hidden = c.curtain == true
        var can: [MacOrder.Action] = [.lock, .sleep, .hideScreen]
        if c.brightness != nil { can.append(.lightOff) }
        if c.muted != nil { can.append(.mute) }
        var n = MacNow(locked: HostStatusReader.screenLocked, hidden: hidden, lightOff: c.brightness.map { $0 < 0.01 }, muted: c.muted, can: can)
        n.uncovered = c.uncovered
        n.battery = s.percent; n.charging = s.charging
        n.otherScreens = MacControls.screens > 1
        n.addresses = HostIdentity.addresses().map(\.ip)
        n.relay = RelayControl.shared.choice.told
        n.model = ThisMac.model
        return n
    }

    func carryOut(_ action: MacOrder.Action, on: Bool, done: @escaping @MainActor (MacOrderDone.Problem?) -> Void) {
        switch action {
        case .lock:
            guard !HostStatusReader.screenLocked else { done(nil); return }
            PowerControl.perform(.lockScreen)
            check(HostStatusReader.screenLocked, tries: 12, done)
        case .sleep:
            done(nil)   // first the answer, then the end of the connection
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { PowerControl.perform(.sleep) }
        case .hideScreen:
            PrivacyCurtain.shared.set(on)
            if on { ScreenLight.off() } else { ScreenLight.on() }
            check(PrivacyCurtain.shared.isOn == on, tries: 1, done)
        case .lightOff:
            if on { ScreenLight.off() } else { ScreenLight.on() }
            check(((MacControls.brightness() ?? 1) < 0.01) == on, tries: 4, done)
        case .mute:
            MacControls.set(.muted, on ? 1 : 0)
            check(MacControls.state().muted == on, tries: 3, done)
        }
    }

    private func check(_ happened: @autoclosure @escaping @MainActor () -> Bool, tries: Int, _ done: @escaping @MainActor (MacOrderDone.Problem?) -> Void) {
        if happened() { done(nil); return }
        guard tries > 0 else { done(.noEffect); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { self.check(happened(), tries: tries - 1, done) } }
    }
}

/// The light of the Mac's own screen and keyboard, off and back to what it was. The display stays awake: letting it
/// sleep could lock the Mac.
@MainActor enum ScreenLight {
    private static var before: (screen: Double, keyboard: Double?)?

    static func off() {
        if let b = MacControls.brightness(), b > 0.02 { before = (b, MacControls.keyboardBrightness()) }
        MacControls.set(.keyboard, 0)
        MacControls.set(.brightness, 0)
    }
    static func on() {
        let c = PrivacyCurtain.shared.lightBefore
        MacControls.set(.brightness, max(before?.screen ?? c.brightness ?? 0.5, 0.1))
        if let k = before?.keyboard ?? c.keyboard, k > 0.01 { MacControls.set(.keyboard, k) }
        before = nil
    }
}

/// Scripted runs (--test-pattern): the orders change a file in the state folder and nothing on the Mac they run on. The
/// file can be changed by hand too, to see what the phone makes of it.
@MainActor final class PretendHands: MacHands {
    private let file: URL
    /// Any picture put there is the desktop picture.
    private let desktop: URL
    nonisolated init(folder: URL) {
        file = folder.appendingPathComponent("pretend-mac.json"); desktop = folder.appendingPathComponent("pretend-desktop")
    }
    nonisolated func picture() async -> MacPicture? {
        guard let s = CGImageSourceCreateWithURL(desktop as CFURL, nil) else { return nil }
        let small = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: MacPicture.width] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(s, 0, small).flatMap(MacPicture.init)
    }
    nonisolated func pictureChosen() -> Date? { (try? FileManager.default.attributesOfItem(atPath: desktop.path))?[.modificationDate] as? Date }

    func now() -> MacNow {
        var n = kept()
        n.relay = RelayControl.shared.choice.told
        return n
    }

    private func kept() -> MacNow {
        if let d = try? Data(contentsOf: file), let n = try? JSONDecoder().decode(MacNow.self, from: d) { return n }
        var n = MacNow(locked: false, hidden: false, lightOff: false, muted: false, can: MacOrder.Action.allCases)
        n.battery = 82; n.charging = false
        n.model = ThisMac.model
        return n
    }

    func carryOut(_ action: MacOrder.Action, on: Bool, done: @escaping @MainActor (MacOrderDone.Problem?) -> Void) {
        remoteLog("link", "pretending: \(action.rawValue) \(on ? "on" : "off")")
        var n = now()
        switch action {
        case .lock: n.locked = true
        case .sleep: break
        case .hideScreen: n.hidden = on; n.lightOff = n.lightOff.map { _ in on }
        case .lightOff: n.lightOff = on
        case .mute: n.muted = on
        }
        do { try JSONEncoder().encode(n).write(to: file, options: .atomic); done(nil) } catch { done(.noEffect) }
    }
}
