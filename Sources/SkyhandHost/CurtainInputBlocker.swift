import AppKit
import ApplicationServices
import Foundation
import RemoteProtocol

/// Holds back the keyboard, mouse and trackpad attached to the Mac while the privacy curtain is down.
/// What gets through is decided by `CurtainInputRules`; this class feeds it events and keeps it safe:
///
/// - The event tap lives in this process. If the process dies for any reason, the tap is gone with it.
/// - The tap has its own thread, so a busy main thread doesn't slow the phone's input down.
/// - If the main thread hangs (the password card could then not appear), the Mac is locked with macOS's own
///   lock screen and nothing is held back any more: the owner gets in with the login password or Touch ID.
/// - Nothing is held back on the lock screen or while another user is at the Mac.
/// - If the Accessibility permission is taken away, the tap is removed at once.
final class CurtainInputBlocker: @unchecked Sendable {
    /// Called on the main thread: show the password card, or give it the keyboard again.
    var onPrompt: (() -> Void)?
    /// Called on the main thread, at most once a second: someone at the Mac pressed something that was held back.
    var onActivity: (() -> Void)?

    /// Tests only: events posted by this process count as the Mac's own hardware, and the real hardware is left alone.
    var testHardwarePID: pid_t?
    var isSessionLocked: () -> Bool = CurtainInputBlocker.sessionIsLocked
    var lockScreen: () -> Void = CurtainInputBlocker.pressLockScreen
    /// Half-second ticks without a sign of life from the main thread before the Mac is locked and let go.
    var hangTicks = 20

    private let lock = NSLock()
    private var rules = CurtainInputRules()
    private var hung = false
    private var sessionLocked = false
    private var lastPointing = 0.0
    private var lastActivity = 0.0
    private var unansweredTicks = 0

    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    var isRunning: Bool { lock.withLock { tap != nil } }

    // MARK: Start and stop (main thread)

    /// False when macOS gives no tap (Accessibility is missing): the curtain then only hides the picture.
    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        guard AXIsProcessTrusted(),
              let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: ~0, callback: curtainTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        lock.withLock {
            // What is held down right now was pressed before the curtain: its release must get through.
            var keys: Set<UInt16> = [], buttons: Set<Int64> = []
            if testHardwarePID == nil {
                for k in 0..<128 where CGEventSource.keyState(.hidSystemState, key: CGKeyCode(k)) { keys.insert(UInt16(k)) }
                for b in 0..<8 {
                    if let button = CGMouseButton(rawValue: UInt32(b)), CGEventSource.buttonState(.hidSystemState, button: button) { buttons.insert(Int64(b)) }
                }
            }
            rules = CurtainInputRules(heldKeys: keys, heldButtons: buttons,
                                      heldModifiers: testHardwarePID == nil ? CGEventSource.flagsState(.hidSystemState) : [])
            hung = false
            unansweredTicks = 0
            tap = port
        }
        // The thread keeps the blocker alive for as long as the tap can call back into it.
        let thread = Thread { self.run(port) }
        thread.name = "skyhand.curtain-input"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        let (port, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer { tap = nil; runLoop = nil }
            return (tap, runLoop)
        }
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let loop { CFRunLoopStop(loop) }
    }

    private func run(_ port: CFMachPort) {
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return stop() }
        let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, source, .commonModes)
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent(), 0.5, 0, 0) { _ in self.tick(port) }
        CFRunLoopAddTimer(loop, timer, .commonModes)
        lock.withLock { if tap === port { runLoop = loop } }
        while CFMachPortIsValid(port) { CFRunLoopRunInMode(.defaultMode, 5, false) }
        if let timer { CFRunLoopTimerInvalidate(timer) }
    }

    // MARK: What the curtain tells us (main thread). Rectangles: AppKit's global coordinates.

    func show(notice: NSRect?, card: NSRect?, cardHasKeyboard: Bool) {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        func flip(_ r: NSRect?) -> CGRect? { r.map { CGRect(x: $0.minX, y: top - $0.maxY, width: $0.width, height: $0.height) } }
        let (n, c) = (flip(notice), flip(card))
        lock.withLock {
            rules.notice = n
            rules.card = c
            rules.cardHasKeyboard = c != nil && cardHasKeyboard
        }
    }

    // MARK: Safety

    private func tick(_ port: CFMachPort) {
        guard AXIsProcessTrusted() else {
            // An active tap of a process that lost the permission can stop all input on the Mac.
            remoteLog("curtain", "Accessibility was turned off: the Mac's keyboard and mouse are no longer held back")
            return stop()
        }
        if !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
        let locked = isSessionLocked()
        // Ticks are counted, not seconds: while the Mac sleeps neither thread runs, and that is no hang.
        let justHung = lock.withLock { () -> Bool in
            sessionLocked = locked
            unansweredTicks += 1
            let now = unansweredTicks > hangTicks
            defer { hung = now; rules.paused = now || locked }
            return now && !hung
        }
        if justHung {
            remoteLog("curtain", "the app is not answering: locking the Mac and letting its keyboard and mouse through")
            if !locked { lockScreen() }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.unansweredTicks = 0 }
        }
    }

    static func sessionIsLocked() -> Bool {
        guard let s = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return (s["CGSSessionScreenIsLocked"] as? Bool) ?? false || !((s[kCGSessionOnConsoleKey as String] as? Bool) ?? true)
    }

    /// ⌃⌘Q, posted without the main thread.
    static func pressLockScreen() {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 12, keyDown: down)
            e?.flags = [.maskControl, .maskCommand]
            e?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Events (tap thread)

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = lock.withLock({ tap }) { CGEvent.tapEnable(tap: port, enable: true) }
            return pass
        }
        var pid = event.getIntegerValueField(.eventSourceUnixProcessID)
        if let test = testHardwarePID { pid = pid == Int64(test) ? 0 : (pid == 0 ? -1 : pid) }
        let now = ProcessInfo.processInfo.systemUptime
        let isKey = type == .keyDown || type == .keyUp
        let isMouse = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
                       .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains(type)
        let e = CurtainInputRules.Event(type: type.rawValue, sourcePID: pid,
                                        keyCode: isKey ? UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)) : 0,
                                        flags: event.flags,
                                        button: isMouse ? event.getIntegerValueField(.mouseEventButtonNumber) : 0,
                                        isRepeat: isKey && event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                                        location: event.location)
        var active = false
        let (verdict, modifiers) = lock.withLock { () -> (CurtainInputRules.Verdict, CGEventFlags) in
            if isMouse, pid == Int64(getpid()) { lastPointing = now }
            rules.phoneIsPointing = now - lastPointing < 1.5
            let v = rules.decide(e)
            if v == .swallow, type != .mouseMoved, now - lastActivity > 1 { lastActivity = now; active = true }
            return (v, rules.heldModifiers)
        }
        if active { DispatchQueue.main.async { [weak self] in self?.onActivity?() } }
        switch verdict {
        case .pass:
            // ⌃⌘Q must work although the presses of ⌃ and ⌘ were held back.
            if pid == 0, isKey { event.flags.formUnion(modifiers) }
            return pass
        case .swallow:
            return nil
        case .prompt:
            DispatchQueue.main.async { [weak self] in self?.onPrompt?() }
            return nil
        }
    }
}

private func curtainTapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                                _ info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    return Unmanaged<CurtainInputBlocker>.fromOpaque(info).takeUnretainedValue().handle(type, event)
}

/// Where the phone's key presses go. Normally into the system, like a keyboard. While the curtain's password
/// card has the keyboard they go straight to the app that was in front, so that they don't end up in the
/// password field and someone at the Mac can't stop the phone's typing by opening the card.
enum PhoneKeys {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var target: pid_t?

    static func send(to pid: pid_t?) { lock.withLock { target = pid } }

    static func post(_ event: CGEvent?) {
        guard let event else { return }
        if let pid = lock.withLock({ target }) { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
    }
}
