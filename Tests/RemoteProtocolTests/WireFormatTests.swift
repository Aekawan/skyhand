import XCTest
@testable import RemoteProtocol

/// The sealed service messages as they look on the wire. Paired devices of every build read and write
/// these exact shapes, so a change here is a protocol change (and the version stays 5).
final class WireFormatTests: XCTestCase {
    private func json(_ m: ServiceMessage) throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return String(decoding: try e.encode(m), as: UTF8.self)
    }

    func testProtocolVersion() {
        XCTAssertEqual(RemoteProtocolConstants.version, 5)
    }

    func testServiceMessagesKeepTheirShape() throws {
        XCTAssertEqual(try json(.leaving), #"{"leaving":{}}"#)
        XCTAssertEqual(try json(.linkReport("x")), #"{"linkReport":{"_0":"x"}}"#)
        XCTAssertEqual(try json(.video(on: false)), #"{"video":{"on":false}}"#)
        XCTAssertEqual(try json(.audio(on: true)), #"{"audio":{"on":true}}"#)
        XCTAssertEqual(try json(.tryDirect), #"{"tryDirect":{}}"#)
        XCTAssertEqual(try json(.controlsRequest), #"{"controlsRequest":{}}"#)
        XCTAssertEqual(try json(.setControl(.curtain, value: 1)), #"{"setControl":{"_0":"curtain","value":1}}"#)
        XCTAssertEqual(try json(.insertText(id: "i", text: "t", enter: true)), #"{"insertText":{"enter":true,"id":"i","text":"t"}}"#)
        XCTAssertEqual(try json(.insertTextDone(id: "i", error: nil)), #"{"insertTextDone":{"id":"i"}}"#)
        XCTAssertEqual(try json(.ocrRequest(id: "o", rect: NormRect(x: 0, y: 0, width: 1, height: 1))),
                       #"{"ocrRequest":{"id":"o","rect":{"height":1,"width":1,"x":0,"y":0}}}"#)
        XCTAssertEqual(try json(.watchStop(id: nil)), #"{"watchStop":{}}"#)
        XCTAssertEqual(try json(.windowListRequest), #"{"windowListRequest":{}}"#)
        XCTAssertEqual(try json(.selectWindow(7)), #"{"selectWindow":{"_0":7}}"#)
        XCTAssertEqual(try json(.fileList(path: "~")), #"{"fileList":{"path":"~"}}"#)
        XCTAssertEqual(try json(.fileRead(path: "a", offset: 0, length: 9)), #"{"fileRead":{"length":9,"offset":0,"path":"a"}}"#)
        XCTAssertEqual(try json(.clipboardSkipped("why")), #"{"clipboardSkipped":{"_0":"why"}}"#)
        XCTAssertEqual(try json(.showPermissionSetup), #"{"showPermissionSetup":{}}"#)
    }

    /// A message of a closed feature: the full build reads it, an open build drops it (and goes on).
    func testClosedMessagesAreReadOnlyByTheFullBuild() {
        let closed = Data(#"{"agentListRequest":{}}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(ServiceMessage.self, from: closed))
        XCTAssertNoThrow(try JSONDecoder().decode(ServiceMessage.self, from: Data(#"{"leaving":{}}"#.utf8)))
    }
}
