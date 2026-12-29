import CryptoKit
import Foundation
@testable import RemoteProtocol
import XCTest

final class PairingTests: XCTestCase {
    let host = DeviceIdentity.generate()
    let phone = DeviceIdentity.generate()

    /// Runs one handshake; returns both results (or throws the first failure).
    private func run(client: ClientHandshake, codes: [Data], paired: Set<Data>,
                     hostIdentity: DeviceIdentity? = nil) throws -> (ClientHandshake.Result, HostHandshake.Result) {
        let hs = HostHandshake(identity: hostIdentity ?? host, hostName: "Studio")
        let hello = client.makeHello(clientName: "iPhone", transport: .udp)
        let challenge = try hs.challenge(for: hello, activeCodes: codes)
        let (auth, c) = try client.respond(to: challenge)
        let h = try hs.verify(auth, isPaired: { paired.contains($0) })
        return (c, h)
    }

    func testPairingThenReconnect() throws {
        let code = PairingInvite.newCode()
        let pairing = ClientHandshake(identity: phone, pinnedHostKey: nil, pairingCode: code,
                                      expectedFingerprint: host.fingerprint)
        let (c, h) = try run(client: pairing, codes: [code], paired: [])
        XCTAssertTrue(c.paired)
        XCTAssertEqual(c.hostKey, host.publicKey)
        XCTAssertEqual(h.deviceKey, phone.publicKey)
        XCTAssertEqual(h.usedPairingCode, code)
        XCTAssertEqual(c.keys.udpSessionID, h.keys.udpSessionID)
        // Both sides derived the same secrets.
        let sealed = try c.keys.seal(Data("pw".utf8), purpose: "unlock")
        XCTAssertEqual(try h.keys.open(sealed, purpose: "unlock"), Data("pw".utf8))
        XCTAssertThrowsError(try h.keys.open(sealed, purpose: "other"))
        // Sealed service messages round-trip through the wire format.
        let req = ServiceMessage.insertText(id: "1", text: "สวัสดี", enter: true)
        let framed = try Message.sealed(c.keys.seal(req)).framed()
        var parser = FrameParser()
        parser.append(framed)
        guard case .sealed(let payload)? = try parser.next(),
              case .insertText(_, let back, let enter) = try h.keys.openService(payload) else { return XCTFail("round trip") }
        XCTAssertEqual(back, "สวัสดี")
        XCTAssertTrue(enter)
        XCTAssertThrowsError(try h.keys.openService(Data(payload.reversed())))

        // Later connection: no code, pinned key, device known.
        let again = ClientHandshake(identity: phone, pinnedHostKey: c.hostKey, pairingCode: nil, expectedFingerprint: nil)
        let (c2, h2) = try run(client: again, codes: [], paired: [phone.publicKey])
        XCTAssertFalse(c2.paired)
        XCTAssertNil(h2.usedPairingCode)
        XCTAssertNotEqual(c2.keys.udpSessionID, c.keys.udpSessionID, "fresh keys per connection")
    }

    func testUnpairedDeviceRejected() {
        let stranger = ClientHandshake(identity: DeviceIdentity.generate(), pinnedHostKey: host.publicKey,
                                       pairingCode: nil, expectedFingerprint: nil)
        XCTAssertThrowsError(try run(client: stranger, codes: [], paired: [phone.publicKey])) {
            XCTAssertEqual($0 as? HandshakeError, .notPaired)
        }
    }

    func testWrongPairingCodeRejected() {
        let guess = ClientHandshake(identity: phone, pinnedHostKey: nil, pairingCode: PairingInvite.newCode(),
                                    expectedFingerprint: nil)
        XCTAssertThrowsError(try run(client: guess, codes: [PairingInvite.newCode()], paired: [])) {
            XCTAssertEqual($0 as? HandshakeError, .wrongPairingCode)
        }
    }

    func testImpostorHostDetected() {
        let impostor = DeviceIdentity.generate()
        // Paired device pinned the real host key.
        let c = ClientHandshake(identity: phone, pinnedHostKey: host.publicKey, pairingCode: nil, expectedFingerprint: nil)
        XCTAssertThrowsError(try run(client: c, codes: [], paired: [phone.publicKey], hostIdentity: impostor)) {
            XCTAssertEqual($0 as? HandshakeError, .hostKeyMismatch)
        }
        // Pairing: a host that knows the code but whose key doesn't match the QR fingerprint.
        let code = PairingInvite.newCode()
        let p = ClientHandshake(identity: phone, pinnedHostKey: nil, pairingCode: code, expectedFingerprint: host.fingerprint)
        XCTAssertThrowsError(try run(client: p, codes: [code], paired: [], hostIdentity: impostor)) {
            XCTAssertEqual($0 as? HandshakeError, .hostKeyMismatch)
        }
    }

    func testTamperedChallengeRejected() throws {
        let c = ClientHandshake(identity: phone, pinnedHostKey: host.publicKey, pairingCode: nil, expectedFingerprint: nil)
        let hs = HostHandshake(identity: host, hostName: "Studio")
        var challenge = try hs.challenge(for: c.makeHello(clientName: "iPhone", transport: .udp), activeCodes: [])
        challenge.hostName = "Evil"
        XCTAssertThrowsError(try c.respond(to: challenge)) { XCTAssertEqual($0 as? HandshakeError, .badSignature) }
    }

    func testInviteURLRoundTrip() {
        let invite = PairingInvite(hostName: "Studio Mac", addresses: ["100.101.102.103", "192.168.1.76"],
                                   port: 7420, code: PairingInvite.newCode(), hostFingerprint: host.fingerprint)
        XCTAssertEqual(PairingInvite(url: invite.url), invite)
        XCTAssertEqual(PairingInvite(string: " \(invite.url.absoluteString)\n"), invite)
        XCTAssertNil(PairingInvite(string: "https://example.com"))
        XCTAssertEqual(host.fingerprint.count, 19)
    }
}
