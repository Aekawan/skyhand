import CoreGraphics
import CoreText
import ImageIO
import Foundation
import RemoteProtocol
import ScreenCaptureKit

/// Reads the text in part of a display: a full-resolution screenshot (not the compressed video), then
/// Vision OCR in Thai + English.
enum ScreenText {
    /// Where a part of what the phone shows is on the Mac's displays. With one window on the phone (Live
    /// Preview) the part is measured in that window, not in the display.
    static func place(_ rect: NormRect, displayIndex: Int, windowID: UInt32?) async throws -> (display: Int, rect: NormRect) {
        guard let windowID else { return (displayIndex, rect) }
        guard let window = WindowCatalog.frame(windowID) else { throw Failure(String(localized: "That window is no longer open")) }
        let displays = try await ScreenCaptureSource.displays().map(\.frame)
        let center = CGPoint(x: window.midX, y: window.midY)
        guard let i = displays.firstIndex(where: { $0.contains(center) }) ?? displays.firstIndex(where: { $0.intersects(window) }) else {
            throw Failure(String(localized: "Display not found"))
        }
        return (i, convert(rect, window: window, display: displays[i]))
    }

    static func convert(_ r: NormRect, window w: CGRect, display d: CGRect) -> NormRect {
        let part = CGRect(x: w.minX + r.x * w.width, y: w.minY + r.y * w.height, width: r.width * w.width, height: r.height * w.height)
            .intersection(d)
        guard !part.isNull else { return NormRect(x: 0, y: 0, width: 0, height: 0) }
        return NormRect(x: (part.minX - d.minX) / d.width, y: (part.minY - d.minY) / d.height,
                        width: part.width / d.width, height: part.height / d.height)
    }

    /// For somebody who is waiting: fails at once when macOS has cleaned the reader away (the iPhone then reads
    /// the picture itself), and prepares it again meanwhile.
    static func recognize(displayIndex: Int, rect: NormRect) async throws -> String {
        let image = upscaled(try await capture(displayIndex: displayIndex, rect: rect))
        do { return try recognize(image, patient: false) } catch {
            DispatchQueue.global(qos: .utility).async { warmUp() }
            throw error
        }
    }

    /// Full-resolution pixels of part of a display.
    static func capture(displayIndex: Int, rect: NormRect, showsCursor: Bool = false) async throws -> CGImage {
        let displays = try await ScreenCaptureSource.displays()
        guard displays.indices.contains(displayIndex) else { throw Failure(String(localized: "Display not found")) }
        let display = displays[displayIndex]
        let (pw, ph) = ScreenCaptureSource.nativePixelSize(of: display)
        let config = SCStreamConfiguration()
        config.width = pw
        config.height = ph
        config.showsCursor = showsCursor
        let filter = await ScreenCaptureSource.filter(display)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

        let w = Double(image.width), h = Double(image.height)
        let crop = CGRect(x: max(0, rect.x) * w, y: max(0, rect.y) * h,
                          width: min(1, rect.width) * w, height: min(1, rect.height) * h).integral
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard crop.width >= 4, crop.height >= 4, let part = image.cropping(to: crop) else {
            throw Failure(String(localized: "The selected area is too small"))
        }
        return part
    }

    /// PNG (sharp text); JPEG if the PNG would be very large.
    static func encode(_ image: CGImage) -> Data? {
        func write(_ type: String, _ props: [CFString: Any]) -> Data? {
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, type as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, image, props as CFDictionary)
            return CGImageDestinationFinalize(dest) ? out as Data : nil
        }
        if let png = write("public.png", [:]), png.count < 6_000_000 { return png }
        return write("public.jpeg", [kCGImageDestinationLossyCompressionQuality: 0.85])
    }

    static func upscaled(_ image: CGImage) -> CGImage { TextReading.upscaled(image) }

    /// - Parameter patient: see `TextReading.read`.
    static func recognize(_ image: CGImage, patient: Bool = true) throws -> String {
        do {
            return try TextReading.read(image, patient: patient) { remoteLog("text", "macOS could not read the screen: \($0)") }
        } catch {
            throw Failure(String(localized: "The Mac couldn’t read the text just now. Try again in a moment."))
        }
    }

    private static let warming = NSLock()
    nonisolated(unsafe) private static var busy = false

    /// Reads one drawn line, so that a reader macOS has cleaned away is ready again before somebody needs it.
    /// Does nothing while an earlier call is still at it.
    static func warmUp() {
        guard warming.withLock({ let free = !busy; busy = true; return free }) else { return }
        defer { warming.withLock { busy = false } }
        guard let c = CGContext(data: nil, width: 600, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let font = CTFontCreateUIFontForLanguage(.system, 48, "th" as CFString) else { return }
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 600, height: 120))
        c.textPosition = CGPoint(x: 30, y: 40)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "สวัสดี Hello 14", attributes: [.init(kCTFontAttributeName as String): font])), c)
        if let image = c.makeImage() { _ = try? recognize(image) }
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }
}
