import AVFoundation
import RemoteMedia
import RemoteProtocol

/// Plays the Mac's sound on the phone: decodes AAC packets and schedules them with a small jitter
/// buffer (about 60 ms). If the queue grows past a quarter second (the network stalled, then caught
/// up), late packets are dropped so the sound stays in step with the picture.
///
/// Uses the ambient audio category: it mixes with other audio and follows the ring/silent switch.
final class MacAudioPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "skyhand.audio.play", qos: .userInitiated)
    // Only touched on `queue`.
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var decoder: AACDecoder?
    private var scheduled = 0
    private var startup: [AVAudioPCMBuffer] = []
    private var generation = 0

    static let startPackets = 3      // ≈ 64 ms before playing
    static let maxQueued = 12        // ≈ 256 ms: beyond this, drop to catch up

    func handle(_ message: AudioMessage) {
        queue.async { self.receive(message) }
    }

    func stop() {
        queue.async {
            self.generation += 1
            self.node?.stop()
            self.engine?.stop()
            self.engine = nil
            self.node = nil
            self.decoder = nil
            self.scheduled = 0
            self.startup.removeAll()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func receive(_ message: AudioMessage) {
        switch message {
        case .format(let format):
            guard let decoder = AACDecoder(format) else { return }
            self.decoder = decoder
            setUpEngine(format: decoder.output)
        case .packet(let data):
            guard let decoder, let pcm = decoder.decode(data) else { return }
            if let engine, !engine.isRunning { try? engine.start() }   // after an interruption (a call, Siri)
            if scheduled == 0 && startup.count < Self.startPackets {
                // Starting, or the queue ran dry (the Mac went quiet): build a little cushion first.
                startup.append(pcm)
                if startup.count < Self.startPackets { return }
                let cushion = startup
                startup.removeAll()
                cushion.forEach(schedule)
                return
            }
            guard scheduled < Self.maxQueued else { return }
            schedule(pcm)
        }
    }

    private func schedule(_ pcm: AVAudioPCMBuffer) {
        guard let node else { return }
        scheduled += 1
        let gen = generation
        node.scheduleBuffer(pcm, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.queue.async { if gen == self.generation { self.scheduled = max(0, self.scheduled - 1) } }
        }
        if !node.isPlaying { node.play() }
    }

    private func setUpEngine(format: AVAudioFormat) {
        node?.stop()
        engine?.stop()
        generation += 1
        scheduled = 0
        startup.removeAll()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            return
        }
        self.engine = engine
        self.node = node
    }
}
