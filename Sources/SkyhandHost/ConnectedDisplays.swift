import AppKit
import CoreGraphics
import RemoteProtocol

/// The displays connected to a Mac that has none of its own, once they have stopped changing: while a Mac wakes up,
/// macOS first shows it a made-up one, and a display that is being plugged in comes and goes.
final class ConnectedDisplays: @unchecked Sendable {
    static let shared = ConnectedDisplays()

    /// One display as macOS lists it.
    struct Seen {
        var bounds: CGRect, size: CGSize, isMain: Bool
        /// Shows the same as another one.
        var isCopy = false
        /// Made by macOS itself, so that there is something to draw on.
        var isMadeUp = false
    }

    private let lock = NSLock()
    private var known: [MacDisplay]?, latest: [MacDisplay]?, since = Date.distantPast, dark = false
    private let read: @Sendable () -> [Seen]?
    /// They have changed, and stayed that way (any thread).
    private var changed: (@Sendable () -> Void)?

    init(read: @escaping @Sendable () -> [Seen]? = ConnectedDisplays.online) { self.read = read }

    /// nil: not sure yet.
    func now(_ time: Date = Date()) -> [MacDisplay]? {
        let seen = read()
        return lock.withLock {
            guard let seen else { return known }
            let d = Self.displays(seen)
            if d != latest { (latest, since) = (d, time) }
            // Some displays leave when their light goes off: that isn't the same as pulling out the cable.
            if d.isEmpty, dark { since = time }
            if d != known, time.timeIntervalSince(since) >= (d.isEmpty ? 10 : 2) { known = d }
            return known
        }
    }

    /// Something is being plugged in or out, or the Mac's displays go to sleep or wake up.
    func unsettled(_ time: Date = Date(), dark: Bool? = nil) {
        lock.withLock { since = time; if let dark { self.dark = dark } }
    }

    static func displays(_ seen: [Seen]) -> [MacDisplay] {
        seen.filter { !$0.isCopy && !$0.isMadeUp }.compactMap { MacDisplay(bounds: $0.bounds, size: $0.size, isMain: $0.isMain) }
    }

    private static let online: @Sendable () -> [Seen]? = {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &n) == .success else { return nil }
        return ids.prefix(Int(n)).map {
            Seen(bounds: CGDisplayBounds($0), size: CGDisplayScreenSize($0), isMain: CGDisplayIsMain($0) != 0,
                 isCopy: CGDisplayMirrorsDisplay($0) != kCGNullDirectDisplay, isMadeUp: CGDisplayVendorNumber($0) == kDisplayVendorIDUnknown)
        }
    }

    /// Hears of changes from now on, and says when they have settled.
    @MainActor func listen(_ changed: @escaping @Sendable () -> Void) {
        let first = lock.withLock { () -> Bool in defer { self.changed = changed }; return self.changed == nil }
        guard first else { return }
        _ = now()
        CGDisplayRegisterReconfigurationCallback({ _, _, me in
            guard let me else { return }
            Unmanaged<ConnectedDisplays>.fromOpaque(me).takeUnretainedValue().moved()
        }, Unmanaged.passUnretained(self).toOpaque())
        for (name, dark) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.moved(dark: dark) }
        }
        moved()
    }

    private func moved(dark: Bool? = nil) {
        unsettled(dark: dark)
        for wait in [2.1, 10.1] {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self else { return }
                let before = self.lock.withLock { self.known }
                if self.now() != before { self.lock.withLock { self.changed }?() }
            }
        }
    }
}
