import Photos
import RemoteProtocol
import SwiftUI

enum OCRState: Equatable {
    enum Purpose: Equatable { case copy, translate, ask }
    case idle, selecting
    /// A box is drawn: normalized on the Mac screen, and where it is in the window.
    case selected(NormRect, CGRect)
    case reading(Purpose)
    case working(String)
    case result(String, translate: Bool)
    /// Reading didn't work, and why; nil: it worked, but there is no text in that part.
    case failed(String?)
}

enum SnapshotUse { case copy, save, read }

struct LongCaptureResult: Identifiable {
    let id = UUID()
    let image: UIImage?
    let data: Data?
    let text: String
    let pages: Int
}

/// A part of the Mac screen kept for reuse ("build log", "progress bar").
struct SavedSpot: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var name: String
    var rect: NormRect
    /// Words to wait for when watching (nil = any change).
    var until: String?

    private static let key = "savedSpots"
    static func load() -> [SavedSpot] {
        guard let d = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SavedSpot].self, from: d)) ?? []
    }
    static func store(_ spots: [SavedSpot]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(spots), forKey: key)
    }
}

extension OCRState {
    var isSelecting: Bool {
        switch self { case .selecting, .selected: return true; default: return false }
    }
    var busyText: String? {
        switch self {
        case .reading(.ask): return String(localized: "Reading text for the AI…")
        case .reading(.translate): return String(localized: "Reading text to translate…")
        case .reading: return String(localized: "Reading text…")
        case .working(let t): return t
        default: return nil
        }
    }
}

extension RemoteSession {
    func send(_ message: ServiceMessage) { clientForServices?.send(message) }

    func handleService(_ message: ServiceMessage) {
        switch message {
        case .ocrResult(let id, let text, let error):
            guard case .reading = ocr, id == readID else { return }
            if error != nil {
                // The Mac can't read just now (macOS cleans its text reader away when the disk is nearly full):
                // get that part as a picture and read it here.
                readProblem = error
                snapshotUse = .read
                send(.snapshotRequest(id: id, rect: readArea?.rect ?? NormRect(x: 0, y: 0, width: 1, height: 1)))
                return
            }
            finishReading(text, problem: nil)
        case .snapshotResult(let id, let data, let error):
            if id == readID {   // for reading; nobody waits for it any more after a cancel
                if case .reading = ocr { readHere(data, id: id) }
                return
            }
            guard case .working = ocr else { return }
            ocr = .idle
            guard let data, let image = UIImage(data: data) else {
                showToast(error ?? String(localized: "Couldn’t capture that area"))
                return
            }
            switch snapshotUse {
            case .read: break
            case .copy:
                UIPasteboard.general.image = image
                showToast(String(localized: "Image copied. Paste it in any app."))
            case .save:
                PHPhotoLibrary.shared().performChanges({
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }) { ok, _ in
                    Task { @MainActor in self.showToast(ok ? String(localized: "Saved to Photos") : String(localized: "Couldn’t save. Check Photos access.")) }
                }
            }
        case .watchState(let n):
            watchCount = n
        case .controlsState(let st):
            let before = macControls?.uncovered ?? 0
            macControls = st
            if let c = st.curtain { screenHidden = c }
            if let n = st.uncovered, n > before { showToast(String(localized: "One of the Mac’s screens can’t be hidden. Skyhand locked the Mac instead.")) }
        case .longCaptureResult(_, let data, let text, let pages, let error):
            guard case .working = ocr else { return }
            ocr = .idle
            if let error, data == nil { showToast(error); return }
            longCapture = LongCaptureResult(image: data.flatMap(UIImage.init(data:)), data: data,
                                            text: text ?? "", pages: pages)
        case .fileWriteAck:
            files.apply(message) { send($0) }
        case .fileListing, .fileData:
            files.apply(message) { send($0) }
        case .clipboardItems(let items):
            receiveClipboard(items)
        case .clipboardSkipped(let why):
            showToast(why)
        case .insertTextDone(let id, let error):
            let w = insertWaiters.removeValue(forKey: id)
            if let error { showToast(error) }
            w?(error == nil)
        default:
            if bridge.apply(message, session: self) { return }
        }
    }

    /// After every (re)connect: restore paused video and ask for what the screens show.
    func connectedServices() {
        if videoPaused { send(.video(on: false)) }
        if macSound, !withoutPicture { send(.audio(on: true)) }   // it comes with the screen
        send(.controlsRequest)
        if let w = pendingWindowID {
            pendingWindowID = nil
            selectWindow(w)
        }
    }

    /// `problem`: why nothing could be read; nil when reading worked, with or without finding text.
    private func finishReading(_ text: String?, problem: String?) {
        guard case .reading(let purpose) = ocr else { return }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            ocr = .failed(problem)
            return
        }
        switch purpose {
        case .copy: ocr = .result(text, translate: false)
        case .translate: ocr = .result(text, translate: true)
        case .ask:
            ocr = .idle
        }
    }

    private func readHere(_ data: Data?, id: String) {
        guard let data, let image = UIImage(data: data)?.cgImage else { return finishReading(nil, problem: readProblem) }
        let problem = readProblem
        Task.detached(priority: .userInitiated) {
            let text = try? TextReading.read(TextReading.upscaled(image), patient: false)
            // Without Thai, what this iPhone makes of a Thai text is nonsense; "nothing found" may be Thai too.
            let sure = text != nil && TextReading.readsThai
            await MainActor.run {
                guard self.readID == id else { return }
                self.finishReading(sure ? text : nil, problem: sure ? nil : problem)
            }
        }
    }

    func readText(in rect: NormRect, for purpose: OCRState.Purpose = .copy) {
        readArea = (rect, purpose)
        ocr = .reading(purpose)
        readID = UUID().uuidString
        send(.ocrRequest(id: readID, rect: rect))
    }

    func snapshot(_ rect: NormRect, _ use: SnapshotUse) {
        snapshotUse = use
        ocr = .working(use == .copy ? String(localized: "Copying image…") : String(localized: "Saving image…"))
        send(.snapshotRequest(id: UUID().uuidString, rect: rect))
    }

    func watch(_ rect: NormRect, label: String = String(localized: "Watched area"), until: String? = nil) {
        let words = until?.trimmingCharacters(in: .whitespacesAndNewlines)
        let until = (words?.isEmpty ?? true) ? nil : words
        send(.watchStart(id: UUID().uuidString, rect: rect, label: label, untilText: until))
        ocr = .idle
        showToast(until.map { String(localized: "Watching \(label). You’ll be notified when “\($0)” appears.") } ?? String(localized: "Watching \(label). You’ll be notified when it changes."))
    }

    func setControl(_ c: MacControl, _ v: Double) { send(.setControl(c, value: v)) }

    /// Dark Mac screen and keyboard so nobody nearby sees; the stream keeps working.
    func hideMacScreen() {
        let st = macControls
        beforeDark = (st?.brightness.flatMap { $0 > 0.02 ? $0 : nil } ?? 0.5, st?.keyboard)
        send(.setControl(.curtain, value: 1))
        send(.setControl(.keyboard, value: 0))
        send(.setControl(.brightness, value: 0))
        screenHidden = true
        showToast(String(localized: "Mac screen hidden. People at the Mac see black; your iPhone still sees everything."))
    }

    func showMacScreen() {
        let (b, k) = beforeDark ?? (0.5, nil)
        send(.setControl(.curtain, value: 0))
        send(.setControl(.brightness, value: b ?? 0.5))
        if let k { send(.setControl(.keyboard, value: k)) }
        screenHidden = false
        beforeDark = nil
        showToast(String(localized: "Everyone at the Mac can see its screens again."))
    }

    func captureLong(_ rect: NormRect) {
        ocr = .working(String(localized: "Scrolling and stitching… Don’t touch the screen yet."))
        send(.longCaptureRequest(id: UUID().uuidString, rect: rect))
    }

    func saveSpot(_ rect: NormRect, name: String, until: String? = nil) {
        let n = name.trimmingCharacters(in: .whitespaces)
        savedSpots.append(SavedSpot(name: n.isEmpty ? String(localized: "Spot \(savedSpots.count + 1)") : n, rect: rect, until: until))
        showToast(String(localized: "Saved “\(savedSpots.last!.name)”. Find it in the floating button."))
    }

    /// Hear the Mac's sound on the phone (remembered).
    func setMacSound(_ on: Bool) {
        macSound = on
        UserDefaults.standard.set(on, forKey: "macSound")
        send(.audio(on: on))
        if !on { audioPlayer.stop() }
    }

    func setVideoPaused(_ paused: Bool) {
        guard paused != videoPaused else { return }
        videoPaused = paused
        send(.video(on: !paused))
        if !paused { requestKeyframe() }
    }
}
