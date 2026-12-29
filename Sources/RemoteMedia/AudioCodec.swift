import AVFoundation
import Foundation
import RemoteProtocol

/// PCM in, AAC-LC packets (1024 frames each) out. Not thread-safe: use from one queue.
public final class AACEncoder {
    public let sampleRate: Double
    public let channels: Int
    private let bitRate: Int
    private var converter: AVAudioConverter?
    private var output: AVAudioFormat?

    public init(sampleRate: Double = 48_000, channels: Int = 2, bitRate: Int = 96_000) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitRate = bitRate
    }

    /// The format to tell the decoder (valid after the first `encode`).
    public var format: AudioFormat? {
        converter.map { AudioFormat(codec: "aac", sampleRate: sampleRate, channels: channels, cookie: $0.magicCookie) }
    }

    /// Feeds one buffer; returns whatever whole packets are ready (often none or one).
    public func encode(_ input: AVAudioPCMBuffer) -> [Data] {
        if converter == nil || converter?.inputFormat != input.format {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
                mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
            guard let out = AVAudioFormat(streamDescription: &asbd),
                  let c = AVAudioConverter(from: input.format, to: out) else { return [] }
            c.bitRate = bitRate
            converter = c
            output = out
        }
        guard let converter, let output else { return [] }
        var packets: [Data] = []
        var fed = false
        while true {
            let out = AVAudioCompressedBuffer(format: output, packetCapacity: 8,
                                              maximumPacketSize: max(converter.maximumOutputPacketSize, 1536))
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inputStatus in
                if fed { inputStatus.pointee = .noDataNow; return nil }
                fed = true
                inputStatus.pointee = .haveData
                return input
            }
            if let descs = out.packetDescriptions {
                for i in 0..<Int(out.packetCount) where descs[i].mDataByteSize > 0 {
                    packets.append(Data(bytes: out.data.advanced(by: Int(descs[i].mStartOffset)),
                                        count: Int(descs[i].mDataByteSize)))
                }
            }
            if status != .haveData || out.packetCount == 0 { return packets }
        }
    }
}

/// AAC-LC packets in, Float32 PCM (non-interleaved) out.
public final class AACDecoder {
    public let output: AVAudioFormat
    private let input: AVAudioFormat
    private let converter: AVAudioConverter

    public init?(_ format: AudioFormat) {
        guard format.codec == "aac" else { return nil }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: format.sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(format.channels), mBitsPerChannel: 0, mReserved: 0)
        guard let input = AVAudioFormat(streamDescription: &asbd),
              let output = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate,
                                         channels: AVAudioChannelCount(format.channels)),
              let converter = AVAudioConverter(from: input, to: output) else { return nil }
        if let cookie = format.cookie { converter.magicCookie = cookie }
        self.input = input
        self.output = output
        self.converter = converter
    }

    /// One packet → 1024 frames of PCM (nil while the decoder is still priming or on error).
    public func decode(_ packet: Data) -> AVAudioPCMBuffer? {
        let compressed = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.withUnsafeBytes { compressed.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
        compressed.byteLength = UInt32(packet.count)
        compressed.packetCount = 1
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        guard let pcm = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 2048) else { return nil }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: pcm, error: &error) { _, inputStatus in
            if fed { inputStatus.pointee = .noDataNow; return nil }
            fed = true
            inputStatus.pointee = .haveData
            return compressed
        }
        guard status != .error, pcm.frameLength > 0 else { return nil }
        return pcm
    }
}
