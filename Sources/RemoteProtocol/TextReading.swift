import CoreGraphics
import Foundation
import Vision

/// Reads the text in a picture of the Mac's screen. The Mac does it; when it can't, the iPhone does.
public enum TextReading {
    /// - Parameters:
    ///   - patient: Short of disk space, macOS deletes the prepared text reader from a running program's caches,
    ///     and every reading after that fails. One reading on the processor alone usually prepares it again, but
    ///     takes about 20 seconds. Pass false when somebody is waiting and there is another way.
    ///   - onProblem: Told the system's error, never what is in the picture.
    public static func read(_ image: CGImage, patient: Bool, onProblem: (String) -> Void = { _ in }) throws -> String {
        var failure: Error?
        for onProcessor in patient ? [false, true] : [false] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["th-TH", "en-US"]
            request.usesLanguageCorrection = true
            if onProcessor {
                for (stage, devices) in (try? request.supportedComputeStageDevices) ?? [:] {
                    if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) { request.setComputeDevice(cpu, for: stage) }
                }
            }
            do {
                try VNImageRequestHandler(cgImage: image).perform([request])
                return lines((request.results ?? []).compactMap { o in o.topCandidates(1).first.map { (o.boundingBox, $0.string) } })
            } catch {
                failure = error
                onProblem((onProcessor ? "on the processor: " : "") + String("\(error)".prefix(200)))
            }
        }
        throw failure ?? CancellationError()
    }

    /// Whether this device can read Thai (iPhone: from iOS 18).
    public static var readsThai: Bool {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return ((try? request.supportedRecognitionLanguages()) ?? []).contains("th-TH")
    }

    /// Groups into lines (Vision's boxes are bottom-left based), then left → right.
    static func lines(_ items: [(CGRect, String)]) -> String {
        var lines: [(midY: Double, height: Double, parts: [(Double, String)])] = []
        for (box, s) in items.sorted(by: { $0.0.midY > $1.0.midY }) {
            if let i = lines.firstIndex(where: { abs($0.midY - box.midY) < max($0.height, box.height) * 0.5 }) {
                lines[i].parts.append((box.minX, s))
            } else {
                lines.append((box.midY, box.height, [(box.minX, s)]))
            }
        }
        return lines.map { $0.parts.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " ") }.joined(separator: "\n")
    }

    /// Vision reads small UI text (and Thai marks above/below the line) better when it's bigger.
    public static func upscaled(_ image: CGImage) -> CGImage {
        let factor = image.width < 1600 ? 2 : 1
        guard factor > 1, let ctx = CGContext(data: nil, width: image.width * factor, height: image.height * factor,
                                              bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width * factor, height: image.height * factor))
        return ctx.makeImage() ?? image
    }
}
