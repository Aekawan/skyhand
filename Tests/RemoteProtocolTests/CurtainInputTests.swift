#if os(macOS)
import CoreGraphics
import XCTest
@testable import RemoteProtocol

final class CurtainInputTests: XCTestCase {
    private typealias Rules = CurtainInputRules
    private let hotkey: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
    private let notice = CGRect(x: 500, y: 900, width: 360, height: 40)
    private let card = CGRect(x: 500, y: 400, width: 380, height: 190)

    private func key(_ code: UInt16, _ flags: CGEventFlags = [], up: Bool = false, pid: Int64 = 0, isRepeat: Bool = false) -> Rules.Event {
        .init(type: up ? 11 : 10, sourcePID: pid, keyCode: code, flags: flags, isRepeat: isRepeat)
    }
    private func mouse(_ type: UInt32, _ x: Double, _ y: Double, button: Int64 = 0, pid: Int64 = 0) -> Rules.Event {
        .init(type: type, sourcePID: pid, button: button, location: CGPoint(x: x, y: y))
    }

    func testHardwareIsHeldBack() {
        var r = Rules()
        r.notice = notice
        XCTAssertEqual(r.decide(key(0)), .swallow)
        XCTAssertEqual(r.decide(key(0, up: true)), .swallow)
        XCTAssertEqual(r.decide(key(48, .maskCommand)), .swallow)            // ⌘Tab
        XCTAssertEqual(r.decide(key(12, .maskCommand)), .swallow)            // ⌘Q
        XCTAssertEqual(r.decide(key(53, [.maskCommand, .maskAlternate])), .swallow)
        for t: UInt32 in [1, 2, 3, 4, 6, 7, 25, 26, 27, 22, 29, 30, 34] {
            XCTAssertEqual(r.decide(mouse(t, 100, 100)), .swallow, "event type \(t)")
        }
        XCTAssertEqual(r.decide(mouse(5, 100, 100)), .pass, "the pointer may move, to find the notice")
    }

    func testPhoneAndAgentsPass() {
        var r = Rules()
        r.notice = notice
        r.card = card
        r.cardHasKeyboard = true
        for t: UInt32 in [1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 22, 25, 26, 27, 29] {
            XCTAssertEqual(r.decide(.init(type: t, sourcePID: 4242, location: CGPoint(x: 100, y: 100))), .pass, "event type \(t)")
        }
        XCTAssertEqual(r.decide(key(31, hotkey, pid: 4242)), .pass, "only a key at the Mac opens the card")
    }

    func testWaysToOpenTheScreen() {
        var r = Rules()
        r.notice = notice
        XCTAssertEqual(r.decide(key(31, hotkey)), .prompt)
        XCTAssertEqual(r.decide(key(31, hotkey, isRepeat: true)), .swallow)
        XCTAssertEqual(r.decide(mouse(1, 600, 920)), .prompt)
        XCTAssertEqual(r.decide(mouse(2, 600, 920)), .swallow)
        // ⌃⌘Q, macOS's lock screen, press and release.
        XCTAssertEqual(r.decide(key(12, [.maskControl, .maskCommand])), .pass)
        XCTAssertEqual(r.decide(key(12, [.maskControl, .maskCommand], up: true)), .pass)
        XCTAssertEqual(r.decide(.init(type: 14)), .pass, "power button, brightness, volume")
    }

    func testHotkeysWorkFromHeldBackModifiers() {
        var r = Rules()
        XCTAssertEqual(r.decide(.init(type: 12, flags: [.maskControl, .maskCommand])), .swallow)
        XCTAssertEqual(r.decide(key(12)), .pass)
        XCTAssertEqual(r.heldModifiers, [.maskControl, .maskCommand])
        XCTAssertEqual(r.decide(.init(type: 12, flags: hotkey)), .swallow)
        XCTAssertEqual(r.decide(key(31)), .prompt)
        r.card = card
        r.cardHasKeyboard = true
        XCTAssertEqual(r.heldModifiers, [], "releases are hidden while the password field has the keyboard")
    }

    func testPasswordCard() {
        var r = Rules()
        r.card = card
        XCTAssertEqual(r.decide(key(0)), .prompt, "the card lost the keyboard: take it back")
        r.cardHasKeyboard = true
        XCTAssertEqual(r.decide(key(0)), .pass)
        XCTAssertEqual(r.decide(key(0, up: true)), .pass)
        XCTAssertEqual(r.decide(key(0, .maskShift)), .pass)
        XCTAssertEqual(r.decide(key(36)), .pass)                              // Return
        XCTAssertEqual(r.decide(key(9, .maskCommand)), .pass)                 // ⌘V
        XCTAssertEqual(r.decide(key(48, .maskCommand)), .swallow)             // ⌘Tab
        XCTAssertEqual(r.decide(key(49, .maskCommand)), .swallow)             // ⌘Space
        XCTAssertEqual(r.decide(key(123, .maskControl)), .swallow)            // ⌃←
        XCTAssertEqual(r.decide(key(160)), .swallow)                          // Mission Control
        XCTAssertEqual(r.decide(mouse(1, 600, 500)), .pass)
        XCTAssertEqual(r.decide(mouse(6, 10, 10)), .pass, "a drag that began in the card")
        XCTAssertEqual(r.decide(mouse(2, 10, 10)), .pass)
        XCTAssertEqual(r.decide(mouse(1, 10, 10)), .swallow)
        XCTAssertEqual(r.decide(mouse(2, 10, 10)), .swallow)
    }

    func testNothingStaysHeldDown() {
        var r = Rules(heldKeys: [56], heldButtons: [0], heldModifiers: .maskShift)
        XCTAssertEqual(r.decide(key(56, up: true)), .pass)
        XCTAssertEqual(r.decide(key(56, up: true)), .swallow)
        XCTAssertEqual(r.decide(mouse(6, 5, 5)), .pass)
        XCTAssertEqual(r.decide(mouse(2, 5, 5)), .pass)
        XCTAssertEqual(r.decide(mouse(2, 5, 5)), .swallow)
        XCTAssertEqual(r.decide(.init(type: 12, flags: [])), .pass)
        XCTAssertEqual(r.decide(.init(type: 12, flags: .maskShift)), .swallow)
    }

    func testPausedLetsEverythingThrough() {
        var r = Rules()
        r.paused = true
        for t: UInt32 in [1, 2, 5, 6, 10, 11, 12, 22, 29] { XCTAssertEqual(r.decide(.init(type: t)), .pass) }
        r.paused = false
        XCTAssertEqual(r.decide(key(0)), .swallow)
    }

    func testPhonePointerWins() {
        var r = Rules()
        r.phoneIsPointing = true
        XCTAssertEqual(r.decide(mouse(5, 1, 1)), .swallow)
        r.card = card
        XCTAssertEqual(r.decide(mouse(5, 1, 1)), .pass, "the owner needs the pointer for the card")
    }
}
#endif
