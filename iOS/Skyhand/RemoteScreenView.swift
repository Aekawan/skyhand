import AVFoundation
import RemoteProtocol
import SwiftUI
import UIKit

struct RemoteScreen: UIViewRepresentable {
    /// Moves the picture in and out of the drawn Mac.
    var flight: MacFlight?
    @EnvironmentObject private var session: RemoteSession

    func makeUIView(context: Context) -> RemoteScreenView {
        let view = RemoteScreenView(session: session)
        flight?.view = view
        return view
    }
    func updateUIView(_ view: RemoteScreenView, context: Context) {}
}

/// The video itself (AVSampleBufferDisplayLayer = hardware HEVC decode, no extra buffering).
/// Zooming transforms this view; RemoteScreenView around it stays fixed and takes the touches.
final class VideoLayerView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

/// Shows the Mac's screen with pinch-zoom, and turns touches, an iPad pointer and keyboards
/// into InputEvents.
final class RemoteScreenView: UIView, UIGestureRecognizerDelegate {
    private let video = VideoLayerView()
    private var displayLayer: AVSampleBufferDisplayLayer { video.displayLayer }

    static let maxZoom: CGFloat = 6
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var pinchStart: (zoom: CGFloat, local: CGPoint)?
    private var zooming = false
    private var scrollSuppressed = false

    private let session: RemoteSession
    private let keyInput = KeyInputView()
    private var lastPan = CGPoint.zero
    private var lastScroll = CGPoint.zero
    private var lastDrag = CGPoint.zero

    init(session: RemoteSession) {
        self.session = session
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        video.isUserInteractionEnabled = false
        addSubview(video)
        displayLayer.videoGravity = .resizeAspect
        isMultipleTouchEnabled = true
        // VoiceOver: one element for the whole picture, and touches pass straight through to the Mac
        // (the picture itself has nothing VoiceOver could read).
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Mac screen")
        accessibilityHint = String(localized: "Touches go straight to your Mac.")
        accessibilityTraits = .allowsDirectInteraction

        session.videoSink = { [weak self] sample, flush in self?.enqueue(sample, flush: flush) }
        session.videoReady = { [weak self] in
            guard let layer = self?.displayLayer else { return true }
            if #available(iOS 17.4, *) { return layer.isReadyForDisplay }
            return true
        }
        session.clearPicture = { [weak self] in self?.displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true) }
        session.toggleKeyboard = { [weak self] in self?.toggleKeyboard() }
        session.resetZoom = { [weak self] in self?.setZoom(1, offset: .zero, animated: true) }
        session.followCursor = { [weak self] in self?.followCursor() }
        session.zoomToWindowRect = { [weak self] r in
            guard let self, r.width > 4, r.height > 4 else { return }
            let a = self.toLocal(self.convert(r.origin, from: nil))
            let b = self.toLocal(self.convert(CGPoint(x: r.maxX, y: r.maxY), from: nil))
            let local = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            let z = min(self.bounds.width / local.width, self.bounds.height / local.height, Self.maxZoom) * 0.95
            let m = self.mid
            self.setZoom(z, offset: CGPoint(x: -(local.midX - m.x) * z, y: -(local.midY - m.y) * z), animated: true)
        }
        session.normalizeWindowPoint = { [weak self] p in
            guard let self else { return p }
            return self.normalized(self.convert(p, from: nil))
        }
        session.panView = { [weak self] d in
            guard let self else { return }
            if self.zoom < 1.01 { self.setZoom(2, offset: .zero, animated: true) }
            self.setZoom(self.zoom, offset: CGPoint(x: self.offset.x - d.x, y: self.offset.y - d.y), animated: false)
        }

        keyInput.session = session
        keyInput.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        addSubview(keyInput)
        installGestures()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(keyboardShown), name: UIResponder.keyboardDidShowNotification, object: nil)
        nc.addObserver(self, selector: #selector(keyboardHiding), name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    // MARK: Typing layout

    /// Zoom before the keyboard came up, to go back to afterwards.
    private var beforeTyping: (zoom: CGFloat, offset: CGPoint)?

    /// The view has already shrunk to the space above the keyboard: zoom in on the pointer,
    /// which is where the user just clicked to type, so the text being typed stays big and visible.
    @objc private func keyboardShown() {
        guard keyInput.isFirstResponder || session.typeBoxOpen else { return }
        if keyInput.isFirstResponder, !session.typing { session.typing = true }
        if beforeTyping == nil { beforeTyping = (zoom, offset) }
        layoutIfNeeded()
        let r = videoRect
        guard r.width > 0, r.height > 0 else { return }
        // Fill the space above the keyboard (portrait: its height; landscape: its width), at least 2×.
        let z = min(Self.maxZoom, max(2.0, bounds.height / r.height, bounds.width / r.width))
        let l = CGPoint(x: r.minX + session.cursor.x * r.width, y: r.minY + session.cursor.y * r.height)
        setZoom(z, offset: CGPoint(x: -(l.x - mid.x) * z, y: -(l.y - mid.y) * z), animated: true)
    }

    @objc private func keyboardHiding() {
        if session.typing { session.typing = false }
        if let b = beforeTyping {
            beforeTyping = nil
            DispatchQueue.main.async { self.setZoom(b.zoom, offset: b.offset, animated: true) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What `MacFlight` moves: only how it is drawn; touches and layout stay as they are.
    var picture: CALayer { video.layer }
    var zoomed: (zoom: CGFloat, offset: CGPoint) { (zoom, offset) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Receive hardware-keyboard presses (iPad Magic Keyboard etc.) without showing the soft keyboard.
        if window != nil { becomeFirstResponder() }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func layoutSubviews() {
        super.layoutSubviews()
        let t = video.transform
        video.transform = .identity
        video.frame = bounds
        video.transform = t
        setZoom(zoom, offset: offset, animated: false)
    }

    // MARK: Zoom

    /// screen = center + offset + (local − center) × zoom
    private func setZoom(_ z: CGFloat, offset o: CGPoint, animated: Bool) {
        zoom = min(max(z, 1), Self.maxZoom)
        let maxX = bounds.width * (zoom - 1) / 2, maxY = bounds.height * (zoom - 1) / 2
        offset = CGPoint(x: min(max(o.x, -maxX), maxX), y: min(max(o.y, -maxY), maxY))
        let t = CGAffineTransform(translationX: offset.x, y: offset.y).scaledBy(x: zoom, y: zoom)
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.25) { self.video.transform = t }
        } else {
            video.transform = t
        }
        if session.zoom != zoom { session.zoom = zoom }
    }

    private var mid: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    private func toLocal(_ p: CGPoint) -> CGPoint {
        CGPoint(x: mid.x + (p.x - mid.x - offset.x) / zoom, y: mid.y + (p.y - mid.y - offset.y) / zoom)
    }

    private func toScreen(_ l: CGPoint) -> CGPoint {
        CGPoint(x: mid.x + offset.x + (l.x - mid.x) * zoom, y: mid.y + offset.y + (l.y - mid.y) * zoom)
    }

    @objc private func onPinch(_ g: UIPinchGestureRecognizer) {
        guard g.numberOfTouches >= 2 || g.state != .changed else { return }
        let c = g.location(in: self)
        switch g.state {
        case .began:
            pinchStart = (zoom, toLocal(c))
            zooming = false
        case .changed:
            guard let start = pinchStart else { return }
            // Two fingers moving together scroll the Mac; spreading/pinching zooms.
            if !zooming, abs(g.scale - 1) > 0.08 {
                zooming = true
                scrollSuppressed = true
            }
            guard zooming else { return }
            let z = min(max(start.zoom * g.scale, 1), Self.maxZoom)
            // Keep the point under the fingers under the fingers (pan by moving both fingers).
            setZoom(z, offset: CGPoint(x: c.x - mid.x - (start.local.x - mid.x) * z,
                                       y: c.y - mid.y - (start.local.y - mid.y) * z), animated: false)
        default:
            pinchStart = nil
            zooming = false
            if zoom < 1.08 { setZoom(1, offset: .zero, animated: true) }
        }
    }

    /// Trackpad mode: when zoomed, the view follows the Mac pointer near the edges.
    private func followCursor() {
        guard zoom > 1 else { return }
        let r = videoRect
        let local = CGPoint(x: r.minX + session.cursor.x * r.width, y: r.minY + session.cursor.y * r.height)
        let s = toScreen(local)
        let margin = min(bounds.width, bounds.height) * 0.18
        var o = offset
        if s.x < margin { o.x += margin - s.x } else if s.x > bounds.width - margin { o.x -= s.x - (bounds.width - margin) }
        if s.y < margin { o.y += margin - s.y } else if s.y > bounds.height - margin { o.y -= s.y - (bounds.height - margin) }
        if o != offset { setZoom(zoom, offset: o, animated: false) }
    }

    // MARK: Video

    private func enqueue(_ sample: CMSampleBuffer, flush: Bool) {
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            session.requestKeyframe()
            return
        }
        if flush { renderer.flush() }
        renderer.enqueue(sample)
    }

    /// The aspect-fitted rectangle the Mac screen occupies inside this view.
    private var videoRect: CGRect {
        guard let c = session.streamConfig, c.pointWidth > 0, c.pointHeight > 0 else { return bounds }
        return AVMakeRect(aspectRatio: CGSize(width: c.pointWidth, height: c.pointHeight), insideRect: bounds)
    }

    /// A point in this view (where the touch is) → normalized Mac coordinates, through the zoom.
    private func normalized(_ screen: CGPoint) -> CGPoint {
        let p = toLocal(screen)
        let r = videoRect
        guard r.width > 0, r.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height)
    }

    // MARK: Gestures

    private func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(onTap(_:)))

        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(onTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(onLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        longPress.allowableMovement = 12

        let pan = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.require(toFail: longPress)
        pan.allowedScrollTypesMask = []

        let scroll = UIPanGestureRecognizer(target: self, action: #selector(onScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        // Trackpad/mouse wheel on iPad also arrives here.
        scroll.allowedScrollTypesMask = .all

        // Three fingers, like the Mac trackpad: left/right = next/previous Space, up = Mission
        // Control, down = this app's windows.
        let threeFinger = UIPanGestureRecognizer(target: self, action: #selector(onThreeFinger(_:)))
        threeFinger.minimumNumberOfTouches = 3
        threeFinger.maximumNumberOfTouches = 3
        threeFinger.allowedScrollTypesMask = []

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(onHover(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch(_:)))

        for g in [tap, twoFingerTap, longPress, pan, scroll, threeFinger, hover, pinch] as [UIGestureRecognizer] {
            g.delegate = self
            addGestureRecognizer(g)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if g is UIHoverGestureRecognizer || other is UIHoverGestureRecognizer { return true }
        // Pinch runs alongside the two-finger scroll; onScroll steps aside once it zooms.
        return (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
            || (g is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
    }

    @objc private func onTap(_ g: UITapGestureRecognizer) {
        if session.inputMode == .direct || g.buttonMask != [] {
            session.moveCursor(to: normalized(g.location(in: self)))
        }
        session.click(g.buttonMask.contains(.secondary) ? .right : .left)
    }

    @objc private func onTwoFingerTap(_ g: UITapGestureRecognizer) {
        session.click(.right)
    }

    @objc private func onLongPress(_ g: UILongPressGestureRecognizer) {
        let p = g.location(in: self)
        switch (session.inputMode, g.state) {
        case (.direct, .began):
            session.moveCursor(to: normalized(p))
            session.click(.right)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case (.trackpad, .began):
            // Press-and-hold, then drag = click-and-drag at the cursor.
            lastDrag = p
            session.press(.left, down: true)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case (.trackpad, .changed):
            session.moveCursor(by: trackpadDelta(from: lastDrag, to: p, velocity: .zero))
            lastDrag = p
            followCursor()
        case (.trackpad, .ended), (.trackpad, .cancelled), (.trackpad, .failed):
            session.press(.left, down: false)
        default:
            break
        }
    }

    @objc private func onPan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch session.inputMode {
        case .trackpad:
            if g.state == .began { lastPan = p }
            guard g.state == .changed else { return }
            session.moveCursor(by: trackpadDelta(from: lastPan, to: p, velocity: g.velocity(in: self)))
            lastPan = p
            followCursor()
        case .direct:
            switch g.state {
            case .began:
                // Press where the finger first touched, then follow it.
                let t = g.translation(in: self)
                session.moveCursor(to: normalized(CGPoint(x: p.x - t.x, y: p.y - t.y)))
                session.press(.left, down: true)
                session.moveCursor(to: normalized(p))
            case .changed:
                session.moveCursor(to: normalized(p))
            case .ended, .cancelled, .failed:
                session.moveCursor(to: normalized(p))
                session.press(.left, down: false)
            default: break
            }
        }
    }

    /// Relative pointer motion with mild acceleration: slow = precise, fast = cross the screen.
    private func trackpadDelta(from a: CGPoint, to b: CGPoint, velocity v: CGPoint) -> CGPoint {
        let r = videoRect
        let speed = hypot(v.x, v.y)
        let gain = 1.2 + min(2.0, speed / 1200)
        // One point of finger travel moves the pointer `gain` points across the Mac screen as shown,
        // so zooming in makes the pointer proportionally finer.
        return CGPoint(x: (b.x - a.x) * gain / max(1, r.width * zoom),
                       y: (b.y - a.y) * gain / max(1, r.height * zoom))
    }

    @objc private func onScroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        if g.state == .began {
            lastScroll = .zero
            scrollSuppressed = false
        }
        guard g.state == .changed, !scrollSuppressed, !zooming else { return }
        // Natural scrolling: content follows the fingers.
        session.scroll(dx: Double(t.x - lastScroll.x) * 1.5, dy: Double(t.y - lastScroll.y) * 1.5)
        lastScroll = t
    }

    @objc private func onThreeFinger(_ g: UIPanGestureRecognizer) {
        guard g.state == .ended else { return }
        let t = g.translation(in: self), v = g.velocity(in: self)
        let dx = abs(t.x) > 50 || abs(v.x) > 500 ? t.x : 0
        let dy = abs(t.y) > 50 || abs(v.y) > 500 ? t.y : 0
        if abs(dx) > abs(dy) {
            // Fingers move left = the Space to the right slides in (as on the Mac).
            session.space(dx < 0 ? 1 : -1)
        } else if dy < 0 {
            session.missionControl()
        } else if dy > 0 {
            session.appExpose()
        }
    }

    @objc private func onHover(_ g: UIHoverGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { return }
        session.moveCursor(to: normalized(g.location(in: self)))
    }

    // MARK: Keyboard

    private func toggleKeyboard() {
        if keyInput.isFirstResponder {
            keyInput.resignFirstResponder()
            becomeFirstResponder()
        } else {
            keyInput.becomeFirstResponder()
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !HardwareKeys.handle(presses, down: true, session: session) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !HardwareKeys.handle(presses, down: false, session: session) { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !HardwareKeys.handle(presses, down: false, session: session) { super.pressesCancelled(presses, with: event) }
    }
}

/// Hardware keyboard keys are forwarded as real key down/up events (so holding, repeat and
/// shortcuts behave like a Mac keyboard).
enum HardwareKeys {
    @MainActor
    static func handle(_ presses: Set<UIPress>, down: Bool, session: RemoteSession) -> Bool {
        var handled = false
        for press in presses {
            guard let key = press.key, let code = KeyMap.keyCode(for: key.keyCode) else { continue }
            session.send(.key(keyCode: code, down: down, modifiers: KeyMap.modifiers(key.modifierFlags)))
            handled = true
        }
        return handled
    }
}

/// Invisible first responder that brings up the soft keyboard plus a row of Mac keys.
final class KeyInputView: UIView, UIKeyInput {
    weak var session: RemoteSession?
    private var sticky: Modifiers = []
    private var modifierButtons: [(Modifiers, String, UIButton)] = []

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardAppearance: UIKeyboardAppearance = .dark

    func insertText(_ text: String) {
        guard let session else { return }
        if !sticky.isEmpty, text.count == 1, let (code, shift) = KeyMap.keyCode(for: text.first!) {
            session.key(code, modifiers: shift ? sticky.union(.shift) : sticky)
            clearSticky()
        } else if text == "\n" {
            session.key(KeyMap.returnKey)
        } else {
            session.type(text)
        }
    }

    func deleteBackward() {
        session?.key(KeyMap.delete, modifiers: sticky)
        clearSticky()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let session, HardwareKeys.handle(presses, down: true, session: session) else {
            return super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let session, HardwareKeys.handle(presses, down: false, session: session) else {
            return super.pressesEnded(presses, with: event)
        }
    }

    // MARK: Accessory row

    private lazy var accessory: UIView = {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 50), inputViewStyle: .keyboard)
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(scroll)
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        // The hide-keyboard key stays put at the right edge; everything else scrolls.
        let hide = Self.keyButton(symbol: "keyboard.chevron.compact.down", label: String(localized: "Hide keyboard")) { [weak self] in
            guard let self else { return }
            self.resignFirstResponder()
            self.superview?.becomeFirstResponder()
        }
        hide.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(hide)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: bar.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            hide.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            hide.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            hide.heightAnchor.constraint(equalToConstant: 36),
            hide.widthAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            stack.heightAnchor.constraint(equalToConstant: 36),
        ])

        for (symbol, label, mod) in [("command", "Command", Modifiers.command), ("option", "Option", .option),
                                     ("control", "Control", .control), ("shift", "Shift", .shift)] {
            let b = Self.keyButton(symbol: symbol, label: label) { [weak self] in self?.toggleSticky(mod) }
            stack.addArrangedSubview(b)
            b.widthAnchor.constraint(equalToConstant: 42).isActive = true
            modifierButtons.append((mod, symbol, b))
        }
        let divider = UIView()
        divider.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        stack.addArrangedSubview(divider)
        let keys: [(String, String, UInt16)] = [("escape", "Esc", KeyMap.escape), ("arrow.right.to.line", "Tab", KeyMap.tab),
                                                ("arrow.left", String(localized: "Left arrow"), KeyMap.left), ("arrow.up", String(localized: "Up arrow"), KeyMap.up),
                                                ("arrow.down", String(localized: "Down arrow"), KeyMap.down), ("arrow.right", String(localized: "Right arrow"), KeyMap.right),
                                                ("delete.right", String(localized: "Forward delete"), KeyMap.forwardDelete)]
        for (symbol, label, code) in keys {
            let b = Self.keyButton(symbol: symbol, label: label) { [weak self] in
                guard let self else { return }
                self.session?.key(code, modifiers: self.sticky)
                self.clearSticky()
            }
            b.widthAnchor.constraint(equalToConstant: 42).isActive = true
            stack.addArrangedSubview(b)
        }
        let send = Self.keyButton(symbol: "paperplane", label: String(localized: "Send text, passwords, codes")) { [weak self] in
            guard let self else { return }
            self.resignFirstResponder()
            self.superview?.becomeFirstResponder()
            self.session?.showSend = true
        }
        send.widthAnchor.constraint(equalToConstant: 42).isActive = true
        stack.insertArrangedSubview(send, at: 0)
        refreshModifierButtons()
        return bar
    }()

    private static func keyButton(symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol,
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        config.baseForegroundColor = .white
        config.background.backgroundColor = UIColor(white: 1, alpha: 0.10)
        config.background.cornerRadius = 9
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        let b = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        b.accessibilityLabel = label
        return b
    }

    override var inputAccessoryView: UIView? { accessory }

    private func toggleSticky(_ m: Modifiers) {
        if sticky.contains(m) { sticky.remove(m) } else { sticky.insert(m) }
        refreshModifierButtons()
    }

    private func clearSticky() {
        guard !sticky.isEmpty else { return }
        sticky = []
        refreshModifierButtons()
    }

    private func refreshModifierButtons() {
        for (m, _, b) in modifierButtons {
            guard var config = b.configuration else { continue }
            let on = sticky.contains(m)
            config.baseForegroundColor = on ? UIColor(red: 0.07, green: 0.07, blue: 0.075, alpha: 1) : .white
            config.background.backgroundColor = on ? UIColor(red: 0.925, green: 0.906, blue: 0.867, alpha: 1)
                                                   : UIColor(white: 1, alpha: 0.10)
            b.configuration = config
            b.accessibilityValue = on ? String(localized: "Held down") : nil
        }
    }
}
