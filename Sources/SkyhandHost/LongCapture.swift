import CoreGraphics
import Foundation
import RemoteProtocol

/// "Long screenshot": scrolls the selected part down page by page, stitches the pages into one tall
/// image where they overlap, and reads its text.
enum LongCapture {
    struct Result { var image: CGImage; var text: String; var pages: Int }

    static let maxPages = 20
    static let maxHeight = 24_000

    static func run(displayIndex: Int, rect: NormRect) async throws -> Result {
        let displays = try await ScreenCaptureSource.displays()
        guard displays.indices.contains(displayIndex) else { throw ScreenText.Failure(String(localized: "Display not found")) }
        let bounds = CGDisplayBounds(displays[displayIndex].displayID)   // points, global
        let center = CGPoint(x: bounds.minX + (rect.x + rect.width / 2) * bounds.width,
                             y: bounds.minY + (rect.y + rect.height / 2) * bounds.height)
        let visiblePoints = rect.height * bounds.height
        let target = 0.5                                   // aim to move half a page each step
        var amount = max(30, visiblePoints * target)       // scroll points we ask for (adapted as we learn)
        let pxPerPoint = Double(try await ScreenText.capture(displayIndex: displayIndex, rect: rect).height) / visiblePoints
        var misses = 0

        var pages: [CGImage] = [try await ScreenText.capture(displayIndex: displayIndex, rect: rect)]
        var offsets: [Int] = [0]   // y of each page in the stitched image
        var total = pages[0].height
        while pages.count < maxPages, total < maxHeight {
            scroll(at: center, points: amount)
            try await Task.sleep(nanoseconds: 450_000_000)
            let next = try await ScreenText.capture(displayIndex: displayIndex, rect: rect)
            let prev = pages.last!
            guard let shift = Self.shift(from: prev, to: next) else {
                // Moved more than a page (no overlap): go back and try a smaller step.
                misses += 1
                scroll(at: center, points: -amount)
                try await Task.sleep(nanoseconds: 450_000_000)
                amount /= 2.5
                if misses > 3 || amount < 8 { break }
                continue
            }
            if shift < 4 { break }                                               // didn't move: the end
            offsets.append(offsets.last! + shift)
            pages.append(next)
            total = offsets.last! + next.height
            // Learn how far one asked-for point really scrolls in this app.
            let moved = Double(shift) / pxPerPoint
            if moved > 2 { amount = min(visiblePoints * 0.8, max(10, amount * (visiblePoints * target) / moved)) }
        }
        let image = try stitch(pages, offsets: offsets, height: total)
        return Result(image: image, text: try readTall(image), pages: pages.count)
    }

    private static func scroll(at p: CGPoint, points: Double) {
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        // Several small steps scroll more reliably than one big jump.
        // Continuous (trackpad-style) pixel scrolling: no wheel acceleration, so the distance is predictable.
        let steps = 8
        for _ in 0..<steps {
            guard let e = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 1,
                                  wheel1: Int32((-points / Double(steps)).rounded()), wheel2: 0, wheel3: 0) else { continue }
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.post(tap: .cghidEventTap)
            usleep(12_000)
        }
    }

    // MARK: Matching pages

    /// Each row reduced to 24 gray averages.
    private static func rowProfile(_ img: CGImage) -> (rows: [[Int16]], width: Int) {
        let w = 24, h = img.height
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .medium
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        // CGContext rows are bottom-up in memory order of drawing? Bitmap contexts store top row first.
        return ((0..<h).map { r in (0..<w).map { Int16(px[r * w + $0]) } }, w)
    }

    /// How far the content moved up between two pages (in pixels), or nil if they don't overlap.
    static func shift(from a: CGImage, to b: CGImage) -> Int? {
        guard a.height == b.height, a.width == b.width else { return nil }
        let pa = rowProfile(a).rows, pb = rowProfile(b).rows
        let h = pa.count
        if zip(pa, pb).allSatisfy({ $0 == $1 }) { return 0 }
        let minOverlap = max(24, h / 6)
        var best: (d: Int, score: Double)?
        let step = h > 1200 ? 2 : 1
        for d in stride(from: 1, through: h - minOverlap, by: step) {
            // Page b's top rows should equal page a's rows from d down.
            var sum = 0, n = 0
            var r = 0
            while r < h - d {
                for c in 0..<pa[r].count { sum += abs(Int(pa[r + d][c]) - Int(pb[r][c])) }
                n += pa[r].count
                r += 3
            }
            let score = Double(sum) / Double(max(n, 1))
            if best == nil || score < best!.score { best = (d, score) }
        }
        guard let b = best, b.score < 6 else { return nil }
        return b.d
    }

    private static func stitch(_ pages: [CGImage], offsets: [Int], height: Int) throws -> CGImage {
        let w = pages[0].width
        guard let ctx = CGContext(data: nil, width: w, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ScreenText.Failure(String(localized: "Couldn't stitch the images")) }
        // Later pages drawn last; CoreGraphics y goes up from the bottom.
        for (img, y) in zip(pages, offsets) {
            ctx.draw(img, in: CGRect(x: 0, y: height - y - img.height, width: w, height: img.height))
        }
        guard let out = ctx.makeImage() else { throw ScreenText.Failure(String(localized: "Couldn't stitch the images")) }
        return out
    }

    /// OCR a tall image in overlapping slices, dropping lines repeated across the seams.
    private static func readTall(_ image: CGImage) throws -> String {
        let slice = 1400, overlap = 160
        var lines: [String] = []
        var y = 0
        while y < image.height {
            let h = min(slice, image.height - y)
            guard let part = image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: h)) else { break }
            let new = try ScreenText.recognize(ScreenText.upscaled(part)).split(separator: "\n").map(String.init)
            // Skip the lines we already have at the end (the overlap).
            var skip = 0
            for k in stride(from: min(6, new.count, lines.count), through: 1, by: -1)
            where Array(lines.suffix(k)) == Array(new.prefix(k)) { skip = k; break }
            if skip == 0, let first = new.first, lines.suffix(3).contains(first) { skip = 1 }
            lines.append(contentsOf: new.dropFirst(skip))
            if y + h >= image.height { break }
            y += slice - overlap
        }
        return lines.joined(separator: "\n")
    }
}
