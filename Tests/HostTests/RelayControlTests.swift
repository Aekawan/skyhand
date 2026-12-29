import Foundation
import Network
import RemoteProtocol
@testable import SkyhandHost
import XCTest

/// Which relay the Mac uses, and the look at a new one before it is taken.
final class RelayControlTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: dir.appendingPathComponent(name)) }
    private func choice(_ option: String? = nil) -> RelayControl.Choice { RelayControl.choice(option: option, stateDirectory: dir) }

    func testWhichRelayIsUsed() throws {
        let key = Base64URL.encode(Data(repeating: 9, count: 32))
        XCTAssertEqual(choice(), .skyhand)
        XCTAssertEqual(choice().told, "")
        // By hand, as before this: used as it was, and not told to the phones without a key they could check.
        try write("relay", "old.example.com:7000\n")
        XCTAssertEqual(choice(), .given(RelayServer(host: "old.example.com", port: 7000), option: false))
        XCTAssertNil(choice().told)
        try write("relay", "off\n")
        XCTAssertEqual(choice(), .given(nil, option: false)); XCTAssertNil(choice().server); XCTAssertNil(choice().told)
        // The settings come before it.
        try write("own-relay", "relay.example.com:7443#\(key)\n")
        XCTAssertEqual(choice().told, "relay.example.com#\(key)")
        XCTAssertEqual(choice().server?.isOwn, true)
        try write("own-relay", "")
        XCTAssertEqual(choice(), .skyhand)
        // Something unreadable is not "a relay without a check".
        try write("own-relay", "https://relay.example.com")
        XCTAssertEqual(choice(), .given(nil, option: false))
        // And --relay before everything.
        XCTAssertEqual(choice("127.0.0.1:7492"), .given(RelayServer(host: "127.0.0.1", port: 7492), option: true))
        XCTAssertEqual(choice("OFF"), .given(nil, option: true))
    }

    func testANewRelayIsLookedAtFirst() async throws {
        let me = DeviceIdentity.generate()
        let closed = await RelayCheck.run(try XCTUnwrap(RelayServer(own: "127.0.0.1:9")), identity: me, timeout: 4)
        XCTAssertEqual(closed, .noAnswer)
        let nowhere = await RelayCheck.run(try XCTUnwrap(RelayServer(own: "no-such-name.invalid")), identity: me, timeout: 4)
        XCTAssertEqual(nowhere, .noAnswer)
        // RELAY_TLS_TEST=port:base64pin, RELAY_PLAIN_TEST=port (scripts/selftest-relay.sh)
        let env = ProcessInfo.processInfo.environment
        guard let tls = env["RELAY_TLS_TEST"]?.split(separator: ":"), tls.count == 2, let plain = env["RELAY_PLAIN_TEST"] else { throw XCTSkip("only with a relay") }
        for (address, expected) in [("127.0.0.1:\(tls[0])#\(tls[1])", nil),
                                    ("127.0.0.1:\(tls[0])#\(Base64URL.encode(Data(repeating: 7, count: 32)))", .notTrusted),
                                    ("127.0.0.1:\(tls[0])", .notTrusted),
                                    ("127.0.0.1:\(plain)#\(tls[1])", .notTrusted)] as [(String, RelayCheck.Problem?)] {
            let got = await RelayCheck.run(try XCTUnwrap(RelayServer(own: address)), identity: me, timeout: 6)
            XCTAssertEqual(got, expected, address)
        }
    }
}
