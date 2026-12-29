import CoreMedia
import Foundation
import RemoteMedia
import RemoteProtocol
import VideoToolbox

struct EncodedFrame {
    let frame: VideoFrame
    /// Present on keyframes; the server sends it ahead of the frame.
    let format: VideoFormat?
}

/// Hardware HEVC/H.264 encoder configured for interactive, low-latency streaming:
/// no B-frames, real-time mode, low-latency rate control when available, keyframes on demand.
final class VideoEncoder: @unchecked Sendable {
    let codec: VideoCodec
    let width: Int
    let height: Int
    private(set) var lowLatencyRateControl = false
    var onEncoded: ((EncodedFrame) -> Void)?

    private var session: VTCompressionSession?
    private let lock = NSLock()
    /// Held while a frame is handed to the session, and while the session is torn down: the two must not
    /// overlap (a frame going in while the session was being invalidated crashed inside VideoToolbox).
    private let useLock = NSRecursiveLock()
    private var forceKeyframe = true
    private var lastPTS = CMTime.invalid

    init(width: Int, height: Int, codec: VideoCodec, fps: Int, bitrateMbps: Double) throws {
        self.codec = codec
        self.width = width
        self.height = height

        let codecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        var created: VTCompressionSession?
        var status: OSStatus = -1
        for lowLatency in [true, false] {
            var spec: [CFString: Any] = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
            if lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
            status = VTCompressionSessionCreate(
                allocator: nil, width: Int32(width), height: Int32(height), codecType: codecType,
                encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil,
                compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                compressionSessionOut: &created)
            if status == noErr, created != nil {
                lowLatencyRateControl = lowLatency
                break
            }
        }
        guard status == noErr, let session = created else {
            throw MediaError.status("VTCompressionSessionCreate (\(codec) \(width)x\(height), hardware)", status)
        }
        self.session = session

        let bitrate = Int(bitrateMbps * 1_000_000)
        let profile = codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_ConstrainedHigh_AutoLevel
        let properties: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ProfileLevel, profile),
            (kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber),
            // Cap bursts at 1.5× the target over any one-second window.
            (kVTCompressionPropertyKey_DataRateLimits, [bitrate * 3 / 16, 1] as CFArray),
            (kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber),
            // Keyframes are expensive; send them on demand (new client / loss) plus once a minute.
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, (fps * 60) as CFNumber),
            (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 60 as CFNumber),
            (kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue),
        ]
        for (key, value) in properties {
            let s = VTSessionSetProperty(session, key: key, value: value)
            if s != noErr { remoteLog("encoder", "note: \(key) unsupported with this encoder config (\(s)), skipped") }
        }
        VTCompressionSessionPrepareToEncodeFrames(session)
        remoteLog("encoder", "\(codec) \(width)x\(height) @\(fps)fps \(bitrateMbps) Mbps, hardware, "
                  + "low-latency RC: \(lowLatencyRateControl ? "on" : "off (not supported here)")")
    }

    deinit { invalidate() }

    /// Changes the target bitrate on the fly (used by adaptive bitrate over UDP).
    func setBitrate(mbps: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard let session else { return }
        let bitrate = Int(mbps * 1_000_000)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [bitrate * 3 / 16, 1] as CFArray)
    }

    func requestKeyframe() {
        lock.lock()
        forceKeyframe = true
        lock.unlock()
    }

    func encode(_ pixelBuffer: CVPixelBuffer, captureTime: CMTime) {
        useLock.lock()
        defer { useLock.unlock() }
        lock.lock()
        guard let session else {
            lock.unlock()
            return
        }
        let force = forceKeyframe
        forceKeyframe = false
        // The encoder needs strictly increasing timestamps; repeated frames can arrive slightly out of order.
        var pts = captureTime
        if lastPTS.isValid, pts <= lastPTS { pts = lastPTS + CMTime(value: 1, timescale: 1000) }
        lastPTS = pts
        lock.unlock()

        let props: CFDictionary? = force
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        let captureMicros = MediaUtils.micros(captureTime)
        let codec = self.codec

        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: pixelBuffer, presentationTimeStamp: pts, duration: .invalid,
            frameProperties: props, infoFlagsOut: nil
        ) { [weak self] status, flags, sampleBuffer in
            guard let self else { return }
            guard status == noErr, let sampleBuffer, !flags.contains(.frameDropped) else {
                if status != noErr { remoteLog("encoder", "encode error \(status)") }
                return
            }
            if let encoded = Self.package(sampleBuffer, codec: codec, captureMicros: captureMicros) {
                self.onEncoded?(encoded)
            }
        }
        if status != noErr {
            remoteLog("encoder", "VTCompressionSessionEncodeFrame failed \(status)")
            if force { requestKeyframe() }
        }
    }

    func invalidate() {
        useLock.lock()
        defer { useLock.unlock() }
        lock.lock()
        let s = session
        session = nil
        lock.unlock()
        guard let s else { return }
        VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(s)
    }

    private static func package(_ sb: CMSampleBuffer, codec: VideoCodec, captureMicros: UInt64) -> EncodedFrame? {
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]]
        let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
        let isKeyframe = !notSync

        let length = CMBlockBufferGetDataLength(block)
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        guard status == noErr else { return nil }

        var format: VideoFormat?
        if isKeyframe, let desc = CMSampleBufferGetFormatDescription(sb) {
            format = MediaUtils.videoFormat(from: desc, codec: codec)
        }
        return EncodedFrame(frame: VideoFrame(captureTimeMicros: captureMicros, isKeyframe: isKeyframe, data: data),
                            format: format)
    }
}
