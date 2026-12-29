import XCTest
@testable import RemoteProtocol

final class ICloudPairingTests: XCTestCase {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("icloud-\(UUID().uuidString)")
    }

    private func record(_ host: DeviceIdentity, rev: Int = 1, devices: [String] = []) -> ICloudMacRecord {
        ICloudMacRecord(rev: rev, name: "Studio", hostKey: host.publicKey, addresses: ["192.168.1.5"], port: 7420,
                        code: PairingInvite.newCode(), devices: devices)
    }

    func testRecordRoundTripAndInvite() throws {
        let host = DeviceIdentity.generate()
        let pairing = ICloudPairing(store: ICloudFolderStore(directory: folder()))
        let r = record(host, devices: ["AAAA-BBBB-CCCC-DDDD"])
        try pairing.publish(r)
        let read = try XCTUnwrap(try pairing.macRecord(id: r.id))
        XCTAssertTrue(read.sameContent(as: r))
        XCTAssertEqual(read.rev, 1)
        let invite = try XCTUnwrap(read.invite)
        XCTAssertEqual(invite.hostFingerprint, host.fingerprint)
        XCTAssertEqual(invite.code, r.codeData)
        XCTAssertEqual(read.id, SkyhandRelay.hostID(publicKey: host.publicKey))
        try pairing.removeMacRecord(id: r.id)
        XCTAssertNil(try pairing.macRecord(id: r.id))
    }

    /// An entry whose id is not its key's id (or that sits under another Mac's name) is not offered.
    func testEntriesThatDoNotCheckOutAreSkipped() throws {
        let dir = folder()
        let store = ICloudFolderStore(directory: dir)
        let pairing = ICloudPairing(store: store)
        var forged = record(DeviceIdentity.generate())
        forged.id = SkyhandRelay.hostID(publicKey: DeviceIdentity.generate().publicKey)
        XCTAssertFalse(forged.isValid)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        try store.write(account: "mac.\(forged.id)", data: try e.encode(forged))
        let good = record(DeviceIdentity.generate())
        try store.write(account: "mac.someone-else", data: try e.encode(good))   // right content, wrong name
        try store.write(account: "mac.garbage", data: Data("not json".utf8))
        XCTAssertEqual(try pairing.macRecords().count, 0)
        try pairing.publish(good)
        XCTAssertEqual(try pairing.macRecords().map(\.id), [good.id])
    }

    func testSameContentIgnoresRevisionAndDate() {
        let host = DeviceIdentity.generate()
        var a = record(host)
        var b = a
        b.rev = 9
        b.updated = Date(timeIntervalSince1970: 0)
        XCTAssertTrue(a.sameContent(as: b))
        a.devices = ["AAAA"]
        XCTAssertFalse(a.sameContent(as: b))
    }

    func testLeftNotesBelongToOneMac() throws {
        let pairing = ICloudPairing(store: ICloudFolderStore(directory: folder()))
        try pairing.leave(ICloudLeftNote(hostID: "aa", device: "1111-2222", name: "iPhone"))
        try pairing.leave(ICloudLeftNote(hostID: "bb", device: "1111-2222", name: "iPhone"))
        XCTAssertEqual(try pairing.leftNotes(hostID: "aa").map(\.device), ["1111-2222"])
        try pairing.clearLeft(hostID: "aa", device: "1111-2222")
        XCTAssertEqual(try pairing.leftNotes(hostID: "aa").count, 0)
        XCTAssertEqual(try pairing.leftNotes(hostID: "bb").count, 1)
        XCTAssertEqual(try pairing.macRecords().count, 0)   // notes are never read as Mac entries
    }

    /// The code in the entry pairs with the ordinary handshake, and the approval hint (not part of the
    /// transcript) changes nothing about it.
    func testEntryCodePairsWithTheOrdinaryHandshake() throws {
        let host = DeviceIdentity.generate(), phone = DeviceIdentity.generate()
        let r = record(host)
        let invite = try XCTUnwrap(r.invite)
        let client = ClientHandshake(identity: phone, pinnedHostKey: nil, pairingCode: invite.code,
                                     expectedFingerprint: invite.hostFingerprint)
        let hello = client.makeHello(clientName: "iPhone", transport: .udp)
        let server = HostHandshake(identity: host, hostName: "Studio")
        var challenge = try server.challenge(for: hello, activeCodes: [invite.code])
        challenge.needsApproval = true
        let wire = try JSONDecoder().decode(Challenge.self, from: JSONEncoder().encode(challenge))
        XCTAssertEqual(wire.needsApproval, true)
        let (auth, result) = try client.respond(to: wire)
        XCTAssertTrue(result.paired)
        let verified = try server.verify(auth) { _ in false }
        XCTAssertEqual(verified.usedPairingCode, invite.code)
        XCTAssertEqual(verified.deviceKey, phone.publicKey)
        // A challenge from a host that has never heard of the field still decodes.
        let old = try JSONDecoder().decode(Challenge.self, from: JSONEncoder().encode(try server.challenge(for: hello, activeCodes: [invite.code])))
        XCTAssertNil(old.needsApproval)
    }

    /// Another Mac that somehow got hold of the code can't stand in: the fingerprint in the entry pins the key.
    func testAnotherHostWithTheCodeIsRefused() throws {
        let host = DeviceIdentity.generate(), impostor = DeviceIdentity.generate(), phone = DeviceIdentity.generate()
        let invite = try XCTUnwrap(record(host).invite)
        let client = ClientHandshake(identity: phone, pinnedHostKey: nil, pairingCode: invite.code,
                                     expectedFingerprint: invite.hostFingerprint)
        let hello = client.makeHello(clientName: "iPhone", transport: .udp)
        let challenge = try HostHandshake(identity: impostor, hostName: "Studio").challenge(for: hello, activeCodes: [invite.code])
        XCTAssertThrowsError(try client.respond(to: challenge)) { XCTAssertEqual($0 as? HandshakeError, .hostKeyMismatch) }
    }
}
