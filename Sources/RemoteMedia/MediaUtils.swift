import CoreMedia
import Foundation
import RemoteProtocol

public enum MediaError: Error, CustomStringConvertible {
    case status(String, OSStatus)
    case invalid(String)

    public var description: String {
        switch self {
        case .status(let what, let s): return "\(what) failed (OSStatus \(s))"
        case .invalid(let why): return why
        }
    }
}

/// CoreMedia helpers shared by the host (packetizing) and any client (macOS viewer, future iOS app).
public enum MediaUtils {
    /// Current host clock time in microseconds (same clock ScreenCaptureKit stamps frames with).
    public static var hostTimeMicros: UInt64 {
        UInt64(max(0, CMClockGetTime(CMClockGetHostTimeClock()).seconds) * 1_000_000)
    }

    public static func micros(_ time: CMTime) -> UInt64 {
        guard time.isValid, time.seconds.isFinite else { return 0 }
        return UInt64(max(0, time.seconds) * 1_000_000)
    }

    // MARK: Host side

    /// Extracts parameter sets from an encoder's format description.
    public static func videoFormat(from desc: CMFormatDescription, codec: VideoCodec) -> VideoFormat? {
        typealias Getter = (CMFormatDescription, Int, UnsafeMutablePointer<UnsafePointer<UInt8>?>?,
                            UnsafeMutablePointer<Int>?, UnsafeMutablePointer<Int>?, UnsafeMutablePointer<Int32>?) -> OSStatus
        let getter: Getter = codec == .hevc
            ? { CMVideoFormatDescriptionGetHEVCParameterSetAtIndex($0, parameterSetIndex: $1, parameterSetPointerOut: $2,
                                                                   parameterSetSizeOut: $3, parameterSetCountOut: $4, nalUnitHeaderLengthOut: $5) }
            : { CMVideoFormatDescriptionGetH264ParameterSetAtIndex($0, parameterSetIndex: $1, parameterSetPointerOut: $2,
                                                                   parameterSetSizeOut: $3, parameterSetCountOut: $4, nalUnitHeaderLengthOut: $5) }
        var count = 0
        var nalLength: Int32 = 0
        guard getter(desc, 0, nil, nil, &count, &nalLength) == noErr, count > 0 else { return nil }
        var sets: [Data] = []
        for i in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard getter(desc, i, &pointer, &size, nil, nil) == noErr, let pointer else { return nil }
            sets.append(Data(bytes: pointer, count: size))
        }
        return VideoFormat(codec: codec, nalLengthSize: Int(nalLength), parameterSets: sets)
    }

    // MARK: Client side

    public static func formatDescription(from format: VideoFormat) throws -> CMVideoFormatDescription {
        let sets = format.parameterSets
        guard !sets.isEmpty else { throw MediaError.invalid("no parameter sets") }
        let buffers = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, set.count))
            set.copyBytes(to: p, count: set.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)

        var desc: CMFormatDescription?
        let status: OSStatus = pointers.withUnsafeBufferPointer { pp in
            sizes.withUnsafeBufferPointer { ss in
                switch format.codec {
                case .hevc:
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                        parameterSetPointers: pp.baseAddress!, parameterSetSizes: ss.baseAddress!,
                        nalUnitHeaderLength: Int32(format.nalLengthSize), extensions: nil,
                        formatDescriptionOut: &desc)
                case .h264:
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                        parameterSetPointers: pp.baseAddress!, parameterSetSizes: ss.baseAddress!,
                        nalUnitHeaderLength: Int32(format.nalLengthSize), formatDescriptionOut: &desc)
                }
            }
        }
        guard status == noErr, let desc else { throw MediaError.status("create format description", status) }
        return desc
    }

    /// Wraps one received access unit in a CMSampleBuffer ready for
    /// AVSampleBufferDisplayLayer / VTDecompressionSession.
    public static func sampleBuffer(for frame: VideoFrame, format: CMVideoFormatDescription,
                                    displayImmediately: Bool = true) throws -> CMSampleBuffer {
        let length = frame.data.count
        guard length > 0 else { throw MediaError.invalid("empty frame") }

        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { throw MediaError.status("create block buffer", status) }
        status = frame.data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: length)
        }
        guard status == noErr else { throw MediaError.status("copy frame bytes", status) }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(frame.captureTimeMicros), timescale: 1_000_000),
            decodeTimeStamp: .invalid)
        var size = length
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw MediaError.status("create sample buffer", status) }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            if displayImmediately {
                CFDictionarySetValue(dict,
                                     Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
            if !frame.isKeyframe {
                CFDictionarySetValue(dict,
                                     Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sample
    }

    // MARK: Annex-B (for piping into ffplay / saving to .h265 files)

    private static let startCode: [UInt8] = [0, 0, 0, 1]

    public static func annexB(parameterSets format: VideoFormat) -> Data {
        var out = Data()
        for set in format.parameterSets {
            out.append(contentsOf: startCode)
            out.append(set)
        }
        return out
    }

    /// Converts length-prefixed NAL units to start-code-prefixed NAL units.
    public static func annexB(frame data: Data, nalLengthSize: Int) throws -> Data {
        guard (1...4).contains(nalLengthSize) else { throw MediaError.invalid("NAL length size \(nalLengthSize)") }
        var out = Data()
        out.reserveCapacity(data.count + 16)
        var pos = data.startIndex
        while pos < data.endIndex {
            guard data.endIndex - pos >= nalLengthSize else { throw MediaError.invalid("truncated NAL length") }
            var length = 0
            for i in 0..<nalLengthSize { length = length << 8 | Int(data[pos + i]) }
            pos += nalLengthSize
            guard data.endIndex - pos >= length else { throw MediaError.invalid("truncated NAL unit") }
            out.append(contentsOf: startCode)
            out.append(data[pos..<(pos + length)])
            pos += length
        }
        return out
    }
}
