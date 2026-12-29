import CoreMedia
import Foundation
import RemoteClient
import RemoteMedia
import RemoteProtocol
import VideoToolbox

/// Receives, really decodes (VideoToolbox) and reports — proves the stream end to end without a UI.
final class HeadlessViewer: @unchecked Sendable {
    let client: StreamClient
    let options: ViewerOptions
    private var decoder: VTDecompressionSession?
    private var dump: FileHandle?
    private var dumpStarted = false
    private let counterLock = NSLock()
    private var decoded = 0, decodeErrors = 0, received = 0
    private var decodeLatencySum = 0.0
    private var lastDecodeError: OSStatus = noErr

    /// Where the --bridge-test round trip is.
    var bridgePhase = 0

    private func bridgeStep(_ config: StreamConfig) {
        switch bridgePhase {
        case 0:
            bridgePhase = 1
            client.send(ServiceMessage.windowListRequest)
        case 2:
            if let w = config.window {
                remoteLog("viewer", "BRIDGE live preview: streaming only \(w.app) — \(config.width)x\(config.height)")
                bridgePhase = 3
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.client.send(ServiceMessage.selectWindow(nil)) }
            }
        case 3:
            if config.window == nil {
                remoteLog("viewer", "BRIDGE back to the whole display — \(config.width)x\(config.height); waiting for a permission question")
                bridgePhase = 4
            }
        default: break
        }
    }

    private func bridgeService(_ m: ServiceMessage) {
        switch m {
        case .windowList(let list):
            remoteLog("viewer", "BRIDGE \(list.count) windows, \(list.filter { $0.thumbnail != nil }.count) with previews: "
                      + list.prefix(6).map(\.label).joined(separator: " | "))
            guard bridgePhase == 1, let w = list.first(where: { $0.app != "Terminal" }) ?? list.first else { return }
            bridgePhase = 2
            remoteLog("viewer", "BRIDGE selecting \(w.label) (\(w.width)x\(w.height) pt)")
            client.send(ServiceMessage.selectWindow(w.id))
        default: break
        }
    }

    init(options: ViewerOptions, client: StreamClient) {
        self.options = options
        self.client = client
    }

    func run() {
        if let path = options.dumpPath {
            if path == "-" {
                dump = FileHandle.standardOutput
            } else {
                FileManager.default.createFile(atPath: path, contents: nil)
                dump = FileHandle(forWritingAtPath: path)
                if dump == nil { remoteLog("viewer", "cannot open \(path) for writing") }
            }
        }

        client.onConfig = { [weak self] config in
            guard let self else { return }
            let names = (config.displays ?? []).map { "\($0.index):\($0.name)" }.joined(separator: ", ")
            remoteLog("viewer", "showing display \(config.displayIndex ?? 0) of [\(names)] — \(config.width)x\(config.height)")
            if self.options.listApps { self.client.requestApps(includeInstalled: true) }
            if self.options.bridgeTest { self.bridgeStep(config) }
            if self.options.audio { self.client.send(ServiceMessage.audio(on: true)) }
            if self.options.tryDirect {
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { self.client.tryDirectPath() }
            }
            if let path = self.options.clipSend, let data = FileManager.default.contents(atPath: path) {
                let name = (path as NSString).lastPathComponent
                self.client.send(ServiceMessage.clipboardItems([ClipItem(name: name, type: "public.data", data: data)]))
                remoteLog("viewer", "clipboard: sent \(name) (\(data.count) bytes)")
            }
            if let d = self.options.switchDisplay, config.displayIndex != d {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.client.selectDisplay(d) }
            }
            guard self.options.demoInput else { return }
            self.runDemoInput()
        }
        client.onHostStatus = { s in
            remoteLog("viewer", "mac status: battery \(s.batteryPercent.map { "\($0)%" } ?? "none"), "
                      + "disk free \(s.diskFreeBytes / 1_000_000_000) GB of \(s.diskTotalBytes / 1_000_000_000) GB, "
                      + "macOS \(s.macOSVersion), locked \(s.screenLocked), awake \(s.keepingAwake), "
                      + "model \(s.model.map { "\($0.family.rawValue), \($0.name ?? "no name"), \($0.identifier), \($0.finish?.rawValue ?? "colour not known")" } ?? "not told"), "
                      + "light \(s.light.map { $0.colors.map { String(format: "%06x", $0) }.joined(separator: " ") } ?? "none")")
        }
        client.onNotification = { n in remoteLog("viewer", "notification: \(n.title) — \(n.body) [\(n.source ?? "-")]") }
        client.onClipboard = { t in remoteLog("viewer", "mac clipboard changed (\(t.count) chars)") }
        client.onAppList = { list in
            remoteLog("viewer", "apps (windows listed: \(list.canListWindows)):")
            for a in list.running {
                remoteLog("viewer", "  \(a.isActive ? "▶" : " ") \(a.name) [pid \(a.pid), icon \(a.icon?.count ?? 0) B]"
                          + a.windows.map { "\n      · \($0.title.isEmpty ? "(untitled)" : $0.title)\($0.minimized ? " (minimized)" : "")" }.joined())
            }
            if let inst = list.installed {
                remoteLog("viewer", "  installed: \(inst.count) apps, e.g. \(inst.prefix(5).map(\.name).joined(separator: ", "))")
            }
        }
        client.onService = { [weak self] m in
            switch m {
            case .windowList:
                self?.bridgeService(m)
            case .clipboardItems(let items):
                remoteLog("viewer", "clipboard from the Mac: " + items.map { "\($0.name ?? "(picture)") \($0.type) \($0.data.count) B" }.joined(separator: ", "))
            case .clipboardSkipped(let why):
                remoteLog("viewer", "clipboard skipped: \(why)")
            default: break
            }
        }
        var audioDecoder: AACDecoder?
        var audioPackets = 0, audioBytes = 0, audioPeak: Float = 0
        client.onAudio = { message in
            switch message {
            case .format(let f):
                audioDecoder = AACDecoder(f)
                remoteLog("viewer", "audio: \(f.codec) \(Int(f.sampleRate)) Hz × \(f.channels), decoder \(audioDecoder == nil ? "FAILED" : "ready")")
            case .packet(let d):
                audioPackets += 1
                audioBytes += d.count
                if let pcm = audioDecoder?.decode(d), let ch = pcm.floatChannelData {
                    for i in 0..<Int(pcm.frameLength) { audioPeak = max(audioPeak, abs(ch[0][i])) }
                }
                if audioPackets % 100 == 0 {
                    remoteLog("viewer", String(format: "audio: %d packets, %.0f kbps average, peak %.2f",
                                               audioPackets, Double(audioBytes * 8) / (Double(audioPackets) * 1024 / 48) , audioPeak))
                }
            }
        }
        client.onFrame = { [weak self] frame, format, desc, changed in
            self?.handle(frame, format: format, desc: desc, formatChanged: changed)
        }
        client.onStats = { [weak self] stats in
            guard let self else { return }
            self.counterLock.lock()
            let (d, e) = (self.decoded, self.decodeErrors)
            self.counterLock.unlock()
            remoteLog("viewer", "\(stats.summary) · decoded total \(d), errors \(e)")
        }
        client.onClose = { [weak self] reason in
            remoteLog("viewer", "disconnected\(reason.map { ": \($0)" } ?? "")")
            self?.finish()
        }
        client.start()

        if let seconds = options.seconds {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.finish() }
        }
    }

    private func handle(_ frame: VideoFrame, format: VideoFormat, desc: CMVideoFormatDescription, formatChanged: Bool) {
        received += 1
        if formatChanged || decoder == nil { makeDecoder(desc) }

        if let dump {
            if frame.isKeyframe {
                dumpStarted = true
                dump.write(MediaUtils.annexB(parameterSets: format))
            }
            if dumpStarted, let annexB = try? MediaUtils.annexB(frame: frame.data, nalLengthSize: format.nalLengthSize) {
                dump.write(annexB)
            }
        }

        guard let decoder else { return }
        do {
            let sample = try MediaUtils.sampleBuffer(for: frame, format: desc, displayImmediately: false)
            let start = MediaUtils.hostTimeMicros
            let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                [weak self] status, _, imageBuffer, _, _ in
                guard let self else { return }
                self.counterLock.lock()
                if status == noErr, imageBuffer != nil {
                    self.decoded += 1
                    self.decodeLatencySum += Double(MediaUtils.hostTimeMicros - start) / 1000
                } else {
                    self.decodeErrors += 1
                    if self.lastDecodeError != status { remoteLog("viewer", "decode failed: \(status), keyframe \(frame.isKeyframe), \(frame.data.count) bytes") }
                }
                self.lastDecodeError = status
                self.counterLock.unlock()
            }
            if status != noErr {
                counterLock.lock(); decodeErrors += 1; counterLock.unlock()
                client.requestKeyframe()
            }
        } catch {
            remoteLog("viewer", "sample buffer: \(error)")
        }
    }

    private func makeDecoder(_ desc: CMVideoFormatDescription) {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: desc, decoderSpecification: nil,
                                                  imageBufferAttributes: nil, outputCallback: nil,
                                                  decompressionSessionOut: &session)
        if status == noErr, let session {
            decoder = session
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            remoteLog("viewer", "decoder ready \(dims.width)x\(dims.height)")
        } else {
            remoteLog("viewer", "VTDecompressionSessionCreate failed \(status)")
        }
    }

    /// Moves the host's pointer in a small circle around the screen centre for 3 seconds.
    private func runDemoInput() {
        remoteLog("viewer", "demo input: moving the host mouse in a circle for 3 s")
        let steps = 180
        for i in 0...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) / 60) { [client] in
                let a = Double(i) / Double(steps) * 2 * .pi
                client.send(.mouseMove(x: 0.5 + 0.1 * cos(a), y: 0.5 + 0.1 * sin(a)))
            }
        }
    }

    private func finish() {
        client.queue.async {
            if let decoder = self.decoder { VTDecompressionSessionWaitForAsynchronousFrames(decoder) }
            self.counterLock.lock()
            let (r, d, e, lat) = (self.received, self.decoded, self.decodeErrors, self.decodeLatencySum)
            self.counterLock.unlock()
            try? self.dump?.synchronize()
            remoteLog("viewer", "summary: received \(r) frames, decoded \(d), decode errors \(e)"
                      + (d > 0 ? String(format: ", avg decode %.2f ms", lat / Double(d)) : ""))
            exit(d > 0 && e == 0 ? 0 : 1)
        }
    }
}
