import Foundation
import IOKit.pwr_mgt
import RemoteProtocol

/// Keeps the Mac reachable without changing any system setting: power assertions only last
/// while this process runs (like `caffeinate`), so quitting the host restores normal sleep.
final class PowerManager: @unchecked Sendable {
    private var idleSleepAssertion: IOPMAssertionID = 0
    private var displayAssertion: IOPMAssertionID = 0
    private let lock = NSLock()

    var preventsSleep: Bool {
        lock.lock(); defer { lock.unlock() }
        return idleSleepAssertion != 0
    }

    /// No idle system sleep: the network (Tailscale) stays up, so the phone can always connect.
    /// The display may still turn off; a connecting client wakes it.
    func setPreventSleep(_ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        if on, idleSleepAssertion == 0 {
            let r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "Skyhand: stay reachable for remote control" as CFString,
                                                &idleSleepAssertion)
            if r != kIOReturnSuccess { idleSleepAssertion = 0 }
        } else if !on, idleSleepAssertion != 0 {
            IOPMAssertionRelease(idleSleepAssertion)
            idleSleepAssertion = 0
        }
    }

    /// While someone is watching: wake the display now and keep it on.
    func setClientActive(_ active: Bool) {
        lock.lock(); defer { lock.unlock() }
        if active {
            var activity: IOPMAssertionID = 0
            IOPMAssertionDeclareUserActivity("Skyhand client connected" as CFString, kIOPMUserActiveRemote, &activity)
            if displayAssertion == 0 {
                IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                            IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "Skyhand: remote session active" as CFString, &displayAssertion)
            }
        } else if displayAssertion != 0 {
            IOPMAssertionRelease(displayAssertion)
            displayAssertion = 0
        }
    }
}

/// Exits the process if a watched queue stops responding, so launchd (KeepAlive) starts a fresh
/// host instead of leaving a hung one that nobody can reach.
final class Watchdog: @unchecked Sendable {
    private let queues: [(String, DispatchQueue)]
    private let timeout: TimeInterval
    private let thread = DispatchQueue(label: "skyhand.watchdog", qos: .utility)
    private var lastSeen: [String: Date] = [:]
    private let lock = NSLock()

    init(queues: [(String, DispatchQueue)], timeout: TimeInterval = 30) {
        self.queues = queues
        self.timeout = timeout
    }

    func start() {
        let now = Date()
        for (name, _) in queues { lastSeen[name] = now }
        tick()
    }

    private func tick() {
        let now = Date()
        for (name, q) in queues {
            q.async { [weak self] in
                guard let self else { return }
                self.lock.lock(); self.lastSeen[name] = Date(); self.lock.unlock()
            }
            lock.lock()
            let seen = lastSeen[name] ?? now
            lock.unlock()
            if now.timeIntervalSince(seen) > timeout {
                remoteLog("watchdog", "\(name) queue unresponsive for \(Int(timeout)) s — exiting so launchd restarts the host")
                exit(3)
            }
        }
        thread.asyncAfter(deadline: .now() + 5) { [weak self] in self?.tick() }
    }
}
