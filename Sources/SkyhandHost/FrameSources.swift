import AppKit
import CoreMedia
import CoreVideo
import Foundation
import RemoteProtocol
import ScreenCaptureKit

/// Something that produces pixel buffers to encode.
protocol FrameSource: AnyObject {
    var pixelWidth: Int { get }
    var pixelHeight: Int { get }
    var pointSize: CGSize { get }
    /// Display whose coordinate space input events map to (nil = main display).
    var displayID: CGDirectDisplayID? { get }
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)? { get set }
    var onStopped: ((Error?) -> Void)? { get set }
    func start() async throws
    func stop() async
    /// Re-deliver the most recent frame (a static screen produces no new frames,
    /// but a newly connected client still needs a keyframe).
    func repeatLastFrame()
}

private func even(_ v: Double) -> Int { max(2, Int(v) & ~1) }

// MARK: - ScreenCaptureKit

final class ScreenCaptureSource: NSObject, FrameSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    let pointSize: CGSize
    let displayID: CGDirectDisplayID?
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    var onStopped: ((Error?) -> Void)?

    private let display: SCDisplay
    private let fps: Int
    private var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "skyhand.capture", qos: .userInteractive)
    private var lastBuffer: CVPixelBuffer? // only touched on sampleQueue

    /// The whole display except this app's own windows (the privacy curtain, the menu bar item).
    static func filter(_ display: SCDisplay) async -> SCContentFilter {
        if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
           let me = content.applications.first(where: { $0.processID == getpid() }) {
            return SCContentFilter(display: display, excludingApplications: [me], exceptingWindows: [])
        }
        return SCContentFilter(display: display, excludingWindows: [])
    }

    /// macOS draws nothing at all: usually it makes up a display when none is connected.
    struct NoDisplay: Error {}

    static func displays() async throws -> [SCDisplay] {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays
    }

    /// Displays with the names macOS shows (e.g. "Built-in Retina Display", "DELL U2723QE").
    static func displayInfos() async throws -> [DisplayInfo] {
        let displays = try await Self.displays()
        let names: [CGDirectDisplayID: String] = await MainActor.run {
            var out: [CGDirectDisplayID: String] = [:]
            for s in NSScreen.screens {
                if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    out[n.uint32Value] = s.localizedName
                }
            }
            return out
        }
        return displays.enumerated().map { i, d in
            DisplayInfo(index: i, name: names[d.displayID] ?? String(localized: "Display \(i + 1)"), width: d.width, height: d.height,
                        isMain: d.displayID == CGMainDisplayID())
        }
    }

    static func nativePixelSize(of display: SCDisplay) -> (Int, Int) {
        if let mode = CGDisplayCopyDisplayMode(display.displayID) {
            return (mode.pixelWidth, mode.pixelHeight)
        }
        return (display.width * 2, display.height * 2)
    }

    init(displayIndex: Int, scale: Double, fps: Int) async throws {
        let displays = try await Self.displays()
        guard !displays.isEmpty else { throw NoDisplay() }
        guard displayIndex < displays.count else {
            throw OptionError("display \(displayIndex) not found (\(displays.count) available)")
        }
        let display = displays[displayIndex]
        let (pw, ph) = Self.nativePixelSize(of: display)
        self.display = display
        self.displayID = display.displayID
        self.fps = fps
        self.pixelWidth = even(Double(pw) * scale)
        self.pixelHeight = even(Double(ph) * scale)
        self.pointSize = CGSize(width: display.width, height: display.height)
        super.init()
    }

    func start() async throws {
        let filter = await Self.filter(display)
        let config = SCStreamConfiguration()
        config.width = pixelWidth
        config.height = pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        // NV12 video range: what the hardware encoder consumes natively (no extra conversion).
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.queueDepth = 5
        config.showsCursor = true
        config.capturesAudio = false

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try await stream.startCapture()
        self.stream = stream
        remoteLog("capture", "started display \(display.displayID) \(pixelWidth)x\(pixelHeight) @\(fps)fps")
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
        sampleQueue.async { self.lastBuffer = nil }
        remoteLog("capture", "stopped")
    }

    func repeatLastFrame() {
        sampleQueue.async {
            guard let buffer = self.lastBuffer else { return }
            self.onFrame?(buffer, CMClockGetTime(CMClockGetHostTimeClock()))
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete, // .idle = nothing changed on screen
              let pixelBuffer = sampleBuffer.imageBuffer
        else { return }
        lastBuffer = pixelBuffer
        onFrame?(pixelBuffer, sampleBuffer.presentationTimeStamp)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        remoteLog("capture", "stream stopped: \(error.localizedDescription)")
        onStopped?(error)
    }
}

// MARK: - Synthetic test pattern (no Screen Recording permission needed)

final class TestPatternSource: FrameSource, @unchecked Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    var pointSize: CGSize { CGSize(width: pixelWidth, height: pixelHeight) }
    let displayID: CGDirectDisplayID? = nil
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    var onStopped: ((Error?) -> Void)?

    private let fps: Int
    private let queue = DispatchQueue(label: "skyhand.testpattern", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var frameIndex = 0
    private var last: CVPixelBuffer?

    init(width: Int, height: Int, fps: Int) {
        pixelWidth = even(Double(width))
        pixelHeight = even(Double(height))
        self.fps = fps
    }

    func start() async throws {
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: pixelWidth,
            kCVPixelBufferHeightKey: pixelHeight,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let pool else { throw OptionError("pixel buffer pool: \(status)") }
        self.pool = pool
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / fps), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
        remoteLog("capture", "test pattern \(pixelWidth)x\(pixelHeight) @\(fps)fps")
    }

    func stop() async {
        timer?.cancel()
        timer = nil
    }

    func repeatLastFrame() {
        queue.async {
            if let last = self.last { self.onFrame?(last, CMClockGetTime(CMClockGetHostTimeClock())) }
        }
    }

    private func tick() {
        guard let pool else { return }
        var pb: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let pb else { return }
        draw(into: pb, frame: frameIndex)
        frameIndex += 1
        last = pb
        onFrame?(pb, CMClockGetTime(CMClockGetHostTimeClock()))
    }

    /// Vertical gradient + a bar that sweeps across once per second + a blinking corner block.
    private func draw(into pb: CVPixelBuffer, frame: Int) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let w = pixelWidth, h = pixelHeight
        let barWidth = max(8, w / 16)
        let barX = (frame % fps) * (w - barWidth) / max(1, fps - 1)
        let block = max(16, h / 10)
        let blink = (frame / (fps / 2 == 0 ? 1 : fps / 2)) % 2 == 0
        for y in 0..<h {
            let row = base.advanced(by: y * bpr)
            let shade = UInt32(40 + 120 * y / h)
            var bg: UInt32 = 0xFF00_0000 | shade << 16 | UInt32(30) << 8 | (200 - shade / 2)  // BGRA little-endian → ARGB value
            memset_pattern4(row, &bg, w * 4)
            var bar: UInt32 = 0xFFFF_FFFF
            memset_pattern4(row.advanced(by: barX * 4), &bar, barWidth * 4)
            if y < block {
                var corner: UInt32 = blink ? 0xFFFF_3030 : 0xFF30_FF30
                memset_pattern4(row, &corner, block * 4)
            }
        }
    }
}
