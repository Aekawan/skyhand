import Foundation
@testable import RemoteProtocol
import CryptoKit
import XCTest

final class UDPTests: XCTestCase {
    private let format = VideoFormat(codec: .hevc, nalLengthSize: 4, parameterSets: [Data([0x40, 1]), Data([0x42, 1, 1])])

    private func frame(_ i: Int, key: Bool, size: Int) -> VideoFrame {
        VideoFrame(captureTimeMicros: UInt64(i), isKeyframe: key,
                   data: Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ i) }))
    }

    private func packets(_ seq: UInt32, _ f: VideoFrame, fec: Int = 10) throws -> [Data] {
        try VideoPacketizer.datagrams(seq: seq, frame: f, format: f.isKeyframe ? format : nil, fecGroupSize: fec)
    }

    private func frames(_ events: [FrameReassembler.Event]) -> [FrameReassembler.Frame] {
        events.compactMap { if case .frame(let f) = $0 { return f } else { return nil } }
    }

    func testDatagramsFitTailscaleMTU() throws {
        for d in try packets(0, frame(0, key: true, size: 50_000)) {
            XCTAssertLessThanOrEqual(d.count, 1200)
        }
    }

    func testRoundTripOutOfOrder() throws {
        let r = FrameReassembler()
        let f0 = frame(0, key: true, size: 20_000), f1 = frame(1, key: false, size: 3000)
        var out: [FrameReassembler.Frame] = []
        // Deliver frame 1 fully before frame 0: must still come out as 0, 1.
        for d in try packets(1, f1) + packets(0, f0).reversed() {
            out += frames(try r.receive(d, now: 0))
        }
        XCTAssertEqual(out.map(\.seq), [0, 1])
        guard out.count == 2 else { return }
        XCTAssertEqual(out[0].frame, f0)
        XCTAssertEqual(out[0].format, format)
        XCTAssertEqual(out[1].frame, f1)
        XCTAssertNil(out[1].format)
    }

    func testFECRepairsOneLossPerGroup() throws {
        let r = FrameReassembler()
        let f = frame(0, key: true, size: 30_000)
        var ds = try packets(0, f)
        let dataCount = try VideoFragment.decode(ds[0]).dataCount
        // Drop the first packet of every group of 10, including the short last data packet's group.
        ds = ds.enumerated().filter { i, _ in !(i < Int(dataCount) && i % 10 == 0) }.map(\.1)
        var out: [FrameReassembler.Frame] = []
        for d in ds { out += frames(try r.receive(d, now: 0)) }
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.frame, f)
        XCTAssertGreaterThan(r.takeWindowStats().recoveredByFEC, 1)
    }

    func testFECRepairsShortLastFragment() throws {
        let r = FrameReassembler()
        let f = frame(0, key: true, size: 5000)   // last data fragment is partial
        var ds = try packets(0, f)
        let dataCount = Int(try VideoFragment.decode(ds[0]).dataCount)
        ds.remove(at: dataCount - 1)
        let out = try ds.flatMap { frames(try r.receive($0, now: 0)) }
        XCTAssertEqual(out.first?.frame, f)
    }

    func testUnrecoverableLossWaitsForKeyframe() throws {
        let r = FrameReassembler(lossTimeout: 0.05)
        var out: [FrameReassembler.Frame] = []
        var lost = 0
        func feed(_ ds: [Data], at t: Double) throws {
            for d in ds {
                for e in try r.receive(d, now: t) {
                    if case .frame(let f) = e { out.append(f) } else { lost += 1 }
                }
            }
            for e in r.poll(now: t) {
                if case .frame(let f) = e { out.append(f) } else { lost += 1 }
            }
        }
        try feed(packets(0, frame(0, key: true, size: 4000)), at: 0)
        var p1 = try packets(1, frame(1, key: false, size: 4000), fec: 0)
        p1.removeFirst()                                              // no FEC → frame 1 is broken
        try feed(p1, at: 0.01)
        try feed(packets(2, frame(2, key: false, size: 2000)), at: 0.02)
        try feed([], at: 0.2)                                          // timeout → loss
        XCTAssertEqual(lost, 1)
        XCTAssertTrue(r.isWaitingForKeyframe)
        try feed(packets(3, frame(3, key: false, size: 2000)), at: 0.21) // P-frame: dropped
        try feed(packets(4, frame(4, key: true, size: 4000)), at: 0.22)  // keyframe: resumes
        try feed(packets(5, frame(5, key: false, size: 2000)), at: 0.23)
        XCTAssertEqual(out.map(\.seq), [0, 4, 5])
        XCTAssertFalse(r.isWaitingForKeyframe)
    }

    func testDropsLeadingDeltaFrames() throws {
        let r = FrameReassembler()
        var out = try packets(7, frame(7, key: false, size: 1000)).flatMap { frames(try r.receive($0, now: 0)) }
        XCTAssertTrue(out.isEmpty)
        out = try packets(8, frame(8, key: true, size: 1000)).flatMap { frames(try r.receive($0, now: 0)) }
        XCTAssertEqual(out.map(\.seq), [8])
    }

    func testControlPacketsRoundTrip() throws {
        let s = SessionID.random()
        XCTAssertEqual(SessionID(hex: s.hex), s)
        let packets: [UDPControlPacket] = [
            .hello(s),
            .input(s, seq: 9, .mouseDown(button: .left, x: 0.5, y: 0.5, clickCount: 1)),
            .feedback(s, UDPFeedback(packetsReceived: 90, packetsExpected: 100, framesLost: 1, rttMicros: 25_000, wantKeyframe: true)),
        ]
        let key = SymmetricKey(size: .bits256)
        for p in packets {
            var data = try p.encoded(macKey: key)
            XCTAssertEqual(try UDPControlPacket.decode(data, macKey: key), p)
            // Wrong key or any flipped bit → rejected.
            XCTAssertThrowsError(try UDPControlPacket.decode(data, macKey: SymmetricKey(size: .bits256)))
            data[3] ^= 1
            XCTAssertThrowsError(try UDPControlPacket.decode(data, macKey: key))
        }
        XCTAssertEqual(UDPFeedback(packetsReceived: 90, packetsExpected: 100, framesLost: 0, rttMicros: 0, wantKeyframe: false).lossRate, 0.1, accuracy: 1e-9)
    }

    func testSequenceWraparound() {
        XCTAssertTrue(seqLess(UInt32.max, 0))
        XCTAssertFalse(seqLess(0, UInt32.max))
    }
}
