import CoreGraphics
import Foundation
import RemoteProtocol

/// Watches parts of the screen (e.g. a build log or a progress bar) and notifies the phone once a part
/// changes and then settles: "the watched area changed" with the text now in it.
final class ScreenWatch: @unchecked Sendable {
    private struct Watch {
        var rect: NormRect; var display: Int; var label: String; var words: [String] = []
        var baseline: [UInt8]?; var changedAt: Date?; var last: [UInt8]?; var started = Date()
    }
    private let queue = DispatchQueue(label: "skyhand.watch")
    private var watches: [String: Watch] = [:]
    private var timer: DispatchSourceTimer?
    private var busy = false
    private let stateDirectory: URL
    /// Number of active watches changed (called on the watch queue).
    var onCount: ((Int) -> Void)?

    init(stateDirectory: URL) { self.stateDirectory = stateDirectory }

    func start(id: String, rect: NormRect, display: Int, label: String, untilText: String?) {
        let words = (untilText ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        queue.async {
            self.watches[id] = Watch(rect: rect, display: display, label: label, words: words)
            remoteLog("watch", "watching \"\(label)\" (\(self.watches.count) active)")
            self.ensureTimer()
            self.onCount?(self.watches.count)
        }
    }

    func stop(id: String?) {
        queue.async {
            if let id { self.watches[id] = nil } else { self.watches.removeAll() }
            self.onCount?(self.watches.count)
        }
    }

    func count(_ done: @escaping (Int) -> Void) { queue.async { done(self.watches.count) } }

    private func ensureTimer() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        guard !busy else { return }
        if watches.isEmpty { timer?.cancel(); timer = nil; return }
        busy = true
        let snapshot = watches
        Task {
            var samples: [String: ([UInt8], CGImage)] = [:]
            for (id, w) in snapshot {
                if let img = try? await ScreenText.capture(displayIndex: w.display, rect: w.rect) {
                    samples[id] = (Self.signature(img), img)
                }
            }
            self.queue.async { self.evaluate(samples) }
        }
    }

    private func evaluate(_ samples: [String: ([UInt8], CGImage)]) {
        busy = false
        for (id, (sig, img)) in samples {
            guard var w = watches[id] else { continue }
            defer { if watches[id] != nil { watches[id] = w } }
            if Date().timeIntervalSince(w.started) > 6 * 3600 { watches[id] = nil; continue }
            if !w.words.isEmpty {
                // Keyword mode: OCR only when the picture changed since the last look.
                if let last = w.last, Self.diff(last, sig) < 0.0005, w.baseline != nil { continue }
                w.baseline = sig
                w.last = sig
                let text = (try? ScreenText.recognize(ScreenText.upscaled(img))) ?? ""
                let lower = text.lowercased()
                if let hit = w.words.first(where: { lower.contains($0) }) {
                    let line = text.split(separator: "\n").first { $0.lowercased().contains(hit) }.map(String.init) ?? text
                    let n = HostNotification(title: String(localized: "Found \"\(hit)\" · \(w.label)"), body: String(line.prefix(300)), source: "watch")
                    try? NotifyInbox.post(n, stateDirectory: stateDirectory)
                    remoteLog("watch", "\"\(w.label)\" found \(hit)")
                    watches[id] = nil
                    onCount?(watches.count)
                }
                continue
            }
            guard let base = w.baseline else { w.baseline = sig; w.last = sig; continue }
            if w.changedAt == nil {
                if Self.diff(base, sig) > 0.002 { w.changedAt = Date() }
            } else if let last = w.last, Self.diff(last, sig) < 0.001,
                      Date().timeIntervalSince(w.changedAt!) >= 3 {
                // Changed, and now steady for a moment: report it.
                let text = (try? ScreenText.recognize(ScreenText.upscaled(img))) ?? ""
                let body = text.isEmpty ? String(localized: "Tap to see the Mac screen") : String(text.suffix(300))
                let n = HostNotification(title: String(localized: "\(w.label) changed"), body: body, source: "watch")
                try? NotifyInbox.post(n, stateDirectory: stateDirectory)
                remoteLog("watch", "\"\(w.label)\" changed")
                watches[id] = nil
                onCount?(watches.count)
                continue
            }
            w.last = sig
        }
    }

    /// 96×96 grayscale thumbnail (enough to see one line of small text change).
    static func signature(_ image: CGImage) -> [UInt8] {
        let n = 96
        var px = [UInt8](repeating: 0, count: n * n)
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        return px
    }

    /// Fraction of thumbnail pixels that clearly changed.
    static func diff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        var changed = 0
        for i in a.indices where abs(Int(a[i]) - Int(b[i])) > 40 { changed += 1 }
        return Double(changed) / Double(a.count)
    }
}
