#if DEBUG
import ObjectiveC
import RemoteProtocol
import UIKit

/// Development check for "an open menu must stay still" (scripts/check-menus.sh).
///
/// `-menuWatch YES` writes to the log when iOS replaces an open menu (it flickers) and when its list moves back
/// towards the top by itself, while everything a live connection changes is sent through the session, several
/// times a second (`-menuWatchQuiet YES`: only what the real connection changes).
/// `-menuWatchAuto YES` also opens every menu on the stream screen in turn, scrolls it to its end, and says PASS or FAIL.
@MainActor
enum MenuWatch {
    private static var timer: Timer?
    private static var replaced = 0
    private static var jumps = 0
    private static var lastOffset: CGFloat?
    private static var ticks = 0

    static func start(_ session: RemoteSession) {
        guard timer == nil, UserDefaults.standard.bool(forKey: "menuWatch") else { return }
        if let a = class_getInstanceMethod(UIContextMenuInteraction.self, #selector(UIContextMenuInteraction.updateVisibleMenu(_:))),
           let b = class_getInstanceMethod(UIContextMenuInteraction.self, #selector(UIContextMenuInteraction.menuWatch_update(_:))) {
            method_exchangeImplementations(a, b)
        }
        let quiet = UserDefaults.standard.bool(forKey: "menuWatchQuiet")
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                ticks += 1
                look()
                if !quiet, ticks % 4 == 0 { session.demoLiveUpdates(ticks / 4) }
            }
        }
        NSLog("MenuWatch on, %@", quiet ? "real updates only" : "with simulated updates")
        if UserDefaults.standard.bool(forKey: "menuWatchAuto") { Task { await checkAll() } }
    }

    fileprivate static func noteReplaced() { replaced += 1; NSLog("MenuWatch replaced %d", replaced) }

    private static var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    }

    /// The open menu's list: did it move back towards its top without a finger on it?
    private static func look() {
        guard let list = windows.lazy.compactMap({ openList($0) }).first else {
            if lastOffset != nil { NSLog("MenuWatch closed: replaced %d, jumps %d", replaced, jumps); replaced = 0; jumps = 0 }
            lastOffset = nil
            return
        }
        let y = list.contentOffset.y
        if let last = lastOffset {
            if last - y > 20, !list.isTracking, !list.isDragging, !list.isDecelerating {
                jumps += 1
                NSLog("MenuWatch jump %.0f -> %.0f", last, y)
            }
        } else {
            NSLog("MenuWatch opened, height %.0f of %.0f", list.bounds.height, list.contentSize.height)
        }
        lastOffset = y
    }

    private static func checkAll() async {
        try? await Task.sleep(for: .seconds(3))
        let buttons = windows.flatMap { all(UIControl.self, in: $0) }.filter { $0.showsMenuAsPrimaryAction && !$0.isHidden }
        var failed = buttons.isEmpty
        for (n, button) in buttons.enumerated() {
            replaced = 0; jumps = 0
            if #available(iOS 17.4, *) { button.performPrimaryAction() }
            try? await Task.sleep(for: .seconds(1.5))
            guard let list = windows.lazy.compactMap({ openList($0) }).first else {
                NSLog("MenuWatch FAIL menu %d: did not open", n + 1); failed = true; continue
            }
            // Updates while it was still opening don't count, only from here.
            let end = max(0, list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
            list.setContentOffset(CGPoint(x: 0, y: end), animated: false)
            lastOffset = end; replaced = 0; jumps = 0
            try? await Task.sleep(for: .seconds(8))
            let open = list.window != nil
            let ok = open && replaced == 0 && jumps == 0 && abs(list.contentOffset.y - end) < 2
            NSLog("MenuWatch %@ menu %d of %d: scrolled to %.0f, now %.0f, replaced %d, jumps %d, %@", ok ? "PASS" : "FAIL",
                  n + 1, buttons.count, end, list.contentOffset.y, replaced, jumps, open ? "still open" : "closed or rebuilt")
            if !ok { failed = true }
            button.contextMenuInteraction?.dismissMenu()
            try? await Task.sleep(for: .seconds(1.5))
        }
        NSLog("MenuWatch RESULT %@ (%d menus)", failed ? "FAIL" : "PASS", buttons.count)
    }

    private static func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { all(type, in: $0) }
    }

    private static func openList(_ view: UIView) -> UIScrollView? {
        if String(describing: Swift.type(of: view)).contains("ContextMenu"), let s = all(UIScrollView.self, in: view).first { return s }
        for sub in view.subviews { if let s = openList(sub) { return s } }
        return nil
    }
}

extension UIContextMenuInteraction {
    @objc fileprivate func menuWatch_update(_ block: (UIMenu) -> UIMenu) {
        MainActor.assumeIsolated { MenuWatch.noteReplaced() }
        menuWatch_update(block)   // the original (exchanged)
    }
}
#endif
