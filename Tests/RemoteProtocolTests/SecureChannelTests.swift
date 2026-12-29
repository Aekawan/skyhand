import CryptoKit
import Foundation
@testable import RemoteProtocol
import XCTest

final class SecureChannelTests: XCTestCase {
    /// Keys from a real handshake, as each side sees them.
    private func sides() throws -> (host: ChannelKeys, client: ChannelKeys) {
        let host = DeviceIdentity.generate(), phone = DeviceIdentity.generate()
        let hs = HostHandshake(identity: host, hostName: "Studio")
        let client = ClientHandshake(identity: phone, pinnedHostKey: host.publicKey, pairingCode: nil, expectedFingerprint: nil)
        let challenge = try hs.challenge(for: client.makeHello(clientName: "iPhone", transport: .udp), activeCodes: [])
        let (auth, c) = try client.respond(to: challenge)
        let h = try hs.verify(auth, isPaired: { _ in true })
        return (h.keys.channel(isHost: true), c.keys.channel(isHost: false))
    }

    func testStreamRoundTripBothDirections() throws {
        let (h, c) = try sides()
        var hostOut = StreamCipher(key: h.tcpSend), clientIn = StreamCipher(key: c.tcpReceive)
        var clientOut = StreamCipher(key: c.tcpSend), hostIn = StreamCipher(key: h.tcpReceive)
        for i in 0..<5 {
            let m = Data("frame \(i)".utf8)
            XCTAssertEqual(try clientIn.open(try hostOut.seal(m)), m)
            XCTAssertEqual(try hostIn.open(try clientOut.seal(m)), m)
        }
    }

    func testStreamRejectsReplayReorderReflectionAndTampering() throws {
        let (h, c) = try sides()
        var out = StreamCipher(key: h.tcpSend)
        let a = try out.seal(Data("a".utf8)), b = try out.seal(Data("b".utf8))
        var reorder = StreamCipher(key: c.tcpReceive)
        XCTAssertThrowsError(try reorder.open(b))                 // skipped / reordered
        var replay = StreamCipher(key: c.tcpReceive)
        _ = try replay.open(a)
        XCTAssertThrowsError(try replay.open(a))                  // replayed
        var reflect = StreamCipher(key: h.tcpReceive)
        XCTAssertThrowsError(try reflect.open(a))                 // sent back to its sender
        var tamper = StreamCipher(key: c.tcpReceive)
        var bad = a; bad[0] ^= 1
        XCTAssertThrowsError(try tamper.open(bad))
    }

    func testDatagramsRejectReplaysAndForgeries() throws {
        let (h, c) = try sides()
        let sealer = DatagramSealer(key: c.udpSend), opener = DatagramOpener(key: h.udpReceive)
        let packets = (0..<10).map { sealer.seal(Data("p\($0)".utf8))! }
        XCTAssertEqual(opener.open(packets[3]), Data("p3".utf8))
        XCTAssertEqual(opener.open(packets[1]), Data("p1".utf8))   // late but new: fine
        XCTAssertNil(opener.open(packets[3]))                        // replay
        var forged = packets[5]; forged[forged.count - 1] ^= 1
        XCTAssertNil(opener.open(forged))
        XCTAssertEqual(opener.open(packets[5]), Data("p5".utf8))   // forgery didn't burn the counter
        XCTAssertNil(DatagramOpener(key: c.udpReceive).open(packets[0])) // wrong direction
    }

    func testReplayWindowDropsVeryOldCounters() {
        var w = ReplayWindow()
        w.accept(10_000)
        XCTAssertFalse(w.mayAccept(10_000 - ReplayWindow.size))
        XCTAssertTrue(w.mayAccept(10_000 - ReplayWindow.size + 1))
        XCTAssertFalse(w.mayAccept(10_000))
        w.accept(10_005)
        XCTAssertTrue(w.mayAccept(10_003))
        XCTAssertFalse(w.mayAccept(10_005))
    }
}

final class KeyRatchetTests: XCTestCase {
    func testTCPKeysStepTogetherAndOldKeyIsGone() throws {
        let key = SymmetricKey(size: .bits256)
        let start = KeyRatchet.tcpEpoch - 3
        var a = StreamCipher(key: key, counter: start), b = StreamCipher(key: key, counter: start)
        var sealedAfterStep = Data()
        for i in 0..<8 {
            let s = try a.seal(Data("frame \(i)".utf8))
            XCTAssertEqual(try b.open(s), Data("frame \(i)".utf8))
            if i == 5 { sealedAfterStep = s }
        }
        // The epoch-0 key cannot read a frame from the next epoch.
        XCTAssertThrowsError(try { var c = StreamCipher(key: key, counter: 0); _ = try c.open(sealedAfterStep) }())
    }

    func testDatagramsAcrossAnEpochIncludingLateOnes() {
        let key = SymmetricKey(size: .bits256)
        let sealer = DatagramSealer(key: key, counter: KeyRatchet.udpEpoch - 4)
        let opener = DatagramOpener(key: key)
        let packets = (0..<8).map { sealer.seal(Data([UInt8($0)]))! }
        // New epoch first, then a late one from the old epoch, then the rest.
        XCTAssertEqual(opener.open(packets[5]), Data([5]))
        XCTAssertEqual(opener.open(packets[1]), Data([1]))
        for i in [0, 2, 3, 4, 6, 7] { XCTAssertEqual(opener.open(packets[i]), Data([UInt8(i)])) }
        XCTAssertNil(opener.open(packets[6]))   // replay
    }

    func testForgedFutureEpochDoesNotMoveTheReceiver() {
        let key = SymmetricKey(size: .bits256)
        let opener = DatagramOpener(key: key)
        var forged = Data()
        var n = (KeyRatchet.udpEpoch * 2).bigEndian
        withUnsafeBytes(of: &n) { forged.append(contentsOf: $0) }
        forged.append(Data(repeating: 7, count: 40))
        XCTAssertNil(opener.open(forged))
        let sealer = DatagramSealer(key: key)
        XCTAssertEqual(opener.open(sealer.seal(Data([9]))!), Data([9]))   // epoch 0 still works
    }
}

