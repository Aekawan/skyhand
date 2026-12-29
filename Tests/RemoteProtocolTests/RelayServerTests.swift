import Foundation
import Network
@testable import RemoteProtocol
import XCTest

/// A person's own relay: how its address is written, and that it is never spoken to in plain.
final class RelayServerTests: XCTestCase {
    private let key = Data((0..<32).map { UInt8(truncatingIfNeeded: $0 * 37 + 200) })

    func testAddressesAreReadAndWrittenBack() throws {
        for (typed, host, port, text) in [
            ("relay.example.com", "relay.example.com", 7443, "relay.example.com"),
            ("  Relay.Example.com:443\n", "relay.example.com", 443, "relay.example.com:443"),
            ("203.0.113.7:7443", "203.0.113.7", 7443, "203.0.113.7"),
            ("[2001:DB8::7]:8443", "2001:db8::7", 8443, "[2001:db8::7]:8443"),
            ("mac-mini", "mac-mini", 7443, "mac-mini"),
        ] as [(String, String, UInt16, String)] {
            let s = try XCTUnwrap(RelayServer(own: typed), typed)
            XCTAssertEqual(s.host, host); XCTAssertEqual(s.port, port); XCTAssertEqual(s.text, text)
            XCTAssertEqual(s.trust, .certificate); XCTAssertTrue(s.isOwn)
            XCTAssertEqual(RelayServer(own: s.text), s)
        }
        // The key as the relay prints it, and as openssl does.
        for k in [Base64URL.encode(key), key.base64EncodedString()] {
            let s = try XCTUnwrap(RelayServer(own: "relay.example.com:7443#\(k)"))
            XCTAssertEqual(s.trust, .key(key))
            XCTAssertEqual(s.text, "relay.example.com#\(Base64URL.encode(key))")
            XCTAssertEqual(RelayServer(own: s.text), s)
        }
        XCTAssertEqual(RelayServer(own: "relay.example.com#\(Base64URL.encode(key))")?.fingerprint, "C8ED-1237-5C81-A6CB")
    }

    func testWhatIsNoAddressIsRefused() {
        for bad in ["", " ", "https://relay.example.com", "relay.example.com/x", "relay example.com", "relay.example.com:", "relay.example.com:0",
                    "relay.example.com:99999", "relay.example.com:+443", "a..b", "-a.com", "a-.com", "ไทย.example", "relay.example.com\nx", "2001:db8::7", "[nope]:1",
                    "relay.example.com#", "relay.example.com#abc", "relay.example.com#\(Base64URL.encode(key))x", "#\(Base64URL.encode(key))",
                    String(repeating: "a", count: 64) + ".com", String(repeating: "a.", count: 160) + "com"] {
            XCTAssertNil(RelayServer(own: bad), bad)
        }
    }

    /// Never plain, not even the first time, also in a build without pins.
    func testOwnRelayIsAlwaysSecured() throws {
        defer { RelayTLS.pinOverride = nil }
        func usesTLS(_ s: RelayServer) -> Bool {
            RelayTLS.parameters(s).defaultProtocolStack.applicationProtocols.contains { $0 is NWProtocolTLS.Options }
        }
        for pins in [[], [Data(repeating: 7, count: 32)]] {
            RelayTLS.pinOverride = pins
            XCTAssertTrue(usesTLS(try XCTUnwrap(RelayServer(own: "mine.example.org"))))
            XCTAssertTrue(usesTLS(try XCTUnwrap(RelayServer(own: "mine.example.org#\(Base64URL.encode(key))"))))
            XCTAssertFalse(usesTLS(RelayServer(host: "mine.example.org", port: 7443)))   // --relay, as before
        }
    }

    func testPairingCodeCarriesIt() throws {
        let own = try XCTUnwrap(RelayServer(own: "relay.example.com:8443#\(Base64URL.encode(key))"))
        var invite = PairingInvite(hostName: "Studio Mac", addresses: ["192.168.1.76"], port: 7420, code: PairingInvite.newCode(), hostFingerprint: "ABCD")
        let usual = invite.url.absoluteString
        XCTAssertFalse(usual.contains("&r="))   // nothing new for a Mac on Skyhand's relay
        invite.relay = own
        XCTAssertEqual(PairingInvite(url: invite.url), invite)
        XCTAssertEqual(PairingInvite(string: usual + "&r=not%20an%20address")?.relay, nil)
        XCTAssertNotNil(PairingInvite(string: usual + "&r=not%20an%20address"))
    }

    func testICloudEntryCarriesItAndOldOnesAreStillRead() throws {
        let own = try XCTUnwrap(RelayServer(own: "relay.example.com"))
        let mac = DeviceIdentity.generate().publicKey
        let r = ICloudMacRecord(rev: 3, name: "Mac", hostKey: mac, addresses: ["10.0.0.2"], port: 7420, code: PairingInvite.newCode(), devices: [], relay: own.text)
        let back = try JSONDecoder().decode(ICloudMacRecord.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back.invite?.relay, own)
        var usual = r; usual.relay = nil
        XCTAssertFalse(usual.sameContent(as: r))
        var back2 = r; back2.relay = ""   // back on Skyhand's
        XCTAssertTrue(back2.isValid); XCTAssertNil(try XCTUnwrap(back2.invite).relay)
        let old = try JSONEncoder().encode(usual)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("relay"))
        XCTAssertNil(try JSONDecoder().decode(ICloudMacRecord.self, from: old).invite?.relay)
    }
}
