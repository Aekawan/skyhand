import CoreGraphics
import XCTest
@testable import RemoteProtocol

final class MacDisplayTests: XCTestCase {
    private func display(_ w: Double, _ h: Double, _ mm: (Double, Double), x: Double = 0) -> MacDisplay? {
        MacDisplay(bounds: CGRect(x: x, y: 0, width: w, height: h), size: CGSize(width: mm.0, height: mm.1), isMain: x == 0)
    }

    func testSize() throws {
        let d = try XCTUnwrap(display(2560, 1440, (597, 336)))
        XCTAssertEqual(d.inches, 27); XCTAssertEqual(d.widthMM, 597); XCTAssertFalse(d.isPortrait); XCTAssertEqual(d.x, 1280)
        XCTAssertEqual(display(3440, 1440, (797, 334))?.inches, 34)
        XCTAssertEqual(display(3840, 2160, (1209, 680))?.inches, 55)
    }

    /// Turned on its side, whichever way round the size comes.
    func testPortrait() throws {
        for mm in [(597.0, 336.0), (336, 597)] {
            let d = try XCTUnwrap(display(1440, 2560, mm))
            XCTAssertTrue(d.isPortrait)
            XCTAssertEqual([d.widthMM, d.heightMM], [336, 597]); XCTAssertEqual(d.inches, 27)
        }
    }

    /// Sizes that can't be: only the shape is kept.
    func testUnknownSize() throws {
        for (w, h, mm) in [(1920.0, 1080.0, (0.0, 0.0)), (1920, 1080, (677.3, 381)), (1920, 1080, (160, 90)), (1920, 1080, (3000, 1688)), (1920, 1080, (500, 400))] {
            let d = try XCTUnwrap(display(w, h, mm))
            XCTAssertNil(d.inches, "\(mm)"); XCTAssertNil(d.widthMM); XCTAssertEqual(d.aspect, 1.778)
            XCTAssertEqual(hypot(d.size.width, d.size.height), 685.8, accuracy: 0.1)   // drawn as a 27-inch one
            XCTAssertEqual(d.size.width / d.size.height, 1.778, accuracy: 0.001)
        }
        // 72 to the inch on one axis only is a display that says so itself.
        XCTAssertNotNil(display(1280, 960, (452, 330))?.inches)
        XCTAssertNil(display(0, 0, (597, 336)))
        XCTAssertNil(display(4000, 10, (597, 336)))
    }

    func testSentWithTheModel() throws {
        var m = MacModel(name: "Mac mini (2024)", identifier: "Mac16,10", hasBattery: false)
        XCTAssertNil(try JSONDecoder().decode(MacModel.self, from: JSONEncoder().encode(m)).displays)
        for d in [[], [try XCTUnwrap(display(2560, 1440, (597, 336))), try XCTUnwrap(display(1440, 2560, (0, 0), x: 2560))]] {
            m.displays = d
            XCTAssertEqual(try JSONDecoder().decode(MacModel.self, from: JSONEncoder().encode(m)), m)
        }
        // Nothing odd in them costs the model, and what can't be understood isn't "no display".
        for odd in [#""two""#, "7", #"[{"aspect":0}]"#, #"[{"x":1}]"#, #"[{"aspect":1e300}]"#, "null"] {
            let back = try JSONDecoder().decode(MacModel.self, from: Data(#"{"family":"macMini","identifier":"Mac16,10","displays":\#(odd)}"#.utf8))
            XCTAssertEqual(back.family, .macMini); XCTAssertNil(back.displays, odd)
        }
        let some = try JSONDecoder().decode(MacModel.self, from: Data(#"{"family":"macMini","displays":[{"aspect":1.6,"widthMM":-4,"heightMM":"x","colour":1}]}"#.utf8))
        XCTAssertEqual(some.displays, [MacDisplay(widthMM: nil, heightMM: nil, aspect: 1.6, isMain: false)])
        // An app from before them.
        struct Old: Decodable { var family: String; var identifier: String }
        XCTAssertEqual(try JSONDecoder().decode(Old.self, from: JSONEncoder().encode(m)).identifier, "Mac16,10")
    }

    func testKeepsWhatWasKnown() {
        var old = MacModel(name: "Mac mini (2024)", identifier: "Mac16,10", hasBattery: false), new = old
        old.displays = [MacDisplay(widthMM: 597, heightMM: 336, aspect: 1.777)]
        XCTAssertEqual(new.keeping(old).displays?.count, 1)
        new.displays = []
        XCTAssertEqual(new.keeping(old).displays, [])
        XCTAssertNil(MacModel(name: nil, identifier: "Mac16,9", hasBattery: false).keeping(old).displays)
        XCTAssertNil(new.keeping(nil).displays?.first)
    }
}
