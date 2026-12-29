import AVFoundation
import CoreMedia
import Foundation
import RemoteMedia
import RemoteProtocol
import ScreenCaptureKit

/// The Mac's sound (everything it plays, except Skyhand itself), encoded as AAC-LC for the phone.
///
/// Its own tiny ScreenCaptureKit stream, separate from the video one, so switching displays or
/// pausing the picture doesn't interrupt the sound. Digital silence isn't encoded or sent at all,
/// so an idle Mac costs no data.
final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Called once, before the first packet (on the capture queue).
    var onFormat: ((AudioFormat) -> Void)?
    /// One AAC packet (1024 frames, about 21 ms) at a time (on the capture queue).
    var onPacket: ((Data) -> Void)?

    static let sampleRate = 48_000.0
    static let channels = 2
    static let bitRate = 96_000

    private var stream: SCStream?
    private let queue = DispatchQueue(label: "skyhand.audio", qos: .userInitiated)
    // Only touched on `queue`.
    private let encoder = AACEncoder(sampleRate: sampleRate, channels: channels, bitRate: bitRate)
    private var sentFormat = false
    private var silentFrames = 0

    func start() async throws {
        let displays = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays
        guard let display = displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? displays.first else {
            throw OptionError("no display to attach audio capture to")
        }
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(Self.sampleRate)
        config.channelCount = Self.channels
        // The stream needs a picture too: keep it as small and rare as possible.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
        remoteLog("audio", "capture started (AAC \(Self.bitRate / 1000) kbps)")
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
        remoteLog("audio", "capture stopped")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let pcm = Self.pcmBuffer(sampleBuffer) else { return }
        // Skip digital silence (after a short tail, so the encoder flushes the end of a sound).
        if Self.isSilent(pcm) {
            silentFrames += Int(pcm.frameLength)
            if silentFrames > Int(Self.sampleRate / 2) { return }
        } else {
            silentFrames = 0
        }
        encode(pcm)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        remoteLog("audio", "capture stopped: \(error.localizedDescription)")
    }

    // MARK: - Encoding

    private func encode(_ input: AVAudioPCMBuffer) {
        let packets = encoder.encode(input)
        if !sentFormat, let format = encoder.format {
            sentFormat = true
            onFormat?(format)
        }
        packets.forEach { onPacket?($0) }
    }

    static func pcmBuffer(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = sample.formatDescription,
              var asbd = desc.audioStreamBasicDescription,
              let format = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let frames = AVAudioFrameCount(sample.numSamples)
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        pcm.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                                  into: pcm.mutableAudioBufferList)
        return status == noErr ? pcm : nil
    }

    static func isSilent(_ pcm: AVAudioPCMBuffer) -> Bool {
        guard let ch = pcm.floatChannelData else { return false }
        let n = Int(pcm.frameLength)
        for c in 0..<Int(pcm.format.channelCount) {
            let p = ch[c]
            for i in stride(from: 0, to: n, by: 4) where abs(p[i]) > 0.0001 { return false }
        }
        return true
    }
}
