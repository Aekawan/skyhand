import Foundation

/// Control channel wire protocol (TCP, big-endian). Video/input may move to UDP, see UDPMedia.swift:
///
///     [type: UInt8][length: UInt32][payload: length bytes]
///
/// Control messages (hello, streamConfig, input) are JSON; media messages are binary.
public enum RemoteProtocolConstants {
    public static let version = 5
    public static let defaultPort: UInt16 = 7420
    public static let maxPayloadLength = 32 * 1024 * 1024
    /// Before the handshake finishes nobody gets to make us buffer more than this.
    public static let maxUnauthenticatedPayload = 256 * 1024
    public static let headerLength = 5
}

public enum MessageType: UInt8, Sendable {
    case hello = 0x01          // client → host (JSON Hello)
    case streamConfig = 0x02   // host → client (JSON StreamConfig), after a successful handshake
    case challenge = 0x05      // host → client (JSON Challenge)
    case auth = 0x06           // client → host (JSON AuthResponse)
    case videoFormat = 0x03    // host → client (binary parameter sets, sent before every keyframe)
    case videoFrame = 0x04     // host → client (binary, length-prefixed NAL units)
    case input = 0x10          // client → host (JSON InputEvent)
    case requestKeyframe = 0x11 // client → host (empty)
    case selectDisplay = 0x12  // client → host (u8 display index); host answers with a new streamConfig
    case requestApps = 0x13    // client → host (JSON AppListRequest)
    case appList = 0x14        // host → client (JSON AppList)
    case appAction = 0x15      // client → host (JSON AppAction); host answers with a fresh appList
    case clipboard = 0x16      // either way (UTF-8 text): the other side's clipboard changed / set it
    case hostStatus = 0x17     // host → client (JSON HostStatus)
    case power = 0x18          // client → host (UTF-8 PowerAction raw value)
    case notification = 0x19   // host → client (JSON HostNotification)
    case secureAction = 0x1A   // client → unlock helper (SessionKeys-sealed JSON SecureAction)
    case secureResult = 0x1B   // unlock helper → client (JSON SecureResult; only to clients that didn't ask for it sealed)
    case secureResultSealed = 0x1E // unlock helper → client (SessionKeys-sealed JSON SecureResult)
    case sealed = 0x1C         // either way (SessionKeys-sealed JSON ServiceMessage)
    case encrypted = 0x1D      // either way: a whole inner frame, sealed by the post-handshake channel
    case ping = 0x20           // either way (UInt64 timestamp)
    case pong = 0x21           // echo of ping
    case tunnelPacket = 0x23   // both ways, Skyhand VPN: one raw IPv4 packet
    case audio = 0x22          // host → client: u8 kind (0 = JSON AudioFormat, 1 = one compressed packet) + bytes
    case error = 0x7F          // UTF-8 text, sender closes afterwards
}

public enum VideoCodec: String, Codable, Sendable, CaseIterable {
    case hevc
    case h264
}

public struct StreamConfig: Codable, Sendable, Equatable {
    /// Encoded video size in pixels.
    public var width: Int
    public var height: Int
    /// Size of the captured display in points (macOS logical coordinates).
    public var pointWidth: Double
    public var pointHeight: Double
    public var fps: Int
    public var codec: VideoCodec
    public var transport: Transport?
    /// For UDP: the host's UDP port. The session ID and MAC key come from the handshake.
    public var udpPort: Int?
    public var fecGroupSize: Int?
    /// Name of the paired device as the host knows it.
    public var hostName: String?
    /// All displays of the Mac, and which one this stream shows.
    public var displays: [DisplayInfo]?
    public var displayIndex: Int?
    /// Live Preview: the stream shows only this window (nil = the whole display).
    public var window: MacWindow?

    public init(width: Int, height: Int, pointWidth: Double, pointHeight: Double, fps: Int, codec: VideoCodec,
                transport: Transport? = nil, udpPort: Int? = nil, fecGroupSize: Int? = nil, hostName: String? = nil,
                displays: [DisplayInfo]? = nil, displayIndex: Int? = nil) {
        self.displays = displays
        self.displayIndex = displayIndex
        self.width = width
        self.height = height
        self.pointWidth = pointWidth
        self.pointHeight = pointHeight
        self.fps = fps
        self.codec = codec
        self.transport = transport
        self.udpPort = udpPort
        self.hostName = hostName
        self.fecGroupSize = fecGroupSize
    }
}

public struct DisplayInfo: Codable, Sendable, Equatable {
    public var index: Int
    public var name: String
    /// Size in points.
    public var width: Int
    public var height: Int
    public var isMain: Bool

    public init(index: Int, name: String, width: Int, height: Int, isMain: Bool) {
        self.index = index
        self.name = name
        self.width = width
        self.height = height
        self.isMain = isMain
    }
}

/// Codec parameter sets (VPS/SPS/PPS for HEVC, SPS/PPS for H.264), without start codes.
public struct VideoFormat: Sendable, Equatable {
    public var codec: VideoCodec
    /// Size of the length prefix in front of every NAL unit in `VideoFrame.data` (normally 4).
    public var nalLengthSize: Int
    public var parameterSets: [Data]

    public init(codec: VideoCodec, nalLengthSize: Int, parameterSets: [Data]) {
        self.codec = codec
        self.nalLengthSize = nalLengthSize
        self.parameterSets = parameterSets
    }
}

public struct VideoFrame: Sendable, Equatable {
    /// Host clock (CMClockGetHostTimeClock) time of capture, in microseconds.
    /// Only directly comparable with the receiver's clock when both run on the same machine.
    public var captureTimeMicros: UInt64
    public var isKeyframe: Bool
    /// One access unit in AVCC/HVCC layout: NAL units each prefixed with a big-endian length.
    public var data: Data

    public init(captureTimeMicros: UInt64, isKeyframe: Bool, data: Data) {
        self.captureTimeMicros = captureTimeMicros
        self.isKeyframe = isKeyframe
        self.data = data
    }
}

public struct Modifiers: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let shift    = Modifiers(rawValue: 1 << 0)
    public static let control  = Modifiers(rawValue: 1 << 1)
    public static let option   = Modifiers(rawValue: 1 << 2)
    public static let command  = Modifiers(rawValue: 1 << 3)
    public static let capsLock = Modifiers(rawValue: 1 << 4)
    public static let function = Modifiers(rawValue: 1 << 5)
}

public enum MouseButton: String, Codable, Sendable, Hashable {
    case left, right, middle
}

/// Input from the client. Mouse coordinates are normalized to the streamed display:
/// (0,0) = top-left, (1,1) = bottom-right.
public enum InputEvent: Codable, Sendable, Equatable {
    case mouseMove(x: Double, y: Double)
    case mouseDown(button: MouseButton, x: Double, y: Double, clickCount: Int)
    case mouseUp(button: MouseButton, x: Double, y: Double, clickCount: Int)
    /// Pixel deltas; positive dy scrolls content up (same sign as macOS "natural" wheel events).
    case scroll(dx: Double, dy: Double)
    /// macOS virtual key code (kVK_*), e.g. 0x00 = A, 0x24 = Return.
    case key(keyCode: UInt16, down: Bool, modifiers: Modifiers)
    /// Literal text, typed as Unicode (useful for an iOS soft keyboard).
    case text(String)
}

public enum ProtocolError: Error, Equatable, CustomStringConvertible {
    case unknownType(UInt8)
    case truncated(String)
    case payloadTooLarge(Int)
    case invalid(String)

    public var description: String {
        switch self {
        case .unknownType(let t): return "unknown message type 0x\(String(t, radix: 16))"
        case .truncated(let what): return "truncated \(what)"
        case .payloadTooLarge(let n): return "payload too large (\(n) bytes)"
        case .invalid(let why): return "invalid message: \(why)"
        }
    }
}

public enum Message: Sendable, Equatable {
    case hello(Hello)
    case streamConfig(StreamConfig)
    case challenge(Challenge)
    case auth(AuthResponse)
    case videoFormat(VideoFormat)
    case videoFrame(VideoFrame)
    case input(InputEvent)
    case requestKeyframe
    case selectDisplay(Int)
    case requestApps(AppListRequest)
    case appList(AppList)
    case appAction(AppAction)
    case clipboard(String)
    case hostStatus(HostStatus)
    case power(PowerAction)
    case notification(HostNotification)
    case secureAction(Data)
    case secureResult(SecureResult)
    case secureResultSealed(Data)
    case sealed(Data)
    case ping(UInt64)
    case pong(UInt64)
    case audio(AudioMessage)
    case tunnelPacket(Data)
    case error(String)

    public var type: MessageType {
        switch self {
        case .hello: return .hello
        case .streamConfig: return .streamConfig
        case .challenge: return .challenge
        case .auth: return .auth
        case .videoFormat: return .videoFormat
        case .videoFrame: return .videoFrame
        case .input: return .input
        case .requestKeyframe: return .requestKeyframe
        case .selectDisplay: return .selectDisplay
        case .requestApps: return .requestApps
        case .appList: return .appList
        case .appAction: return .appAction
        case .clipboard: return .clipboard
        case .hostStatus: return .hostStatus
        case .power: return .power
        case .notification: return .notification
        case .secureAction: return .secureAction
        case .secureResult: return .secureResult
        case .secureResultSealed: return .secureResultSealed
        case .sealed: return .sealed
        case .ping: return .ping
        case .pong: return .pong
        case .audio: return .audio
        case .tunnelPacket: return .tunnelPacket
        case .error: return .error
        }
    }

    public func encodePayload() throws -> Data {
        switch self {
        case .hello(let v): return try JSONEncoder().encode(v)
        case .streamConfig(let v): return try JSONEncoder().encode(v)
        case .challenge(let v): return try JSONEncoder().encode(v)
        case .auth(let v): return try JSONEncoder().encode(v)
        case .input(let v): return try JSONEncoder().encode(v)
        case .requestKeyframe: return Data()
        case .selectDisplay(let i): return Data([UInt8(clamping: i)])
        case .requestApps(let v): return try JSONEncoder().encode(v)
        case .appList(let v): return try JSONEncoder().encode(v)
        case .appAction(let v): return try JSONEncoder().encode(v)
        case .clipboard(let text): return Data(text.utf8)
        case .hostStatus(let v): return try JSONEncoder().encode(v)
        case .power(let a): return Data(a.rawValue.utf8)
        case .notification(let v):
            let e = JSONEncoder()
            e.dateEncodingStrategy = .secondsSince1970
            return try e.encode(v)
        case .secureAction(let sealed), .secureResultSealed(let sealed): return sealed
        case .sealed(let data): return data
        case .secureResult(let v): return try JSONEncoder().encode(v)
        case .ping(let t), .pong(let t):
            var w = ByteWriter()
            w.u64(t)
            return w.data
        case .error(let text): return Data(text.utf8)
        case .audio(.format(let f)): return Data([0]) + (try JSONEncoder().encode(f))
        case .audio(.packet(let d)): return Data([1]) + d
        case .tunnelPacket(let p): return p
        case .videoFormat(let f):
            guard f.parameterSets.count <= 255 else { throw ProtocolError.invalid("too many parameter sets") }
            var w = ByteWriter()
            w.u8(f.codec == .hevc ? 1 : 2)
            w.u8(UInt8(clamping: f.nalLengthSize))
            w.u8(UInt8(f.parameterSets.count))
            for ps in f.parameterSets {
                guard ps.count <= Int(UInt16.max) else { throw ProtocolError.invalid("parameter set too large") }
                w.u16(UInt16(ps.count))
                w.bytes(ps)
            }
            return w.data
        case .videoFrame(let f):
            var w = ByteWriter(capacity: 9 + f.data.count)
            w.u64(f.captureTimeMicros)
            w.u8(f.isKeyframe ? 1 : 0)
            w.bytes(f.data)
            return w.data
        }
    }

    /// The complete frame: header + payload.
    public func framed() throws -> Data {
        let payload = try encodePayload()
        guard payload.count <= RemoteProtocolConstants.maxPayloadLength else {
            throw ProtocolError.payloadTooLarge(payload.count)
        }
        var w = ByteWriter(capacity: RemoteProtocolConstants.headerLength + payload.count)
        w.u8(type.rawValue)
        w.u32(UInt32(payload.count))
        w.bytes(payload)
        return w.data
    }

    public static func decode(type rawType: UInt8, payload: Data) throws -> Message {
        guard let type = MessageType(rawValue: rawType) else { throw ProtocolError.unknownType(rawType) }
        let json = JSONDecoder()
        switch type {
        case .hello: return .hello(try json.decode(Hello.self, from: payload))
        case .streamConfig: return .streamConfig(try json.decode(StreamConfig.self, from: payload))
        case .challenge: return .challenge(try json.decode(Challenge.self, from: payload))
        case .auth: return .auth(try json.decode(AuthResponse.self, from: payload))
        case .input: return .input(try json.decode(InputEvent.self, from: payload))
        case .requestKeyframe: return .requestKeyframe
        case .requestApps: return .requestApps(try json.decode(AppListRequest.self, from: payload))
        case .appList: return .appList(try json.decode(AppList.self, from: payload))
        case .appAction: return .appAction(try json.decode(AppAction.self, from: payload))
        case .clipboard: return .clipboard(String(decoding: payload, as: UTF8.self))
        case .hostStatus: return .hostStatus(try json.decode(HostStatus.self, from: payload))
        case .power:
            guard let a = PowerAction(rawValue: String(decoding: payload, as: UTF8.self)) else {
                throw ProtocolError.invalid("power action")
            }
            return .power(a)
        case .secureAction: return .secureAction(payload)
        case .secureResultSealed: return .secureResultSealed(payload)
        case .sealed: return .sealed(payload)
        case .encrypted: throw ProtocolError.invalid("encrypted frame outside the secure channel")
        case .secureResult: return .secureResult(try json.decode(SecureResult.self, from: payload))
        case .notification:
            let d = JSONDecoder()
            d.dateDecodingStrategy = .secondsSince1970
            return .notification(try d.decode(HostNotification.self, from: payload))
        case .selectDisplay:
            var r = ByteReader(payload)
            return .selectDisplay(Int(try r.u8()))
        case .ping:
            var r = ByteReader(payload)
            return .ping(try r.u64())
        case .pong:
            var r = ByteReader(payload)
            return .pong(try r.u64())
        case .error: return .error(String(decoding: payload, as: UTF8.self))
        case .tunnelPacket: return .tunnelPacket(Data(payload))
        case .audio:
            guard let kind = payload.first else { throw ProtocolError.truncated("audio") }
            let rest = payload.dropFirst()
            switch kind {
            case 0: return .audio(.format(try json.decode(AudioFormat.self, from: Data(rest))))
            case 1: return .audio(.packet(Data(rest)))
            default: throw ProtocolError.invalid("audio kind \(kind)")
            }
        case .videoFormat:
            var r = ByteReader(payload)
            let codecByte = try r.u8()
            let codec: VideoCodec
            switch codecByte {
            case 1: codec = .hevc
            case 2: codec = .h264
            default: throw ProtocolError.invalid("codec \(codecByte)")
            }
            let nalLen = Int(try r.u8())
            let count = Int(try r.u8())
            var sets: [Data] = []
            sets.reserveCapacity(count)
            for _ in 0..<count {
                let len = Int(try r.u16())
                sets.append(try r.bytes(len))
            }
            return .videoFormat(VideoFormat(codec: codec, nalLengthSize: nalLen, parameterSets: sets))
        case .videoFrame:
            var r = ByteReader(payload)
            let t = try r.u64()
            let flags = try r.u8()
            return .videoFrame(VideoFrame(captureTimeMicros: t, isKeyframe: flags & 1 != 0, data: r.rest()))
        }
    }
}

// MARK: - Byte helpers

struct ByteWriter {
    private(set) var data: Data

    init(capacity: Int = 64) {
        data = Data()
        data.reserveCapacity(capacity)
    }

    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func bytes(_ d: Data) { data.append(d) }
}

struct ByteReader {
    private let data: Data
    private var pos: Int

    init(_ data: Data) {
        self.data = data
        self.pos = data.startIndex
    }

    private mutating func take(_ n: Int, _ what: String) throws -> Data.SubSequence {
        guard n >= 0, data.endIndex - pos >= n else { throw ProtocolError.truncated(what) }
        defer { pos += n }
        return data[pos..<(pos + n)]
    }

    mutating func u8() throws -> UInt8 { try take(1, "u8").first! }
    mutating func u16() throws -> UInt16 { try take(2, "u16").reduce(0) { $0 << 8 | UInt16($1) } }
    mutating func u32() throws -> UInt32 { try take(4, "u32").reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func u64() throws -> UInt64 { try take(8, "u64").reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func bytes(_ n: Int) throws -> Data { Data(try take(n, "bytes")) }
    mutating func rest() -> Data {
        defer { pos = data.endIndex }
        return Data(data[pos..<data.endIndex])
    }
}

// MARK: - Stream parser

/// Accumulates bytes from the socket and yields complete messages.
public struct FrameParser {
    private var buffer = Data()
    private var offset = 0

    public init() {}

    public mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// Largest payload accepted (lowered until the peer is authenticated).
    public var maxLength = RemoteProtocolConstants.maxPayloadLength

    public mutating func next() throws -> Message? {
        guard let (type, payload) = try nextFrame() else { return nil }
        return try Message.decode(type: type, payload: payload)
    }

    /// The next complete raw frame, without decoding it.
    public mutating func nextFrame() throws -> (UInt8, Data)? {
        let available = buffer.count - offset
        guard available >= RemoteProtocolConstants.headerLength else {
            compact()
            return nil
        }
        let base = buffer.startIndex + offset
        let type = buffer[base]
        let length = Int(buffer[base + 1]) << 24 | Int(buffer[base + 2]) << 16
            | Int(buffer[base + 3]) << 8 | Int(buffer[base + 4])
        guard length <= maxLength else {
            throw ProtocolError.payloadTooLarge(length)
        }
        guard available >= RemoteProtocolConstants.headerLength + length else { return nil }
        let start = base + RemoteProtocolConstants.headerLength
        let payload = buffer.subdata(in: start..<(start + length))
        offset += RemoteProtocolConstants.headerLength + length
        compact()
        return (type, payload)
    }

    private mutating func compact() {
        guard offset > 0 else { return }
        if offset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            offset = 0
        } else if offset > 1 << 20 {
            buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + offset))
            offset = 0
        }
    }
}

// MARK: - Logging

public func remoteLog(_ tag: String, _ message: String) {
    let ts = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                         formatOptions: [.withTime, .withColonSeparatorInTime, .withFractionalSeconds])
    FileHandle.standardError.write(Data("\(ts) [\(tag)] \(message)\n".utf8))
}


/// Sound from the Mac: the encoder's format once, then one compressed packet per message.
public enum AudioMessage: Sendable, Equatable {
    case format(AudioFormat)
    case packet(Data)
}

public struct AudioFormat: Codable, Sendable, Equatable {
    /// "aac" (AAC-LC, 1024 frames per packet).
    public var codec: String
    public var sampleRate: Double
    public var channels: Int
    /// The encoder's magic cookie, for the decoder.
    public var cookie: Data?

    public init(codec: String, sampleRate: Double, channels: Int, cookie: Data?) {
        self.codec = codec
        self.sampleRate = sampleRate
        self.channels = channels
        self.cookie = cookie
    }
}
