import AppKit
import AVFoundation
import RemoteClient
import RemoteMedia
import RemoteProtocol

/// Windowed viewer: renders with AVSampleBufferDisplayLayer (hardware decode, minimal buffering)
/// and optionally forwards mouse/keyboard to the host.
final class WindowViewer: NSObject, NSApplicationDelegate, NSWindowDelegate, @unchecked Sendable {
    private let options: ViewerOptions
    private let client: StreamClient
    private var window: NSWindow!
    private var videoView: VideoView!
    private var forwardItem: NSMenuItem!
    private var lastStats = StreamStats()

    init(options: ViewerOptions, client: StreamClient) {
        self.options = options
        self.client = client
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        videoView = VideoView(client: client)
        videoView.forwardInput = options.forwardInput
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.contentView = videoView
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(videoView)
        NSApp.activate()
        updateTitle()

        client.onConfig = { [weak self] config in
            DispatchQueue.main.async { self?.resize(for: config) }
        }
        client.onFrame = { [weak self] frame, _, desc, changed in
            guard let self else { return }
            do {
                let sample = try MediaUtils.sampleBuffer(for: frame, format: desc)
                DispatchQueue.main.async { self.videoView.enqueue(sample, flush: changed) }
            } catch {
                remoteLog("viewer", "sample buffer: \(error)")
            }
        }
        client.onStats = { [weak self] stats in
            DispatchQueue.main.async {
                self?.lastStats = stats
                self?.updateTitle()
            }
        }
        client.onClose = { reason in
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Disconnected"
                alert.informativeText = reason ?? "The host closed the connection."
                alert.runModal()
                NSApp.terminate(nil)
            }
        }
        client.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func resize(for config: StreamConfig) {
        videoView.config = config
        guard let screen = window.screen ?? NSScreen.main else { return }
        let maxSize = NSSize(width: screen.visibleFrame.width * 0.8, height: screen.visibleFrame.height * 0.8)
        let aspect = config.pointWidth / config.pointHeight
        var size = NSSize(width: min(config.pointWidth, maxSize.width), height: 0)
        size.height = size.width / aspect
        if size.height > maxSize.height {
            size.height = maxSize.height
            size.width = size.height * aspect
        }
        window.setContentSize(size)
        window.contentAspectRatio = NSSize(width: config.pointWidth, height: config.pointHeight)
        window.center()
    }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit SkyhandViewer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let streamItem = NSMenuItem()
        main.addItem(streamItem)
        let streamMenu = NSMenu(title: "Stream")
        forwardItem = NSMenuItem(title: "Forward Input to Host", action: #selector(toggleForward), keyEquivalent: "i")
        forwardItem.keyEquivalentModifierMask = [.control, .command]
        forwardItem.target = self
        forwardItem.state = options.forwardInput ? .on : .off
        streamMenu.addItem(forwardItem)
        let keyframe = NSMenuItem(title: "Request Keyframe", action: #selector(requestKeyframe), keyEquivalent: "k")
        keyframe.keyEquivalentModifierMask = [.control, .command]
        keyframe.target = self
        streamMenu.addItem(keyframe)
        streamItem.submenu = streamMenu
        NSApp.mainMenu = main
    }

    @objc private func toggleForward() {
        videoView.forwardInput.toggle()
        forwardItem.state = videoView.forwardInput ? .on : .off
        updateTitle()
    }

    @objc private func requestKeyframe() { client.requestKeyframe() }

    private func updateTitle() {
        let input = videoView?.forwardInput == true ? "input ON (⌃⌘I)" : "input off (⌃⌘I)"
        window?.title = "Skyhand — \(options.host) · \(lastStats.summary) · \(input)"
    }
}

/// Layer-backed view hosting an AVSampleBufferDisplayLayer; turns local events into InputEvents.
final class VideoView: NSView {
    private let client: StreamClient
    private let displayLayer = AVSampleBufferDisplayLayer()
    var config: StreamConfig?
    var forwardInput = false

    init(client: StreamClient) {
        self.client = client
        super.init(frame: .zero)
        wantsLayer = true
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { displayLayer }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func enqueue(_ sample: CMSampleBuffer, flush: Bool) {
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            remoteLog("viewer", "renderer failed (\(renderer.error?.localizedDescription ?? "?")); flushing")
            renderer.flush()
            client.requestKeyframe()
            return
        }
        if flush { renderer.flush() }
        renderer.enqueue(sample)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    // MARK: Coordinate mapping

    /// Normalized (0…1) position within the aspect-fitted video rect.
    private func normalized(_ event: NSEvent) -> (Double, Double) {
        let p = convert(event.locationInWindow, from: nil)
        let videoSize = config.map { CGSize(width: $0.pointWidth, height: $0.pointHeight) } ?? bounds.size
        let rect = AVMakeRect(aspectRatio: videoSize, insideRect: bounds)
        guard rect.width > 0, rect.height > 0 else { return (0, 0) }
        return (Double((p.x - rect.minX) / rect.width), Double((p.y - rect.minY) / rect.height))
    }

    private func send(_ e: InputEvent) {
        guard forwardInput, config != nil else { return }
        client.send(e)
    }

    // MARK: Mouse

    override func mouseMoved(with event: NSEvent) { move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func rightMouseDragged(with event: NSEvent) { move(event) }
    override func otherMouseDragged(with event: NSEvent) { move(event) }
    private func move(_ event: NSEvent) {
        let (x, y) = normalized(event)
        send(.mouseMove(x: x, y: y))
    }

    override func mouseDown(with event: NSEvent) { button(event, .left, down: true) }
    override func mouseUp(with event: NSEvent) { button(event, .left, down: false) }
    override func rightMouseDown(with event: NSEvent) { button(event, .right, down: true) }
    override func rightMouseUp(with event: NSEvent) { button(event, .right, down: false) }
    override func otherMouseDown(with event: NSEvent) { button(event, .middle, down: true) }
    override func otherMouseUp(with event: NSEvent) { button(event, .middle, down: false) }
    private func button(_ event: NSEvent, _ b: MouseButton, down: Bool) {
        let (x, y) = normalized(event)
        send(down ? .mouseDown(button: b, x: x, y: y, clickCount: event.clickCount)
                  : .mouseUp(button: b, x: x, y: y, clickCount: event.clickCount))
    }

    override func scrollWheel(with event: NSEvent) {
        let factor = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
        send(.scroll(dx: event.scrollingDeltaX * factor, dy: event.scrollingDeltaY * factor))
    }

    // MARK: Keyboard (host is a Mac, so local virtual key codes map 1:1)

    override func keyDown(with event: NSEvent) {
        guard forwardInput else { return super.keyDown(with: event) }
        send(.key(keyCode: event.keyCode, down: true, modifiers: Self.modifiers(event.modifierFlags)))
    }

    override func keyUp(with event: NSEvent) {
        guard forwardInput else { return super.keyUp(with: event) }
        send(.key(keyCode: event.keyCode, down: false, modifiers: Self.modifiers(event.modifierFlags)))
    }

    override func flagsChanged(with event: NSEvent) {
        guard forwardInput, let flag = Self.modifierKeys[event.keyCode] else { return super.flagsChanged(with: event) }
        send(.key(keyCode: event.keyCode, down: event.modifierFlags.contains(flag),
                  modifiers: Self.modifiers(event.modifierFlags)))
    }

    /// ⌘-shortcuts arrive here instead of keyDown, and AppKit never delivers their keyUp,
    /// so forward them as a press + release. The viewer's own ⌃⌘ shortcuts stay local.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard forwardInput, event.type == .keyDown, !flags.isSuperset(of: [.control, .command]) else {
            return super.performKeyEquivalent(with: event)
        }
        let mods = Self.modifiers(event.modifierFlags)
        send(.key(keyCode: event.keyCode, down: true, modifiers: mods))
        send(.key(keyCode: event.keyCode, down: false, modifiers: mods))
        return true
    }

    private static let modifierKeys: [UInt16: NSEvent.ModifierFlags] = [
        56: .shift, 60: .shift, 59: .control, 62: .control, 58: .option, 61: .option,
        55: .command, 54: .command, 57: .capsLock, 63: .function,
    ]

    static func modifiers(_ f: NSEvent.ModifierFlags) -> Modifiers {
        var m: Modifiers = []
        if f.contains(.shift) { m.insert(.shift) }
        if f.contains(.control) { m.insert(.control) }
        if f.contains(.option) { m.insert(.option) }
        if f.contains(.command) { m.insert(.command) }
        if f.contains(.capsLock) { m.insert(.capsLock) }
        if f.contains(.function) { m.insert(.function) }
        return m
    }
}
