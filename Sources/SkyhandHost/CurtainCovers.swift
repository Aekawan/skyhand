import AppKit
import RemoteProtocol

/// Where the covers go: this Mac's displays, or made-up ones in the tests.
@MainActor protocol CurtainGlass: AnyObject {
    /// Every display with a picture of its own (one that mirrors another has none), as the window server lays them out.
    func displays() -> [CGDirectDisplayID: CGRect]
    /// A new cover over a display, in front of everything. The one it had before goes away after that.
    func cover(_ id: CGDirectDisplayID, _ frame: CGRect)
    func uncover(_ id: CGDirectDisplayID)
    /// The covers that really are on screen, and where. A display that sleeps shows nothing: its cover counts as there.
    func onScreen() -> [CGDirectDisplayID: CGRect]
}

/// Keeps every display covered while the curtain is on: also one that is plugged in, switched on, woken, moved or given
/// another resolution later. What it has done is not taken for granted: `look` compares it with what is on screen.
@MainActor final class CurtainCovers {
    /// Looks in a row that found a display without its cover before that counts. A new window takes a moment to show.
    static let patience = 3
    private let glass: CurtainGlass
    private var covers: [CGDirectDisplayID: CGRect] = [:]
    private var missed: [CGDirectDisplayID: Int] = [:]
    /// Displays that show the Mac's picture although the curtain is on.
    private(set) var bare: Set<CGDirectDisplayID> = []

    init(glass: CurtainGlass) { self.glass = glass }

    /// What changed, for the log; empty when everything is as it was. `locked`: the lock screen is in front, so whether
    /// a cover shows can't be told and doesn't matter; new displays still get theirs.
    @discardableResult func look(locked: Bool = false) -> [String] {
        let displays = glass.displays()
        // Asleep, or in the middle of a change: nothing to see, and the covers stay for when it is back.
        guard !displays.isEmpty else { return [] }
        var told: [String] = []
        let shown = glass.onScreen()
        for (id, frame) in displays.sorted(by: { $0.key < $1.key }) {
            let size = "display \(id), \(Int(frame.width))x\(Int(frame.height))"
            if covers[id] != frame {
                told.append(covers[id] == nil ? "\(size): covered" : "\(size): changed, covered again")
                missed[id] = 0
            } else if shown[id]?.contains(frame) == true {
                missed[id] = 0
                continue
            } else if locked {
                continue
            } else {
                missed[id, default: 0] += 1
                if missed[id] == Self.patience { told.append("\(size): its cover is not on screen") }
                // Not at every look: the new one gets the time to show, too.
                guard missed[id]! % 2 == 0 else { continue }
            }
            glass.cover(id, frame)
            covers[id] = frame
        }
        // Last, so nothing is ever without a cover in between.
        for id in covers.keys.sorted() where displays[id] == nil {
            glass.uncover(id)
            covers[id] = nil; missed[id] = nil
            told.append("display \(id): gone")
        }
        bare = Set(missed.filter { $0.value >= Self.patience }.keys)
        return told
    }

    func takeAway() {
        covers.keys.forEach(glass.uncover)
        covers = [:]; missed = [:]; bare = []
    }
}

/// Black windows on this Mac's displays.
@MainActor final class BlackWindows: CurtainGlass {
    static let level = Int(CGWindowLevelForKey(.screenSaverWindow))
    private var windows: [CGDirectDisplayID: NSWindow] = [:]

    /// Asked of the window server, not of `NSScreen`, which hears of a change later.
    func displays() -> [CGDirectDisplayID: CGRect] {
        var n: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        guard CGGetActiveDisplayList(32, &ids, &n) == .success else { return [:] }
        return Dictionary(uniqueKeysWithValues: ids.prefix(Int(n)).filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
            .map { ($0, CGDisplayBounds($0)) }.filter { $0.1.width > 1 && $0.1.height > 1 })
    }

    func cover(_ id: CGDirectDisplayID, _ frame: CGRect) {
        // AppKit counts from the bottom of the main display.
        let top = CGDisplayBounds(CGMainDisplayID()).height
        let place = NSRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        let w = NSWindow(contentRect: place, styleMask: .borderless, backing: .buffered, defer: false)
        w.backgroundColor = .black
        w.isOpaque = true
        w.hasShadow = false
        w.animationBehavior = .none
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        // Above the menu bar, the Dock and full-screen apps.
        w.level = NSWindow.Level(rawValue: Self.level)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.setFrame(place, display: true)
        w.orderFrontRegardless()
        windows.updateValue(w, forKey: id)?.orderOut(nil)
    }

    func uncover(_ id: CGDirectDisplayID) { windows.removeValue(forKey: id)?.orderOut(nil) }

    func onScreen() -> [CGDirectDisplayID: CGRect] {
        guard !windows.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] else { return [:] }
        let mine = Dictionary(windows.map { ($0.value.windowNumber, $0.key) }, uniquingKeysWith: { a, _ in a })
        var found: [CGDirectDisplayID: CGRect] = [:]
        for id in windows.keys where CGDisplayIsAsleep(id) != 0 { found[id] = CGDisplayBounds(id) }
        for w in list {
            guard let n = w[kCGWindowNumber] as? Int, let id = mine[n], let b = w[kCGWindowBounds] as? NSDictionary else { continue }
            found[id] = CGRect(dictionaryRepresentation: b)
        }
        return found
    }
}
