import AppKit
import ApplicationServices
import CoreMedia
import CoreVideo
import Foundation
import RemoteProtocol
import ScreenCaptureKit

/// The Mac's windows, as the window picker, the Agent Bridge and Live Preview need them.
enum WindowCatalog {
    struct Entry {
        var info: MacWindow
        var pid: pid_t
        /// Global points, top-left origin (CGWindowList coordinates).
        var frame: CGRect
    }

    /// Normal app windows on screen, front to back. Leaves out Skyhand's own windows, tiny ones and the menu bar.
    static func onScreen() -> [Entry] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[CFString: Any]] else { return [] }
        let me = getpid()
        return list.compactMap { w in
            guard (w[kCGWindowLayer] as? Int) == 0,
                  let id = w[kCGWindowNumber] as? UInt32,
                  let pid = w[kCGWindowOwnerPID] as? pid_t, pid != me,
                  (w[kCGWindowAlpha] as? Double ?? 1) > 0.05,
                  let b = w[kCGWindowBounds] as? [String: CGFloat] else { return nil }
            let frame = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard frame.width >= 120, frame.height >= 80 else { return nil }
            let app = NSRunningApplication(processIdentifier: pid)
            let owner = w[kCGWindowOwnerName] as? String ?? app?.localizedName ?? "?"
            let info = MacWindow(id: id, app: owner, bundleID: app?.bundleIdentifier, title: w[kCGWindowName] as? String ?? "",
                                  width: Int(frame.width), height: Int(frame.height))
            return Entry(info: info, pid: pid, frame: frame)
        }
    }

    static func entry(_ id: UInt32) -> Entry? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[CFString: Any]],
              let w = list.first, let pid = w[kCGWindowOwnerPID] as? pid_t,
              let b = w[kCGWindowBounds] as? [String: CGFloat] else { return nil }
        let frame = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
        let app = NSRunningApplication(processIdentifier: pid)
        let info = MacWindow(id: id, app: w[kCGWindowOwnerName] as? String ?? app?.localizedName ?? "?",
                              bundleID: app?.bundleIdentifier, title: w[kCGWindowName] as? String ?? "",
                              width: Int(frame.width), height: Int(frame.height))
        return Entry(info: info, pid: pid, frame: frame)
    }

    /// Where it is now (it may have moved), in global points; nil once it's gone.
    static func frame(_ id: UInt32) -> CGRect? { entry(id)?.frame }

    /// The window an agent runs in: the first process up its parent chain that owns a window
    /// (Terminal, iTerm, Ghostty, VS Code, the Claude app…). Among that app's windows, the one whose
    /// title names the project, else the frontmost.
    static func window(forProcessChain pids: [pid_t], project: String) -> Entry? {
        let all = onScreen()
        for pid in pids {
            let owned = all.filter { $0.pid == pid }
            guard !owned.isEmpty else { continue }
            let p = project.lowercased()
            if !p.isEmpty, let named = owned.first(where: { $0.info.title.lowercased().contains(p) }) { return named }
            return owned.first
        }
        // Editors run the terminal in a helper process (VS Code, Cursor): match the app by bundle.
        for pid in pids {
            guard let app = NSRunningApplication(processIdentifier: pid), let bundle = app.bundleIdentifier else { continue }
            let owned = all.filter { $0.info.bundleID == bundle }
            if let first = owned.first { return first }
        }
        return nil
    }

    // MARK: Pictures

    /// A picture of one window (even when covered by others), at most `maxWidth` pixels wide, as JPEG.
    static func picture(_ id: UInt32, maxWidth: Int, quality: Double = 0.7) async -> Data? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { $0.windowID == id }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = Double(filter.pointPixelScale)
        let w = Double(window.frame.width) * scale, h = Double(window.frame.height) * scale
        let f = min(1, Double(maxWidth) / max(1, w))
        config.width = max(2, Int(w * f))
        config.height = max(2, Int(h * f))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        return jpeg(image, quality: quality)
    }

    static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    /// The window list with small previews, for the phone's window picker.
    static func listWithPreviews(limit: Int = 24) async -> [MacWindow] {
        var out: [MacWindow] = []
        for e in onScreen().prefix(limit) {
            var info = e.info
            info.thumbnail = await picture(e.info.id, maxWidth: 360, quality: 0.6)
            out.append(info)
        }
        return out
    }

    // MARK: Bringing a window forward

    /// Brings the window to the front (un-minimised, raised, its app active), matched to the Accessibility
    /// window with the same frame. Any thread (Accessibility calls time out after 0.3 s).
    static func raise(_ id: UInt32) {
        guard let e = entry(id), let app = NSRunningApplication(processIdentifier: e.pid) else { return }
        app.unhide()
        let axApp = AXUIElementCreateApplication(e.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.3)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
           let windows = value as? [AXUIElement] {
            let match = windows.first { w in
                guard let f = axFrame(w) else { return false }
                return abs(f.minX - e.frame.minX) < 2 && abs(f.minY - e.frame.minY) < 2
                    && abs(f.width - e.frame.width) < 2 && abs(f.height - e.frame.height) < 2
            } ?? windows.first { w in
                var t: CFTypeRef?
                AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
                return !e.info.title.isEmpty && (t as? String) == e.info.title
            }
            if let w = match {
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
        }
        if !app.isActive { app.activate() }
    }

    /// The front window of the front app, as the user sees it.
    static func isFront(_ id: UInt32) -> Bool { onScreen().first?.info.id == id }

    private static func axFrame(_ w: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size, CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
        AXValueGetValue(size as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }
}

// MARK: - Live Preview: one window as the video source

/// Streams one window (even when other windows cover it). When the window is resized, `onResize` fires so
/// the session can restart at the new size; when it closes, the stream stops with an error.
final class WindowCaptureSource: NSObject, FrameSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    let pointSize: CGSize
    let displayID: CGDirectDisplayID?
    let info: MacWindow
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    var onStopped: ((Error?) -> Void)?
    /// The window changed size (called once; the session should restart).
    var onResize: (() -> Void)?

    private let window: SCWindow
    private let fps: Int
    private var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "skyhand.window-capture", qos: .userInteractive)
    private var lastBuffer: CVPixelBuffer?
    private var watchTimer: DispatchSourceTimer?
    private let frameLock = NSLock()
    private var currentFrame: CGRect

    init(windowID: UInt32, scale: Double, fps: Int) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == windowID }),
              let entry = WindowCatalog.entry(windowID) else {
            throw OptionError(String(localized: "That window is no longer open"))
        }
        self.window = window
        self.info = entry.info
        self.fps = fps
        let frame = entry.frame
        currentFrame = frame
        let screen = NSScreen.screens.first { $0.frame.intersects(Self.appKitRect(frame)) }
        let backing = Double(screen?.backingScaleFactor ?? 2)
        // Never more than 4K wide/tall: the encoder's limit, and plenty for one window.
        let limit = min(1, 3840 / max(1, Double(frame.width) * backing * scale), 2400 / max(1, Double(frame.height) * backing * scale))
        pixelWidth = max(64, Int(Double(frame.width) * backing * scale * limit) & ~1)
        pixelHeight = max(64, Int(Double(frame.height) * backing * scale * limit) & ~1)
        pointSize = frame.size
        displayID = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        super.init()
    }

    /// CGWindowList rects have a top-left origin; NSScreen frames a bottom-left one.
    private static func appKitRect(_ r: CGRect) -> CGRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    /// Where input should land now (the window may have moved).
    var inputRect: CGRect {
        frameLock.lock(); defer { frameLock.unlock() }
        return currentFrame
    }

    func start() async throws {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = pixelWidth
        config.height = pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.queueDepth = 5
        config.showsCursor = true
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try await stream.startCapture()
        self.stream = stream
        startWatching()
        remoteLog("capture", "started window \(info.id) (\(info.app)) \(pixelWidth)x\(pixelHeight) @\(fps)fps")
    }

    /// Follow the window: where it is (for input), and whether it was resized.
    private func startWatching() {
        let t = DispatchSource.makeTimerSource(queue: sampleQueue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        let original = pointSize
        t.setEventHandler { [weak self] in
            guard let self, let frame = WindowCatalog.frame(self.info.id) else { return }
            self.frameLock.lock(); self.currentFrame = frame; self.frameLock.unlock()
            if abs(frame.width - original.width) > 4 || abs(frame.height - original.height) > 4 {
                self.watchTimer?.cancel()
                self.watchTimer = nil
                remoteLog("capture", "window \(self.info.id) resized to \(Int(frame.width))x\(Int(frame.height)) pt")
                self.onResize?()
            }
        }
        t.resume()
        watchTimer = t
    }

    func stop() async {
        watchTimer?.cancel()
        watchTimer = nil
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
        sampleQueue.async { self.lastBuffer = nil }
        remoteLog("capture", "stopped window \(info.id)")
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
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer
        else { return }
        lastBuffer = pixelBuffer
        onFrame?(pixelBuffer, sampleBuffer.presentationTimeStamp)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        remoteLog("capture", "window stream stopped: \(error.localizedDescription)")
        onStopped?(error)
    }
}
