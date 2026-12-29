import CryptoKit
import Foundation

// UDP media path. The TCP connection still does the handshake (hello/token → streamConfig),
// and hands the client a random session ID. Every client→host UDP packet carries that ID,
// so only the authenticated client can bind the video path or inject input.
//
// Host → client:  videoFragment
// Client → host:  hello (binds the client's UDP endpoint), input, feedback

public enum UDPConstants {
    /// Tailscale's MTU is 1280; IPv6 (40) + UDP (8) headers leave 1232. Stay below that.
    public static let fragmentPayload = 1150
    public static let fragmentHeaderLength = 23
    public static let sessionIDLength = 16
    public static let defaultFECGroupSize = 10
}

public enum UDPPacketType: UInt8, Sendable {
    case videoFragment = 1
    case hello = 2
    case input = 3
    case feedback = 4
}

public enum Transport: String, Codable, Sendable {
    case tcp, udp
    /// Skyhand VPN: this connection carries the phone's IP packets (no screen). Runs beside a screen session.
    case tunnel
    /// The iPhone's home screen (MacLink.swift): the Mac's state and a few orders, no screen. Runs beside a screen session.
    case control
}

/// Wrapping comparison for 32-bit sequence numbers.
@inline(__always) public func seqLess(_ a: UInt32, _ b: UInt32) -> Bool {
    Int32(bitPattern: a &- b) < 0
}

public struct SessionID: Hashable, Sendable, CustomStringConvertible {
    public let bytes: Data

    public init?(bytes: Data) {
        guard bytes.count == UDPConstants.sessionIDLength else { return nil }
        self.bytes = Data(bytes)
    }

    /// 128 bits from the system CSPRNG.
    public static func random() -> SessionID {
        var g = SystemRandomNumberGenerator()
        return SessionID(bytes: Data((0..<UDPConstants.sessionIDLength).map { _ in UInt8.random(in: 0...255, using: &g) }))!
    }

    public var hex: String { bytes.map { String(format: "%02x", $0) }.joined() }

    public init?(hex: String) {
        guard hex.count == UDPConstants.sessionIDLength * 2 else { return nil }
        var out = Data()
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        self.init(bytes: out)
    }

    public var description: String { String(hex.prefix(8)) + "…" }
}

// MARK: - Video fragments

public struct VideoFragment: Equatable, Sendable {
    public static let flagKeyframe: UInt8 = 1 << 0
    public static let flagHasFormat: UInt8 = 1 << 1

    public var frameSeq: UInt32
    /// Length of the reassembled blob ([u16 len][format] if hasFormat, then the access unit).
    public var blobLength: UInt32
    public var captureTimeMicros: UInt64
    public var flags: UInt8
    /// Data fragments per XOR parity fragment; 0 = no FEC.
    public var fecGroupSize: UInt8
    public var dataCount: UInt16
    /// 0..<dataCount = data, dataCount... = parity for group (index - dataCount).
    public var index: UInt16
    public var payload: Data

    public var parityCount: Int {
        fecGroupSize == 0 ? 0 : (Int(dataCount) + Int(fecGroupSize) - 1) / Int(fecGroupSize)
    }
    public var totalCount: Int { Int(dataCount) + parityCount }

    public func encoded() -> Data {
        var w = ByteWriter(capacity: UDPConstants.fragmentHeaderLength + payload.count)
        w.u8(UDPPacketType.videoFragment.rawValue)
        w.u32(frameSeq)
        w.u32(blobLength)
        w.u64(captureTimeMicros)
        w.u8(flags)
        w.u8(fecGroupSize)
        w.u16(dataCount)
        w.u16(index)
        w.bytes(payload)
        return w.data
    }

    public static func decode(_ data: Data) throws -> VideoFragment {
        var r = ByteReader(data)
        guard try r.u8() == UDPPacketType.videoFragment.rawValue else { throw ProtocolError.invalid("not a video fragment") }
        let f = VideoFragment(frameSeq: try r.u32(), blobLength: try r.u32(), captureTimeMicros: try r.u64(),
                              flags: try r.u8(), fecGroupSize: try r.u8(), dataCount: try r.u16(),
                              index: try r.u16(), payload: r.rest())
        guard f.dataCount > 0, Int(f.index) < f.totalCount,
              Int(f.blobLength) <= Int(f.dataCount) * UDPConstants.fragmentPayload,
              f.payload.count <= UDPConstants.fragmentPayload
        else { throw ProtocolError.invalid("bad fragment header") }
        return f
    }
}

public enum VideoPacketizer {
    /// Splits one encoded frame (plus its parameter sets on keyframes) into datagrams,
    /// adding one XOR parity fragment per `fecGroupSize` data fragments.
    public static func datagrams(seq: UInt32, frame: VideoFrame, format: VideoFormat?, fecGroupSize: Int) throws -> [Data] {
        var blob = Data()
        var flags: UInt8 = frame.isKeyframe ? VideoFragment.flagKeyframe : 0
        if let format {
            let f = try Message.videoFormat(format).encodePayload()
            var w = ByteWriter()
            w.u16(UInt16(f.count))
            blob.append(w.data)
            blob.append(f)
            flags |= VideoFragment.flagHasFormat
        }
        blob.append(frame.data)

        let size = UDPConstants.fragmentPayload
        let dataCount = max(1, (blob.count + size - 1) / size)
        guard dataCount <= Int(UInt16.max) / 2 else { throw ProtocolError.payloadTooLarge(blob.count) }
        let group = min(max(0, fecGroupSize), 255)

        var template = VideoFragment(frameSeq: seq, blobLength: UInt32(blob.count), captureTimeMicros: frame.captureTimeMicros,
                                     flags: flags, fecGroupSize: UInt8(group), dataCount: UInt16(dataCount),
                                     index: 0, payload: Data())
        var out: [Data] = []
        out.reserveCapacity(template.totalCount)
        var slices: [Data] = []
        slices.reserveCapacity(dataCount)
        for i in 0..<dataCount {
            let start = blob.startIndex + i * size
            let slice = blob.subdata(in: start..<min(start + size, blob.endIndex))
            slices.append(slice)
            template.index = UInt16(i)
            template.payload = slice
            out.append(template.encoded())
        }
        if group > 0 {
            for g in 0..<template.parityCount {
                // Parity only needs to be as long as the longest fragment in its group
                // (saves bandwidth on small frames, where the only fragment is short).
                let members = (g * group)..<min((g + 1) * group, dataCount)
                var parity = [UInt8](repeating: 0, count: members.map { slices[$0].count }.max() ?? 0)
                for i in members {
                    xor(into: &parity, slices[i])
                }
                template.index = UInt16(dataCount + g)
                template.payload = Data(parity)
                out.append(template.encoded())
            }
        }
        return out
    }
}

@inline(__always) func xor(into acc: inout [UInt8], _ d: Data) {
    d.withUnsafeBytes { raw in
        let p = raw.bindMemory(to: UInt8.self)
        for i in 0..<min(p.count, acc.count) { acc[i] ^= p[i] }
    }
}

// MARK: - Reassembly

/// Rebuilds frames from fragments (repairing one loss per FEC group), releases them strictly in order,
/// and declares a loss when the next frame doesn't complete within `lossTimeout`.
/// After a loss it drops everything until a keyframe arrives (the decoder can't use frames that
/// reference missing data) — the caller should ask the host for one whenever `isWaitingForKeyframe`.
public final class FrameReassembler {
    public struct Frame: Sendable {
        public let seq: UInt32
        public let frame: VideoFrame
        public let format: VideoFormat?
    }

    public enum Event: Sendable {
        case frame(Frame)
        case lost(UInt32)
    }

    public struct WindowStats: Sendable, Equatable {
        public var packetsReceived = 0
        public var packetsExpected = 0
        public var recoveredByFEC = 0
        public var framesLost = 0
        public init() {}
    }

    private final class Partial {
        let header: VideoFragment
        var fragments: [Data?]
        var dataReceived = 0
        let firstSeen: Double
        init(_ h: VideoFragment, now: Double) {
            header = h
            fragments = Array(repeating: nil, count: h.totalCount)
            firstSeen = now
        }
    }

    public var lossTimeout: Double
    public private(set) var isWaitingForKeyframe = true
    private var partials: [UInt32: Partial] = [:]
    private var completed: [UInt32: Frame] = [:]
    private var nextSeq: UInt32?
    private var stallSince: Double?
    private var window = WindowStats()

    public init(lossTimeout: Double = 0.06) {
        self.lossTimeout = lossTimeout
    }

    public func takeWindowStats() -> WindowStats {
        defer { window = WindowStats() }
        return window
    }

    public func receive(_ datagram: Data, now: Double) throws -> [Event] {
        let frag = try VideoFragment.decode(datagram)
        window.packetsReceived += 1
        let seq = frag.frameSeq
        if let n = nextSeq, seqLess(seq, n) { return [] }    // late / already released
        if completed[seq] != nil { return [] }               // spare parity after completion

        let partial: Partial
        if let p = partials[seq] {
            guard p.header.dataCount == frag.dataCount, p.header.fecGroupSize == frag.fecGroupSize else { return [] }
            partial = p
        } else {
            partial = Partial(frag, now: now)
            partials[seq] = partial
            window.packetsExpected += frag.totalCount
        }
        let i = Int(frag.index)
        if partial.fragments[i] == nil {
            partial.fragments[i] = frag.payload
            if i < Int(frag.dataCount) { partial.dataReceived += 1 }
        }
        if let frame = tryComplete(partial) {
            partials[seq] = nil
            completed[seq] = frame
        }
        return drain(now: now)
    }

    /// Call periodically (~every 10 ms) to detect losses when no more packets arrive.
    public func poll(now: Double) -> [Event] {
        var events: [Event] = []
        if !isWaitingForKeyframe, let since = stallSince, now - since > lossTimeout {
            window.framesLost += 1
            isWaitingForKeyframe = true
            stallSince = nil
            events.append(.lost(nextSeq ?? 0))
            events += drain(now: now)
        }
        partials = partials.filter { now - $0.value.firstSeen < 1.0 }
        return events
    }

    private func drain(now: Double) -> [Event] {
        var events: [Event] = []
        while true {
            if isWaitingForKeyframe {
                // Resume at the earliest complete keyframe; delta frames before it are useless,
                // delta frames after it (possibly completed earlier, out of order) are kept.
                guard let seq = completed.filter({ $0.value.frame.isKeyframe }).keys.min(by: seqLess),
                      let frame = completed.removeValue(forKey: seq) else {
                    if completed.count > 240, let oldest = completed.keys.min(by: seqLess) { completed[oldest] = nil }
                    break
                }
                events.append(.frame(frame))
                isWaitingForKeyframe = false
                advance(past: seq)
                continue
            }
            guard let n = nextSeq, let frame = completed.removeValue(forKey: n) else { break }
            events.append(.frame(frame))
            advance(past: n)
        }
        if !events.isEmpty { stallSince = nil }
        if !isWaitingForKeyframe, !partials.isEmpty || !completed.isEmpty {
            if stallSince == nil { stallSince = now }
        } else {
            stallSince = nil
        }
        return events
    }

    private func advance(past seq: UInt32) {
        let next = seq &+ 1
        nextSeq = next
        partials = partials.filter { !seqLess($0.key, next) }
        completed = completed.filter { !seqLess($0.key, next) }
    }

    private func tryComplete(_ p: Partial) -> Frame? {
        let h = p.header
        let dataCount = Int(h.dataCount)
        let size = UDPConstants.fragmentPayload
        if p.dataReceived < dataCount {
            guard h.fecGroupSize > 0 else { return nil }
            let group = Int(h.fecGroupSize)
            // Every group must be missing at most one data fragment, and have its parity.
            var repairs: [(missing: Int, group: Int)] = []
            for g in 0..<h.parityCount {
                let range = (g * group)..<min((g + 1) * group, dataCount)
                let missing = range.filter { p.fragments[$0] == nil }
                if missing.isEmpty { continue }
                guard missing.count == 1, p.fragments[dataCount + g] != nil else { return nil }
                repairs.append((missing[0], g))
            }
            for (m, g) in repairs {
                var acc = [UInt8](p.fragments[dataCount + g]!)
                for i in (g * group)..<min((g + 1) * group, dataCount) where i != m {
                    xor(into: &acc, p.fragments[i]!)
                }
                let length = min(size, Int(h.blobLength) - m * size)
                guard length > 0, length <= acc.count else { return nil }
                p.fragments[m] = Data(acc.prefix(length))
                p.dataReceived += 1
                window.recoveredByFEC += 1
            }
        }
        var blob = Data(capacity: Int(h.blobLength))
        for i in 0..<dataCount { blob.append(p.fragments[i]!) }
        guard blob.count == Int(h.blobLength) else { return nil }

        var format: VideoFormat?
        var body = blob
        if h.flags & VideoFragment.flagHasFormat != 0 {
            var r = ByteReader(blob)
            guard let len = try? Int(r.u16()), let fmtData = try? r.bytes(len),
                  case .videoFormat(let f)? = try? Message.decode(type: MessageType.videoFormat.rawValue, payload: fmtData)
            else { return nil }
            format = f
            body = r.rest()
        }
        let frame = VideoFrame(captureTimeMicros: h.captureTimeMicros,
                               isKeyframe: h.flags & VideoFragment.flagKeyframe != 0, data: body)
        return Frame(seq: h.frameSeq, frame: frame, format: format)
    }
}

// MARK: - Client → host control packets

public struct UDPFeedback: Equatable, Sendable {
    public var packetsReceived: UInt32
    public var packetsExpected: UInt32
    public var framesLost: UInt32
    public var rttMicros: UInt32
    public var wantKeyframe: Bool

    public init(packetsReceived: UInt32, packetsExpected: UInt32, framesLost: UInt32, rttMicros: UInt32, wantKeyframe: Bool) {
        self.packetsReceived = packetsReceived
        self.packetsExpected = packetsExpected
        self.framesLost = framesLost
        self.rttMicros = rttMicros
        self.wantKeyframe = wantKeyframe
    }

    public var lossRate: Double {
        packetsExpected == 0 ? 0 : max(0, 1 - Double(packetsReceived) / Double(packetsExpected))
    }
}

/// Client → host datagrams. Each carries the handshake-derived session ID and ends with a
/// 16-byte HMAC-SHA256 tag (key from the handshake), so nobody else can inject input even on
/// the same network; packets with a bad tag are dropped silently.
public enum UDPControlPacket: Equatable, Sendable {
    case hello(SessionID)
    case input(SessionID, seq: UInt32, InputEvent)
    case feedback(SessionID, UDPFeedback)

    public static let tagLength = 16

    public var session: SessionID {
        switch self {
        case .hello(let s), .input(let s, _, _), .feedback(let s, _): return s
        }
    }

    public func encoded(macKey: SymmetricKey) throws -> Data {
        var w = ByteWriter(capacity: 64)
        switch self {
        case .hello(let s):
            w.u8(UDPPacketType.hello.rawValue)
            w.bytes(s.bytes)
        case .input(let s, let seq, let event):
            w.u8(UDPPacketType.input.rawValue)
            w.bytes(s.bytes)
            w.u32(seq)
            w.bytes(try JSONEncoder().encode(event))
        case .feedback(let s, let f):
            w.u8(UDPPacketType.feedback.rawValue)
            w.bytes(s.bytes)
            w.u32(f.packetsReceived)
            w.u32(f.packetsExpected)
            w.u32(f.framesLost)
            w.u32(f.rttMicros)
            w.u8(f.wantKeyframe ? 1 : 0)
        }
        var data = w.data
        data.append(Self.tag(data, macKey))
        return data
    }

    private static func tag(_ body: Data, _ key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: body, using: key).prefix(tagLength))
    }

    public static func decode(_ data: Data, macKey: SymmetricKey) throws -> UDPControlPacket {
        guard data.count >= tagLength + 1 + UDPConstants.sessionIDLength else { throw ProtocolError.truncated("control packet") }
        let body = data.prefix(data.count - tagLength)
        let tag = data.suffix(tagLength)
        guard constantTimeEqual(Data(tag), Self.tag(Data(body), macKey)) else { throw ProtocolError.invalid("bad MAC") }
        var r = ByteReader(Data(body))
        let type = try r.u8()
        guard let session = SessionID(bytes: try r.bytes(UDPConstants.sessionIDLength)) else {
            throw ProtocolError.truncated("session id")
        }
        switch UDPPacketType(rawValue: type) {
        case .hello: return .hello(session)
        case .input:
            let seq = try r.u32()
            return .input(session, seq: seq, try JSONDecoder().decode(InputEvent.self, from: r.rest()))
        case .feedback:
            return .feedback(session, UDPFeedback(packetsReceived: try r.u32(), packetsExpected: try r.u32(),
                                                  framesLost: try r.u32(), rttMicros: try r.u32(),
                                                  wantKeyframe: try r.u8() != 0))
        default:
            throw ProtocolError.unknownType(type)
        }
    }
}

func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for (x, y) in zip(a, b) { diff |= x ^ y }
    return diff == 0
}

extension InputEvent {
    /// Continuous events can be lost harmlessly (the next one supersedes them);
    /// discrete ones (clicks, keys, text) are sent redundantly over UDP.
    public var isContinuous: Bool {
        switch self {
        case .mouseMove, .scroll: return true
        default: return false
        }
    }
}
