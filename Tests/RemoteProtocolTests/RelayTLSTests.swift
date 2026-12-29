import Foundation
import Network
@testable import RemoteProtocol
import XCTest

/// Needs a relay running with TLS: RELAY_TLS_TEST=port:base64pin (scripts run it; skipped otherwise).
final class RelayTLSTests: XCTestCase {
    func connect(port: UInt16, pin: Data) -> Bool {
        let done = expectation(description: "state")
        var ok = false
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!,
                             using: RelayTLS.tlsParameters(host: "relay.example.com", pins: [pin]))
        c.stateUpdateHandler = { s in
            switch s {
            case .ready: ok = true; c.cancel(); done.fulfill()
            case .failed, .waiting: c.cancel(); done.fulfill()
            default: break
            }
        }
        c.start(queue: .global())
        wait(for: [done], timeout: 10)
        return ok
    }

    func testPinnedKeyConnectsWrongKeyRefused() throws {
        guard let spec = ProcessInfo.processInfo.environment["RELAY_TLS_TEST"],
              let colon = spec.firstIndex(of: ":"), let port = UInt16(spec[..<colon]),
              let pin = Data(base64Encoded: String(spec[spec.index(after: colon)...])) else {
            throw XCTSkip("no RELAY_TLS_TEST")
        }
        XCTAssertTrue(connect(port: port, pin: pin))
        XCTAssertFalse(connect(port: port, pin: Data(repeating: 7, count: 32)))
    }

    /// The build's own relay is never spoken to in plain, not even the first time; a relay the user typed in
    /// (their own, with another key or none) still is until it has shown the pinned key.
    func testBuiltInRelayNeedsTLSFromTheFirstConnection() {
        defer { RelayTLS.pinOverride = nil; RelayTLS.builtInOverride = nil }
        RelayTLS.builtInOverride = ["relay.example.com:7443", "new.example.com"]
        RelayTLS.pinOverride = [Data(repeating: 7, count: 32)]
        XCTAssertTrue(RelayTLS.required("relay.example.com", 7443))
        XCTAssertTrue(RelayTLS.required("Relay.Example.com", 7443))
        XCTAssertTrue(RelayTLS.required("new.example.com", SkyhandRelay.defaultPort))
        XCTAssertFalse(RelayTLS.required("relay.example.com", 7444))
        XCTAssertFalse(RelayTLS.required("mine.example.org", 7443))
        func usesTLS(_ host: String) -> Bool {
            RelayTLS.parameters(host: host, port: 7443).defaultProtocolStack.applicationProtocols.contains { $0 is NWProtocolTLS.Options }
        }
        XCTAssertTrue(usesTLS("relay.example.com"))
        RelayTLS.pinOverride = []   // a build without pins has no key to check
        XCTAssertFalse(RelayTLS.required("relay.example.com", 7443))
        XCTAssertFalse(usesTLS("relay.example.com"))
    }
}
