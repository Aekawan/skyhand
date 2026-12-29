#if os(macOS)
import CoreGraphics
import Foundation

/// What happens to one mouse or keyboard event while the privacy curtain is down (decided here, without
/// touching the system, so it can be tested; `CurtainInputBlocker` in the host applies it).
///
/// The keyboard, mouse and trackpad attached to the Mac do nothing, except what the owner needs to open the
/// screen: ⌃⌥⌘O, a click on the notice, the password card, and ⌃⌘Q (macOS's own lock screen, which takes
/// the login password or Touch ID). Events made by software carry the process id of their maker; events
/// from hardware carry 0. So what the iPhone does (posted by Skyhand) and what agents do is never held back.
public struct CurtainInputRules: Sendable {
    public enum Verdict: Equatable, Sendable {
        case pass, swallow
        /// Swallow it, and show the password card (or give it the keyboard again).
        case prompt
    }

    public struct Event: Sendable {
        public var type: UInt32
        public var sourcePID: Int64
        public var keyCode: UInt16
        public var flags: CGEventFlags
        public var button: Int64
        public var isRepeat: Bool
        /// Global, top-left origin.
        public var location: CGPoint
        public init(type: UInt32, sourcePID: Int64 = 0, keyCode: UInt16 = 0, flags: CGEventFlags = [], button: Int64 = 0,
                    isRepeat: Bool = false, location: CGPoint = .zero) {
            self.type = type; self.sourcePID = sourcePID; self.keyCode = keyCode; self.flags = flags
            self.button = button; self.isRepeat = isRepeat; self.location = location
        }
    }

    /// Nothing is held back: the lock screen is up, another user is at the Mac, or Skyhand itself hangs
    /// (then the password card could not appear, and the Mac must not stay locked).
    public var paused = false
    /// The notice at the bottom of the curtain, and the password card. Global, top-left origin.
    public var notice: CGRect?
    public var card: CGRect?
    /// While the password field has the keyboard, macOS hides key presses from everyone else, modifiers
    /// included: what was held down before is no longer known.
    public var cardHasKeyboard = false { didSet { if cardHasKeyboard != oldValue { heldModifiers = [] } } }
    /// The phone moved the pointer a moment ago: the Mac's own mouse must not pull it away.
    public var phoneIsPointing = false

    /// Keys, buttons and modifiers whose press got through: their release must get through too, or an app
    /// would think they are still held.
    private var openKeys: Set<UInt16>
    private var openButtons: Set<Int64>
    private var openModifiers: CGEventFlags

    /// The modifiers held down on the Mac's own keyboard, although their presses were held back.
    public private(set) var heldModifiers: CGEventFlags = []

    private static let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]

    public init(heldKeys: Set<UInt16> = [], heldButtons: Set<Int64> = [], heldModifiers: CGEventFlags = []) {
        openKeys = heldKeys
        openButtons = heldButtons
        openModifiers = heldModifiers.intersection(Self.modifiers)
    }

    public mutating func decide(_ e: Event) -> Verdict {
        if e.sourcePID != 0 { return .pass }
        if e.type == 12 { heldModifiers = e.flags.intersection(Self.modifiers) }
        if paused { return .pass }
        switch e.type {
        case 0, 14:   // null; system-defined (brightness, volume, power button)
            return .pass
        case 10: return keyDown(e)
        case 11:
            return openKeys.remove(e.keyCode) != nil ? .pass : .swallow
        case 12:
            if cardHasKeyboard { return .pass }
            guard !openModifiers.isEmpty else { return .swallow }
            openModifiers.formIntersection(e.flags)
            return .pass
        case 1, 3, 25:
            if card == nil, let notice, notice.contains(e.location) { return .prompt }
            guard let card, card.contains(e.location) else { return .swallow }
            openButtons.insert(e.button)
            return .pass
        case 2, 4, 26:
            return openButtons.remove(e.button) != nil ? .pass : .swallow
        case 6, 7, 27:
            return openButtons.contains(e.button) ? .pass : .swallow
        case 5:
            return phoneIsPointing && card == nil ? .swallow : .pass
        default:      // scrolling, trackpad gestures, anything new
            return .swallow
        }
    }

    private mutating func keyDown(_ e: Event) -> Verdict {
        let mods = e.flags.union(heldModifiers).intersection(Self.modifiers).subtracting(.maskSecondaryFn)
        if e.keyCode == 31, mods == [.maskControl, .maskAlternate, .maskCommand] { return e.isRepeat ? .swallow : .prompt }
        if e.keyCode == 12, mods == [.maskControl, .maskCommand] { return open(e) }
        guard card != nil else { return .swallow }
        guard cardHasKeyboard else { return e.isRepeat ? .swallow : .prompt }
        // Into the password field: text, and ⌘A / ⌘V. Not ⌘Tab, ⌘Space, ⌃← or the Mission Control key.
        if e.keyCode >= 128 || mods.contains(.maskControl) { return .swallow }
        if mods.contains(.maskCommand), e.keyCode != 0, e.keyCode != 9 { return .swallow }
        return open(e)
    }

    private mutating func open(_ e: Event) -> Verdict {
        openKeys.insert(e.keyCode)
        return .pass
    }
}
#endif
