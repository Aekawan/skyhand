import AppKit
import Carbon.HIToolbox
import Foundation
import OpenDirectory
import RemoteProtocol

/// A black window over every screen, so people at the Mac see nothing while the phone works (CurtainCovers).
/// It stays on when the phone disconnects. It goes away when turned off from the phone, when the host
/// restarts, or from the Mac itself: press ⌃⌥⌘O or click the small pill on the curtain, then type the
/// Mac's login password. Unlocking the lock screen at the Mac (⌃⌘Q, then password / Touch ID) also lifts it;
/// an unlock typed from the phone does not. Lifting it at the Mac restores the brightness and keyboard light.
/// While it is on, the keyboard, mouse and trackpad at the Mac do nothing but open it (CurtainInputBlocker);
/// what comes from the phone goes on as usual.
/// The capture leaves this app's windows out (see ScreenCaptureSource.filter), so the phone still sees
/// the real screen; the black windows ignore the mouse, so clicks from the phone reach the apps underneath.
@MainActor
final class PrivacyCurtain {
    static let shared = PrivacyCurtain()
    private let covers = CurtainCovers(glass: BlackWindows())
    private var panel: CurtainPanel?
    private var observer: NSObjectProtocol?
    private var lookAgain: Timer?
    private var hearsDisplays = false
    /// Displays the Mac was locked for, because no cover would stay on them.
    private var lockedFor: Set<CGDirectDisplayID> = []
    private let unlockWatcher = UnlockWatcher()
    private var hotKey: EventHotKeyRef?
    private var activityMonitor: Any?
    private var dimWork: DispatchWorkItem?
    private var raisedForPrompt = false
    private let blocker = CurtainInputBlocker()
    private var idleWork: DispatchWorkItem?
    /// Brightness / keyboard light when the curtain went up (the phone dims them right after).
    private var saved: (brightness: Double?, keyboard: Double?) = (nil, nil)
    var lightBefore: (brightness: Double?, keyboard: Double?) { (saved.brightness.flatMap { $0 > 0.02 ? $0 : nil }, saved.keyboard) }
    /// When the phone last had the host type the password (that unlock should keep the curtain).
    var remoteUnlockAt: Date?
    /// Called on the main thread whenever the curtain goes up or down (so the phone can be told).
    var onChange: (() -> Void)?
    /// Until it is turned off, whatever happens to the displays in between.
    private(set) var isOn = false
    /// Displays that show the Mac's picture although the curtain is on. The phone says so.
    var uncovered: Int { covers.bare.count }

    func set(_ on: Bool) {
        if on == isOn { return }
        isOn = on
        if on {
            saved = (MacControls.brightness(), MacControls.keyboardBrightness())
            unlockWatcher.start()
            registerHotKey()
            remoteLog("curtain", "on")
            look()
            hearOfDisplays()
            observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                              object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PrivacyCurtain.shared.look() }
            }
            let t = Timer(timeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { PrivacyCurtain.shared.look() } }
            RunLoop.main.add(t, forMode: .common)
            lookAgain = t
            startActivityMonitor()
            startBlocker()
        } else {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            lookAgain?.invalidate()
            lookAgain = nil
            lockedFor = []
            if let activityMonitor { NSEvent.removeMonitor(activityMonitor) }
            activityMonitor = nil
            dimWork?.cancel()
            idleWork?.cancel()
            raisedForPrompt = false
            blocker.stop()
            tearDown()
            PhoneKeys.send(to: nil)
            remoteLog("curtain", "off")
        }
        onChange?()
    }

    /// Lifted by the person at the Mac: take the curtain down and bring the screen back.
    func liftAtMac(_ why: String) {
        guard isOn else { return }
        remoteLog("curtain", "lifted at the Mac (\(why))")
        let s = saved
        set(false)
        let b = max(s.brightness ?? 0.6, 0.35)
        MacControls.set(.brightness, b)
        if let k = s.keyboard, k > 0.01 { MacControls.set(.keyboard, k) }
        onChange?()
    }

    func screenUnlockedAtMac() {
        guard isOn else { return }
        if let t = remoteUnlockAt, Date().timeIntervalSince(t) < 25 { return }
        liftAtMac("screen unlocked")
    }

    // MARK: Prompt

    /// Show the password card (from the hotkey or a click on the pill).
    func showPrompt() {
        guard isOn, let panel else { return }
        raiseBrightnessForPrompt(hold: true)
        // The card takes the keyboard without making Skyhand the front app, so the phone's app stays in front.
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let front, front != getpid() { frontApp = front }
        if panel.formShown { panel.takeKeyboard() } else { panel.showForm() }
        promptUsed()
        if !panel.isKeyWindow {
            NSApp.activate(ignoringOtherApps: true)
            panel.takeKeyboard()
        }
        panelChanged()
    }

    func promptCancelled() {
        idleWork?.cancel()
        panel?.orderOut(nil)   // gives the keyboard back
        panel?.showPill()
        if NSApp.isActive, let frontApp { NSRunningApplication(processIdentifier: frontApp)?.activate() }
        panelChanged()
        scheduleDim(after: 8)
    }

    /// A card nobody types into goes away by itself, and the keyboard goes back to the app in front.
    func promptUsed() {
        idleWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                let c = PrivacyCurtain.shared
                if c.isOn, c.panel?.formShown == true { c.panel?.cancel() }
            }
        }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: work)
    }

    // MARK: The Mac's own keyboard and mouse

    /// The app that was in front when the card opened.
    private var frontApp: pid_t?

    private func startBlocker() {
        blocker.onPrompt = { MainActor.assumeIsolated { PrivacyCurtain.shared.showPrompt() } }
        blocker.onActivity = {
            MainActor.assumeIsolated {
                let c = PrivacyCurtain.shared
                guard c.isOn, !(c.panel?.formShown ?? false) else { return }
                c.raiseBrightnessForPrompt(hold: false)
            }
        }
        if !blocker.start() { remoteLog("curtain", "the Mac's keyboard and mouse are not held back (no Accessibility permission)") }
        panelChanged()
    }

    /// The notice or the card moved, or the card got or lost the keyboard.
    func panelChanged() {
        guard isOn, let panel else { return }
        let form = panel.formShown
        let typing = form && panel.isKeyWindow
        blocker.show(notice: form ? nil : panel.frame, card: form ? panel.frame : nil, cardHasKeyboard: typing)
        // With the blocker, a click on the notice is recognised before it gets here, and the phone's clicks
        // go through the notice to the app underneath.
        panel.ignoresMouseEvents = !form && blocker.isRunning
        PhoneKeys.send(to: typing ? frontApp : nil)
    }

    private var failures = 0
    private var lockedUntil = Date.distantPast

    /// Checks the Mac login password. After 3 wrong tries it waits 30 s before checking again.
    func verify(_ password: String, done: @escaping (Bool) -> Void) {
        if Date() < lockedUntil { done(false); return }
        let user = NSUserName()
        let finish = done
        let done: (Bool) -> Void = { ok in
            MainActor.assumeIsolated {
                let c = PrivacyCurtain.shared
                if ok { c.failures = 0 } else {
                    c.failures += 1
                    if c.failures >= 3 { c.failures = 0; c.lockedUntil = Date().addingTimeInterval(30) }
                }
            }
            finish(ok)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var ok = false
            if let node = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication)),
               let rec = try? node.record(withRecordType: kODRecordTypeUsers, name: user, attributes: nil) {
                ok = (try? rec.verifyPassword(password)) != nil
            }
            DispatchQueue.main.async { done(ok) }
        }
    }

    /// The screen may be at 0 brightness: bring it up so the pill / card can be seen. Only black shows.
    private func raiseBrightnessForPrompt(hold: Bool) {
        dimWork?.cancel()
        if (MacControls.brightness() ?? 1) < 0.3 {
            MacControls.set(.brightness, 0.45)
            raisedForPrompt = true
        }
        if !hold { scheduleDim(after: 12) }
    }

    private func scheduleDim(after seconds: Double) {
        dimWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                let c = PrivacyCurtain.shared
                guard c.isOn, c.raisedForPrompt, !(c.panel?.formShown ?? false) else { return }
                MacControls.set(.brightness, 0)
                c.raisedForPrompt = false
            }
        }
        dimWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Someone moving the real mouse or pressing a key at the Mac: light the screen up a little so the
    /// pill shows. Events the host injects for the phone carry this process's pid and are ignored.
    private func startActivityMonitor() {
        guard activityMonitor == nil else { return }
        let me = Int64(getpid())
        activityMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .keyDown]) { e in
            if let cg = e.cgEvent, cg.getIntegerValueField(.eventSourceUnixProcessID) == me { return }
            MainActor.assumeIsolated {
                let c = PrivacyCurtain.shared
                guard c.isOn, !(c.panel?.formShown ?? false) else { return }
                c.raiseBrightnessForPrompt(hold: false)
            }
        }
    }

    // MARK: Hotkey ⌃⌥⌘O

    private func registerHotKey() {
        guard hotKey == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { PrivacyCurtain.shared.showPrompt() } }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x534B_524D), id: 1)  // 'SKRM'
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_O), UInt32(controlKey | optionKey | cmdKey), id,
                                         GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr { remoteLog("curtain", "hotkey ⌃⌥⌘O not registered (\(status))") }
    }

    // MARK: Windows

    /// Covers every display that has no cover, and puts the notice on the main one. At every change, and twice a second.
    private func look() {
        guard isOn else { return }
        let before = covers.bare, locked = HostStatusReader.screenLocked
        for line in covers.look(locked: locked) { remoteLog("curtain", line) }
        placePanel()
        // No cover stays on a display, and people there can read along: the lock screen covers it. Once for each time it
        // happens, so the phone can still be used after unlocking.
        let new = covers.bare.subtracting(lockedFor)
        lockedFor = covers.bare
        if !new.isEmpty, !locked {
            remoteLog("curtain", "locking the Mac: \(new.count) display(s) can't be covered")
            PowerControl.perform(.lockScreen)
        }
        if covers.bare != before { onChange?() }
    }

    /// The window server tells of a display before AppKit does.
    private func hearOfDisplays() {
        guard !hearsDisplays else { return }
        hearsDisplays = true
        CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            guard !flags.contains(.beginConfigurationFlag) else { return }
            if Thread.isMainThread { MainActor.assumeIsolated { PrivacyCurtain.shared.look() } } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { PrivacyCurtain.shared.look() } }
            }
        }, nil)
    }

    private func placePanel() {
        // The first one is the main display. None while the displays change: at the next look.
        guard let main = NSScreen.screens.first, panel?.screenFrame != main.frame else { return }
        panel?.orderOut(nil)
        let p = CurtainPanel(screen: main, level: BlackWindows.level + 1)
        p.showPill()
        panel = p
        idleWork?.cancel()
        panelChanged()
    }

    private func tearDown() {
        covers.takeAway()
        panel?.orderOut(nil)
        panel = nil
    }
}

/// Gets the lock screen's "unlocked" notice even while the app is in the background
/// (the block-based API holds distributed notifications for inactive apps until they activate).
private final class UnlockWatcher: NSObject {
    private var started = false
    func start() {
        guard !started else { return }
        started = true
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(unlocked),
                                                            name: NSNotification.Name("com.apple.screenIsUnlocked"),
                                                            object: nil, suspensionBehavior: .deliverImmediately)
    }
    @objc private func unlocked(_ n: Notification) {
        DispatchQueue.main.async { MainActor.assumeIsolated { PrivacyCurtain.shared.screenUnlockedAtMac() } }
    }
}

/// The pill at the bottom of the curtain, which turns into a password card.
@MainActor
private final class CurtainPanel: NSPanel, NSTextFieldDelegate {
    let screenFrame: NSRect
    private(set) var formShown = false
    private let field = NSSecureTextField()
    private let message = NSTextField(labelWithString: "")

    init(screen: NSScreen, level: Int) {
        screenFrame = screen.frame
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = NSWindow.Level(rawValue: level)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { formShown }
    override func becomeKey() { super.becomeKey(); PrivacyCurtain.shared.panelChanged() }
    override func resignKey() { super.resignKey(); PrivacyCurtain.shared.panelChanged() }
    func controlTextDidChange(_ n: Notification) { PrivacyCurtain.shared.promptUsed() }

    func takeKeyboard() {
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
    }

    func showPill() {
        formShown = false
        let size = NSSize(width: 360, height: 40)
        let b = NSButton(title: String(localized: "Screen hidden  ·  Click or press ⌃⌥⌘O to show it"), target: self, action: #selector(pillClicked))
        b.isBordered = false
        b.font = .systemFont(ofSize: 13, weight: .medium)
        b.contentTintColor = NSColor(white: 0.75, alpha: 1)
        b.frame = NSRect(origin: .zero, size: size)
        let bg = roundedBox(size: size, radius: 20, alpha: 0.10)
        bg.addSubview(b)
        contentView = bg
        setFrame(NSRect(x: screenFrame.midX - size.width / 2, y: screenFrame.minY + 60, width: size.width, height: size.height),
                 display: true)
        orderFrontRegardless()
    }

    func showForm() {
        formShown = true
        let size = NSSize(width: 380, height: 190)
        let box = roundedBox(size: size, radius: 18, alpha: 0.14)
        let title = NSTextField(labelWithString: String(localized: "Show Mac screen"))
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.textColor = .white
        title.frame = NSRect(x: 24, y: 140, width: 332, height: 28)
        let hint = NSTextField(labelWithString: String(localized: "Enter the login password for \(NSUserName())"))
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = NSColor(white: 0.7, alpha: 1)
        hint.frame = NSRect(x: 24, y: 116, width: 332, height: 20)
        field.stringValue = ""
        field.placeholderString = String(localized: "Mac password")
        field.font = .systemFont(ofSize: 15)
        field.frame = NSRect(x: 24, y: 76, width: 332, height: 28)
        field.target = self
        field.delegate = self
        field.action = #selector(submit)
        message.stringValue = ""
        message.font = .systemFont(ofSize: 12)
        message.textColor = .systemRed
        message.frame = NSRect(x: 24, y: 52, width: 332, height: 18)
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: 176, y: 14, width: 86, height: 32)
        let ok = NSButton(title: String(localized: "Show screen"), target: self, action: #selector(submit))
        ok.bezelStyle = .rounded
        ok.keyEquivalent = "\r"
        ok.frame = NSRect(x: 270, y: 14, width: 86, height: 32)
        [title, hint, field, message, cancel, ok].forEach(box.addSubview)
        contentView = box
        setFrame(NSRect(x: screenFrame.midX - size.width / 2, y: screenFrame.midY - size.height / 2,
                        width: size.width, height: size.height), display: true)
        orderFrontRegardless()
        takeKeyboard()
    }

    @objc private func pillClicked() {
        // Clicks the host injects for the phone land here too: only a real click opens the card.
        if let cg = NSApp.currentEvent?.cgEvent, cg.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) { return }
        PrivacyCurtain.shared.showPrompt()
    }

    @objc func cancel() {
        field.stringValue = ""
        PrivacyCurtain.shared.promptCancelled()
    }

    @objc private func submit() {
        let pw = field.stringValue
        guard !pw.isEmpty else { return }
        message.textColor = NSColor(white: 0.7, alpha: 1)
        message.stringValue = String(localized: "Checking password…")
        PrivacyCurtain.shared.verify(pw) { [weak self] ok in
            guard let self else { return }
            self.field.stringValue = ""
            if ok {
                PrivacyCurtain.shared.liftAtMac("password at the curtain")
            } else {
                remoteLog("curtain", "wrong password at the curtain")
                self.message.textColor = .systemRed
                self.message.stringValue = String(localized: "Incorrect password. After 3 tries, wait 30 seconds.")
                self.makeFirstResponder(self.field)
            }
        }
    }

    private func roundedBox(size: NSSize, radius: CGFloat, alpha: CGFloat) -> NSView {
        let v = NSView(frame: NSRect(origin: .zero, size: size))
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(white: 1, alpha: alpha).cgColor
        v.layer?.cornerRadius = radius
        return v
    }
}
