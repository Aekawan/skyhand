import ApplicationServices
import CoreGraphics
import Foundation
import RemoteProtocol

/// Turns client input into synthetic CGEvents. Needs the Accessibility permission.
final class InputInjector {
    /// Display the client is looking at; normalized coordinates map onto its bounds.
    var displayID: CGDirectDisplayID?
    /// Live Preview: the window being streamed, in global points (top-left origin); input maps onto it instead.
    var targetRect: (() -> CGRect?)?
    /// Live Preview: called before a click, to bring the streamed window to the front so the click lands in it.
    var beforeClick: (() -> Void)?

    private let source = CGEventSource(stateID: .hidSystemState)
    private var pressedButtons: Set<MouseButton> = []
    private var pressedKeys: Set<UInt16> = []
    private var lastModifiers: Modifiers = []
    private var lastPoint = CGPoint.zero
    private var warnedNoPermission = false

    static var isTrusted: Bool { AXIsProcessTrusted() }

    func handle(_ event: InputEvent) {
        guard Self.isTrusted else {
            if !warnedNoPermission {
                warnedNoPermission = true
                remoteLog("input", "Accessibility permission missing: input ignored. "
                          + "Grant it in System Settings › Privacy & Security › Accessibility, then restart.")
            }
            return
        }
        warnedNoPermission = false

        switch event {
        case let .mouseMove(x, y):
            let p = point(x, y)
            let type: CGEventType
            if pressedButtons.contains(.left) { type = .leftMouseDragged }
            else if pressedButtons.contains(.right) { type = .rightMouseDragged }
            else if pressedButtons.contains(.middle) { type = .otherMouseDragged }
            else { type = .mouseMoved }
            let button: CGMouseButton = type == .rightMouseDragged ? .right : type == .otherMouseDragged ? .center : .left
            postMouse(type, at: p, button: button, clickCount: nil)

        case let .mouseDown(button, x, y, clickCount):
            if pressedButtons.isEmpty { beforeClick?() }
            pressedButtons.insert(button)
            let (type, cg) = Self.downType(button)
            postMouse(type, at: point(x, y), button: cg, clickCount: clickCount)

        case let .mouseUp(button, x, y, clickCount):
            pressedButtons.remove(button)
            let (type, cg) = Self.upType(button)
            postMouse(type, at: point(x, y), button: cg, clickCount: clickCount)

        case let .scroll(dx, dy):
            let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                            wheel1: Int32(clamping: Int(dy.rounded())), wheel2: Int32(clamping: Int(dx.rounded())), wheel3: 0)
            e?.flags = lastModifiers.cgFlags
            e?.post(tap: .cghidEventTap)

        case let .key(keyCode, down, modifiers):
            if down { pressedKeys.insert(keyCode) } else { pressedKeys.remove(keyCode) }
            lastModifiers = modifiers
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: down)
            var flags = modifiers.cgFlags
            // Arrow keys from a real keyboard carry these two flags, and the system shortcuts for
            // Spaces and Mission Control (⌃← ⌃→ ⌃↑ ⌃↓) only match when they're there.
            if (123...126).contains(keyCode) { flags.formUnion([.maskNumericPad, .maskSecondaryFn]) }
            e?.flags = flags
            PhoneKeys.post(e)

        case let .text(text):
            typeText(text)
        }
    }

    /// Releases anything still held when a client disconnects mid-drag or mid-keypress.
    func releaseAll() {
        guard Self.isTrusted else { return }
        for button in pressedButtons {
            let (type, cg) = Self.upType(button)
            postMouse(type, at: lastPoint, button: cg, clickCount: 1)
        }
        for key in pressedKeys {
            PhoneKeys.post(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false))
        }
        pressedButtons.removeAll()
        pressedKeys.removeAll()
        lastModifiers = []
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        let bounds = targetRect?() ?? CGDisplayBounds(displayID ?? CGMainDisplayID())
        let nx = min(max(x, 0), 1), ny = min(max(y, 0), 1)
        let p = CGPoint(x: bounds.minX + nx * (bounds.width - 1), y: bounds.minY + ny * (bounds.height - 1))
        lastPoint = p
        return p
    }

    private func postMouse(_ type: CGEventType, at p: CGPoint, button: CGMouseButton, clickCount: Int?) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        if let clickCount { e.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clickCount))) }
        e.flags = lastModifiers.cgFlags
        e.post(tap: .cghidEventTap)
    }

    private func typeText(_ text: String) {
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 16, units.count)])
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                chunk.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                PhoneKeys.post(e)
            }
            i += 16
        }
    }

    private static func downType(_ b: MouseButton) -> (CGEventType, CGMouseButton) {
        switch b {
        case .left: return (.leftMouseDown, .left)
        case .right: return (.rightMouseDown, .right)
        case .middle: return (.otherMouseDown, .center)
        }
    }

    private static func upType(_ b: MouseButton) -> (CGEventType, CGMouseButton) {
        switch b {
        case .left: return (.leftMouseUp, .left)
        case .right: return (.rightMouseUp, .right)
        case .middle: return (.otherMouseUp, .center)
        }
    }
}

extension Modifiers {
    var cgFlags: CGEventFlags {
        var f: CGEventFlags = []
        if contains(.shift) { f.insert(.maskShift) }
        if contains(.control) { f.insert(.maskControl) }
        if contains(.option) { f.insert(.maskAlternate) }
        if contains(.command) { f.insert(.maskCommand) }
        if contains(.capsLock) { f.insert(.maskAlphaShift) }
        if contains(.function) { f.insert(.maskSecondaryFn) }
        return f
    }
}
