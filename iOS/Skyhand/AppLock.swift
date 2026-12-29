import SwiftUI
import UIKit

/// Skyhand opens only for the iPhone's owner: Face ID (or the passcode) when the app starts and after a while away
/// (`Wait`, a minute unless the owner chose another time). Until then nothing connects to the Mac (RemoteSession asks here) and a window covers the whole app,
/// sheets and alerts included. The same window hides the Mac's screen from the app switcher.
@MainActor
final class AppLock: ObservableObject {
    static let shared = AppLock()

    /// How long Skyhand may be left before it asks again. There is no "never": whoever picks up an open iPhone
    /// would have the Mac.
    enum Wait: Int, CaseIterable, Identifiable {
        case immediately = 0, minute = 60, fiveMinutes = 300, quarterHour = 900
        static let key = "askAgainAfter"
        var id: Int { rawValue }
        /// Anything that isn't one of the four counts as the usual minute.
        static var saved: Wait { (UserDefaults.standard.object(forKey: key) as? Int).flatMap(Wait.init) ?? .minute }
    }
    @Published private(set) var wait = Wait.saved

    @Published private(set) var locked = true
    @Published private(set) var asking = false
    /// The iPhone has no passcode, so nobody can show that it is theirs: Skyhand stays closed.
    @Published private(set) var noPasscode = false
    var onLock: (() -> Void)?
    var onUnlock: (() -> Void)?

    private var window: UIWindow?
    /// Keeps counting while the iPhone sleeps, and changing the clock doesn't move it.
    private var leftAt: ContinuousClock.Instant?
    /// Ask by itself once per visit; after "Cancel" the button asks.
    private var mayAsk = true
    private var waiting: [(Bool) -> Void] = []
    private let check: (String) async -> OwnerCheck.Answer

    init(check: @escaping (String) async -> OwnerCheck.Answer = OwnerCheck.ask) { self.check = check }

    /// Asking later than now takes the owner's yes: someone holding the open iPhone could give themselves time.
    func choose(_ new: Wait) async {
        guard new != wait else { return }
        if new.rawValue > wait.rawValue {
            guard !locked, await check(String(localized: "Wait longer before asking again")) == .yes, !locked else { return }
        }
        wait = new
        UserDefaults.standard.set(new.rawValue, forKey: Wait.key)
    }

    func start() {
        let c = NotificationCenter.default
        func on(_ n: Notification.Name, _ f: @escaping @MainActor (AppLock) -> Void) {
            c.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { f(.shared) } }
        }
        on(UIScene.willConnectNotification) { $0.cover() }
        on(UIApplication.didEnterBackgroundNotification) {
            $0.left()
            $0.cover()
            $0.settle(false)
        }
        on(UIApplication.willEnterForegroundNotification) {
            $0.mayAsk = true
            $0.cameBack()
            if !$0.locked { $0.uncover() }
        }
        on(UIApplication.didBecomeActiveNotification) {
            $0.cover(onlyIfLocked: true)
            if $0.locked, $0.mayAsk { $0.mayAsk = false; $0.ask() }
        }
    }

    func left(at now: ContinuousClock.Instant = .now) {
        if !locked, leftAt == nil { leftAt = now }
    }
    func cameBack(at now: ContinuousClock.Instant = .now) {
        if let leftAt, now - leftAt >= .seconds(wait.rawValue) { lock() }
        leftAt = nil
    }

    private func lock() {
        guard !locked else { return }
        locked = true
        onLock?()
    }

    func ask() {
        guard locked, !asking else { return }
        asking = true
        Task {
            let a = await check(String(localized: "Open Skyhand"))
            asking = false
            noPasscode = a == .noPasscode
            guard a == .yes else { return }
            locked = false
            leftAt = nil
            uncover()
            onUnlock?()
            settle(true)
        }
    }

    /// Waits for the lock screen's answer. nil when Skyhand wasn't locked; false when the user left instead.
    func passed() async -> Bool? {
        guard locked else { return nil }
        return await withCheckedContinuation { c in waiting.append { c.resume(returning: $0) } }
    }
    private func settle(_ ok: Bool) {
        let w = waiting
        waiting = []
        w.forEach { $0(ok) }
    }

    private func cover(onlyIfLocked: Bool = false) {
        guard locked || !onlyIfLocked else { return }
        if window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let w = UIWindow(windowScene: scene)
            w.windowLevel = .alert + 1
            w.overrideUserInterfaceStyle = .dark
            let h = UIHostingController(rootView: AppLockView(lock: self))
            h.view.backgroundColor = UIColor(Theme.background)
            h.view.accessibilityViewIsModal = true
            w.rootViewController = h
            window = w
        }
        window?.makeKeyAndVisible()   // also puts the keyboard of the page below away
    }

    private func uncover() {
        guard let w = window else { return }
        window = nil
        w.isHidden = true
        w.windowScene?.windows.first { $0 !== w && !$0.isHidden }?.makeKey()
    }
}

private struct AppLockView: View {
    @ObservedObject var lock: AppLock

    var body: some View {
        VStack(spacing: Theme.Space.section) {
            Image("LaunchMark").accessibilityHidden(true)
            if lock.locked, !lock.asking {
                if lock.noPasscode {
                    Text("Set a passcode on this iPhone to use Skyhand. Without one, anyone holding it could control your Mac.")
                        .foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                }
                Button { lock.ask() } label: { Text("Unlock Skyhand").frame(maxWidth: .infinity) }.buttonStyle(.primary)
            }
        }
        .frame(maxWidth: 360)
        .padding(Theme.Space.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
        .tint(Theme.accent).preferredColorScheme(.dark)
    }
}
