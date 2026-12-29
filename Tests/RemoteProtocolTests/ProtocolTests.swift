import Foundation
import RemoteMedia
@testable import RemoteProtocol
import XCTest

final class ProtocolTests: XCTestCase {
    private let samples: [Message] = [
        .hello(Hello(clientName: "test", transport: .udp, deviceKey: "k", ephemeralKey: "e", nonce: "n", pairingCodeID: "id")),
        .challenge(Challenge(hostName: "Mac", hostKey: "h", ephemeralKey: "e", nonce: "n", signature: "s", pairingProof: nil)),
        .auth(AuthResponse(signature: "s", pairingProof: "p")),
        .streamConfig(StreamConfig(width: 3024, height: 1964, pointWidth: 1512, pointHeight: 982, fps: 60, codec: .hevc)),
        .videoFormat(VideoFormat(codec: .hevc, nalLengthSize: 4,
                                 parameterSets: [Data([0x40, 0x01]), Data([0x42, 0x01, 0x01]), Data([0x44, 0x01])])),
        .videoFrame(VideoFrame(captureTimeMicros: 123_456_789, isKeyframe: true, data: Data(repeating: 0xAB, count: 5000))),
        .input(.mouseMove(x: 0.25, y: 0.75)),
        .input(.mouseDown(button: .right, x: 0.1, y: 0.2, clickCount: 2)),
        .input(.scroll(dx: -3, dy: 12)),
        .input(.key(keyCode: 0x24, down: true, modifiers: [.command, .shift])),
        .input(.text("สวัสดี 👋")),
        .requestKeyframe,
        .selectDisplay(2),
        .clipboard("สวัสดี clipboard"),
        .hostStatus(HostStatus(batteryPercent: 80, charging: true, onACPower: true, diskFreeBytes: 7_000_000_000,
                               diskTotalBytes: 500_000_000_000, uptimeSeconds: 3600, macOSVersion: "27.2",
                               screenLocked: false, keepingAwake: true)),
        .power(.lockScreen),
        .notification(HostNotification(id: "n1", title: "Claude Code", body: "เสร็จแล้ว", source: "claude",
                                       date: Date(timeIntervalSince1970: 1_800_000_000))),
        .requestApps(AppListRequest(includeInstalled: true)),
        .appList(AppList(running: [RunningAppInfo(pid: 42, name: "Safari", bundleID: "com.apple.Safari", isActive: true,
                                                  isHidden: false, windows: [WindowInfo(index: 0, title: "Apple", minimized: false)],
                                                  icon: Data([1, 2, 3]))],
                         installed: [InstalledAppInfo(name: "Notes", path: "/System/Applications/Notes.app", bundleID: nil, icon: nil)],
                         canListWindows: true)),
        .appAction(.focusWindow(pid: 42, index: 0, title: "Apple")),
        .appAction(.launch(path: "/System/Applications/Notes.app")),
        .streamConfig(StreamConfig(width: 2, height: 2, pointWidth: 1, pointHeight: 1, fps: 60, codec: .h264,
                                   displays: [DisplayInfo(index: 0, name: "Built-in", width: 1512, height: 982, isMain: true)],
                                   displayIndex: 0)),
        .ping(42), .pong(.max),
        .error("unauthorized"),
    ]

    func testRoundTrip() throws {
        for message in samples {
            var parser = FrameParser()
            parser.append(try message.framed())
            XCTAssertEqual(try parser.next(), message)
            XCTAssertNil(try parser.next())
        }
    }

    func testParserHandlesArbitrarySplits() throws {
        let stream = try samples.reduce(into: Data()) { $0.append(try $1.framed()) }
        for chunkSize in [1, 3, 7, 64, 4096] {
            var parser = FrameParser()
            var out: [Message] = []
            var i = 0
            while i < stream.count {
                parser.append(stream.subdata(in: i..<min(i + chunkSize, stream.count)))
                while let m = try parser.next() { out.append(m) }
                i += chunkSize
            }
            XCTAssertEqual(out, samples, "chunk size \(chunkSize)")
        }
    }

    func testRejectsOversizedPayload() {
        var parser = FrameParser()
        parser.append(Data([0x04, 0xFF, 0xFF, 0xFF, 0xFF]))
        XCTAssertThrowsError(try parser.next())
    }

    func testRejectsUnknownType() {
        var parser = FrameParser()
        parser.append(Data([0x99, 0, 0, 0, 0]))
        XCTAssertThrowsError(try parser.next())
    }

    func testAnnexBConversion() throws {
        let avcc = Data([0, 0, 0, 2, 0xAA, 0xBB, 0, 0, 0, 1, 0xCC])
        let annexB = try MediaUtils.annexB(frame: avcc, nalLengthSize: 4)
        XCTAssertEqual(annexB, Data([0, 0, 0, 1, 0xAA, 0xBB, 0, 0, 0, 1, 0xCC]))
        XCTAssertThrowsError(try MediaUtils.annexB(frame: Data([0, 0, 0, 9, 1]), nalLengthSize: 4))
    }
}

import AVFoundation
import RemoteMedia

final class AudioCodecTests: XCTestCase {
    func testAACRoundTrip() throws {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let enc = AACEncoder()
        var packets: [Data] = []
        // 0.5 s of a 440 Hz tone, in the 1024-frame chunks ScreenCaptureKit tends to deliver.
        for chunk in 0..<24 {
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024)!
            buf.frameLength = 1024
            for c in 0..<2 {
                for i in 0..<1024 {
                    buf.floatChannelData![c][i] = 0.3 * sin(Float(chunk * 1024 + i) * 2 * .pi * 440 / 48_000)
                }
            }
            packets += enc.encode(buf)
        }
        XCTAssertGreaterThan(packets.count, 15)
        let format = try XCTUnwrap(enc.format)
        let wire = try Message.decode(type: MessageType.audio.rawValue, payload: Message.audio(.format(format)).encodePayload())
        guard case .audio(.format(let back)) = wire else { return XCTFail("format did not survive the wire") }
        let dec = try XCTUnwrap(AACDecoder(back))
        var frames = 0, peak: Float = 0
        for p in packets {
            guard let pcm = dec.decode(p) else { continue }
            frames += Int(pcm.frameLength)
            for i in 0..<Int(pcm.frameLength) { peak = max(peak, abs(pcm.floatChannelData![0][i])) }
        }
        XCTAssertGreaterThan(frames, 10 * 1024)
        XCTAssertGreaterThan(peak, 0.2)   // the tone came back
        // Average packet well under 96 kbps worth (96000/8/46.9 ≈ 256 bytes).
        XCTAssertLessThan(packets.map(\.count).reduce(0, +) / packets.count, 400)
    }
}

final class ClipItemTests: XCTestCase {
    func testSafeNames() {
        XCTAssertEqual(ClipItem.safeName("../../etc/passwd", fallback: "x"), "-..-etc-passwd")
        XCTAssertEqual(ClipItem.safeName("  .hidden ", fallback: "x"), "hidden")
        XCTAssertEqual(ClipItem.safeName(nil, fallback: "Image.png"), "Image.png")
        XCTAssertEqual(ClipItem.safeName("Report: Q4.pdf", fallback: "x"), "Report- Q4.pdf")
    }

    func testClipboardItemsSurviveSealing() throws {
        let items = [ClipItem(name: "a.pdf", type: "com.adobe.pdf", data: Data(repeating: 7, count: 300_000)),
                     ClipItem(name: nil, type: "public.png", data: Data([1, 2, 3]))]
        let data = try JSONEncoder().encode(ServiceMessage.clipboardItems(items))
        guard case .clipboardItems(let back) = try JSONDecoder().decode(ServiceMessage.self, from: data) else {
            return XCTFail("wrong case")
        }
        XCTAssertEqual(back, items)
    }
}

final class NATProbeTests: XCTestCase {
    func testParsesXorMappedAddress() throws {
        let txid = Data((1...12).map { UInt8($0) })
        // 203.0.113.42:54404 (documentation range), XOR-ed with the magic cookie.
        let port = UInt16(54404) ^ 0x2112
        let ip: [UInt8] = [203, 0, 113, 42], magic: [UInt8] = [0x21, 0x12, 0xA4, 0x42]
        var d = Data([0x01, 0x01, 0x00, 0x0C, 0x21, 0x12, 0xA4, 0x42]) + txid
        d += Data([0x00, 0x20, 0x00, 0x08, 0x00, 0x01, UInt8(port >> 8), UInt8(port & 0xFF)])
        d += Data((0..<4).map { ip[$0] ^ magic[$0] })
        let (t, address, p) = try XCTUnwrap(NATProbe.parse(d))
        XCTAssertEqual(t, txid)
        XCTAssertEqual(address, "203.0.113.42")
        XCTAssertEqual(p, 54404)
        XCTAssertEqual(NATProbe.request(txid).count, 20)
    }

    func testKinds() {
        func r(_ a: (String, UInt16), _ b: (String, UInt16)) -> NATProbe.Result {
            NATProbe.Result(localPort: 7420, mappings: [.init(server: "a", address: a.0, port: a.1),
                                                        .init(server: "b", address: b.0, port: b.1)])
        }
        XCTAssertEqual(r(("1.2.3.4", 7420), ("1.2.3.4", 7420)).kind, .easy)
        XCTAssertTrue(r(("1.2.3.4", 7420), ("1.2.3.4", 7420)).preservesPort)
        XCTAssertEqual(r(("1.2.3.4", 1000), ("1.2.3.4", 2000)).kind, .hardPort)
        XCTAssertEqual(r(("1.2.3.4", 1000), ("1.2.3.5", 1000)).kind, .hardAddress)
        // AIS (464XLAT): one answer over NAT64 IPv4, one over native IPv6. Not "hard": nothing to compare.
        XCTAssertEqual(r(("198.51.100.7", 60842), ("2001:db8::1", 60842)).kind, .unknown)
    }
}
