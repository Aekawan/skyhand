import RemoteProtocol
import SwiftUI
import UIKit

/// Floating on-screen controls, laid out like a game controller held in two hands:
/// left thumb on the pointer stick, right thumb on the click buttons and the scroll stick.
///
/// - Pointer stick: push to move (a small push is slow and precise, holding a full push speeds up).
///   Tap it to click, touch and hold it still to right-click.
/// - Left and Right buttons work like real mouse buttons: press is down, release is up. Hold Left
///   and move the stick to drag. Quick taps become double and triple clicks.
/// - Hold locks the left button down for one-thumb drags.
/// - Scroll stick scrolls in the Mac app, or pans the zoomed view.
struct ControlPad: View {
    enum ScrollTarget: String { case mac, view }
    enum Speed: String, CaseIterable { case slow, normal, fast }

    @EnvironmentObject private var session: RemoteSession
    @AppStorage("padScrollTarget") private var scrollTargetRaw = ScrollTarget.mac.rawValue
    @AppStorage("padSpeed") private var speedRaw = Speed.normal.rawValue
    @AppStorage("padX") private var padX: Double = 0
    @AppStorage("padY") private var padY: Double = 0
    @State private var dragStart: CGSize?
    @State private var pointer = CGVector.zero
    @State private var scroller = CGVector.zero
    /// How long the pointer stick has been pushed nearly all the way (speeds up long trips).
    @State private var fullPushTime: Double = 0
    @State private var leftHeld = false
    @State private var rightHeld = false
    let onClose: () -> Void

    private let tick = Timer.publish(every: 1.0 / 60, on: .main, in: .common).autoconnect()
    private var scrollTarget: ScrollTarget { ScrollTarget(rawValue: scrollTargetRaw) ?? .mac }
    private var speed: Speed { Speed(rawValue: speedRaw) ?? .normal }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 6) {
                header
                HStack(alignment: .center, spacing: 10) {
                    VStack(spacing: 4) {
                        Joystick(value: $pointer, symbol: "cursorarrow", size: 96, active: leftHeld || session.dragLocked,
                                 onTap: { session.click(.left) },
                                 onHold: { session.click(.right) })
                            .accessibilityLabel("Pointer stick")
                            .accessibilityHint("Drag to move the pointer. Tap to click, touch and hold to right-click.")
                        Text("Tap: click · Hold: right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(width: 100)
                            .accessibilityHidden(true)
                    }
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            HoldButton(title: String(localized: "Left", comment: "Pad button: left mouse button"),
                                       symbol: "computermouse", held: $leftHeld, width: 56, height: 58) { down in
                                down ? session.buttonDown(.left) : session.buttonUp(.left)
                            }
                            HoldButton(title: String(localized: "Right", comment: "Short pad button label: right click"),
                                       symbol: "contextualmenu.and.cursorarrow", held: $rightHeld, width: 56, height: 58) { down in
                                down ? session.buttonDown(.right) : session.buttonUp(.right)
                            }
                        }
                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            session.setDragLock(!session.dragLocked)
                        } label: {
                            Label(session.dragLocked ? String(localized: "Release") : String(localized: "Hold to drag"),
                                  systemImage: session.dragLocked ? "lock.open" : "hand.draw")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(width: 118, height: 36)
                                .background(session.dragLocked ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.white.opacity(0.12)),
                                            in: RoundedRectangle(cornerRadius: Theme.Radius.control - 2, style: .continuous))
                                .foregroundStyle(session.dragLocked ? Theme.onAccent : .white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Keeps the left button down so moving the pointer drags. Tap again to let go.")
                        .accessibilityAddTraits(session.dragLocked ? .isSelected : [])
                    }
                    VStack(spacing: 4) {
                        Joystick(value: $scroller,
                                 symbol: scrollTarget == .mac ? "arrow.up.and.down" : "arrow.up.and.down.and.arrow.left.and.right",
                                 size: 78)
                            .accessibilityLabel("Scroll stick")
                            .accessibilityHint(scrollTarget == .mac ? String(localized: "Drag to scroll in the Mac app.") : String(localized: "Drag to move around the zoomed screen."))
                        Picker("Scroll", selection: $scrollTargetRaw) {
                            Text("App").tag(ScrollTarget.mac.rawValue)
                            Text("Screen").tag(ScrollTarget.view.rawValue)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 104)
                        .controlSize(.mini)
                    }
                }
            }
            .padding(10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous).strokeBorder(.white.opacity(0.12)))
            .overlayTypeLimit()
            .fixedSize()
            .background(GeometryReader { pad in
                Color.clear
                    .onAppear { clamp(pad: pad.size, in: geo.size) }
                    .onChange(of: geo.size) { _, s in clamp(pad: pad.size, in: s) }
                    .onChange(of: dragStart == nil) { _, ended in if ended { clamp(pad: pad.size, in: geo.size) } }
            })
            .offset(x: padX, y: padY)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .onReceive(tick) { _ in step() }
        .onDisappear { releaseAll() }
    }

    private var header: some View {
        HStack(spacing: 0) {
            SteadyMenu(title: String(localized: "Pointer speed"), rows: {
                let speeds = [(String(localized: "Slow"), Speed.slow), (String(localized: "Normal"), .normal), (String(localized: "Fast"), .fast)]
                return [
                    MenuRow.section("", speeds.map { name, speed in
                        MenuRow.item(name, on: speedRaw == speed.rawValue) { speedRaw = speed.rawValue }
                    }),
                    MenuRow.item(String(localized: "Put the controls back"), "arrow.down.to.line") { padX = 0; padY = 0 },
                ]
            }) {
                Image(systemName: "gauge.with.dots.needle.50percent")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Theme.minTarget, height: 32)
                    .contentShape(Rectangle())
            }
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 32)
                .contentShape(Rectangle())
                .gesture(DragGesture()
                    .onChanged { g in
                        let s = dragStart ?? CGSize(width: padX, height: padY)
                        if dragStart == nil { dragStart = s }
                        padX = s.width + g.translation.width
                        padY = s.height + g.translation.height
                    }
                    .onEnded { _ in dragStart = nil })
                .onTapGesture(count: 2) { withAnimation(.spring(duration: 0.3)) { padX = 0; padY = 0 } }
                .accessibilityLabel("Drag to move the controls")
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(.secondary)
                    .frame(width: Theme.minTarget, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Hide controls")
        }
    }

    /// Keeps the pad on screen after it is dragged, rotated or the window resizes.
    private func clamp(pad: CGSize, in area: CGSize) {
        guard pad.width > 0, area.width > 0 else { return }
        let maxX = max(0, (area.width - pad.width) / 2)
        padX = min(max(padX, -maxX), maxX)
        // The pad sits at the bottom: it can go up, but not below the bottom edge.
        padY = min(max(padY, -(area.height - pad.height)), 0)
    }

    private func releaseAll() {
        if leftHeld { session.buttonUp(.left); leftHeld = false }
        if rightHeld { session.buttonUp(.right); rightHeld = false }
    }

    /// Sticks act like velocity controls.
    private func step() {
        let dt = 1.0 / 60
        if pointer != .zero {
            let m = curve(pointer)
            let mag = hypot(pointer.dx, pointer.dy)
            fullPushTime = mag > 0.92 ? fullPushTime + dt : 0
            // Held all the way for a moment: speed up, up to 2.5×, for long trips across big screens.
            let boost = 1 + min(1.5, max(0, fullPushTime - 0.35) * 2)
            let base: Double = switch speed { case .slow: 0.35; case .normal: 0.65; case .fast: 1.05 }
            let s = base * boost / Double(max(session.zoom, 1))
            session.moveCursor(by: CGPoint(x: m.dx * s * dt, y: m.dy * s * dt))
            session.followCursor?()
        } else {
            fullPushTime = 0
        }
        if scroller != .zero {
            let m = curve(scroller)
            switch scrollTarget {
            case .mac:
                // Push down = go further down the page (content moves up).
                session.scroll(dx: -m.dx * 1800 * dt, dy: -m.dy * 1800 * dt)
            case .view:
                session.panView?(CGPoint(x: m.dx * 900 * dt, y: m.dy * 900 * dt))
            }
        }
    }

    /// Dead zone, then a soft start: slow and precise near the middle, full speed at the rim.
    private func curve(_ v: CGVector) -> CGVector {
        let mag = min(1, hypot(v.dx, v.dy))
        guard mag > 0.08 else { return .zero }
        let t = (mag - 0.08) / 0.92
        let out = 0.04 + 0.96 * pow(t, 2.2)
        return CGVector(dx: v.dx / mag * out, dy: v.dy / mag * out)
    }
}

/// A mouse button: down while the finger is on it, up when it lifts, with a click you can feel.
struct HoldButton: View {
    let title: String
    let symbol: String
    @Binding var held: Bool
    var width: CGFloat = 60
    var height: CGFloat = Theme.minTarget
    let change: (Bool) -> Void

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).accessibilityHidden(true)
            Text(title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(width: width, height: height)
        .background(held ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.white.opacity(0.14)),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .foregroundStyle(held ? Theme.onAccent : .white)
        .scaleEffect(held ? 0.94 : 1)
        .animation(.spring(duration: 0.12), value: held)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !held else { return }
                held = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                change(true)
            }
            .onEnded { _ in
                guard held else { return }
                held = false
                UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
                change(false)
            })
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { change(true); change(false) }
    }
}

/// A round thumbstick. `value` is the push direction, each axis −1…1, back to zero on release.
/// Optional tap (touch and lift without moving) and hold (touch and stay still) actions.
struct Joystick: View {
    @Binding var value: CGVector
    let symbol: String
    var size: CGFloat = 92
    var active = false
    var onTap: (() -> Void)?
    var onHold: (() -> Void)?

    @State private var knob = CGSize.zero
    @State private var touchStart: Date?
    @State private var moved = false
    @State private var holdFired = false
    @State private var holdTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let radius = size / 2 - 20
        ZStack {
            Circle().fill(.white.opacity(0.08))
            Circle().strokeBorder(active ? Theme.accent.opacity(0.9) : .white.opacity(0.18), lineWidth: active ? 2 : 1)
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.35))
                .offset(y: -size / 2 + 11)
            Circle()
                .fill(.white.opacity(value == .zero ? 0.35 : 0.65))
                .frame(width: 40, height: 40)
                .shadow(radius: 3)
                .offset(knob)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .accessibilityElement()
        .accessibilityAddTraits(.allowsDirectInteraction)
        .accessibilityAction { onTap?() }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                if touchStart == nil {
                    touchStart = Date()
                    moved = false
                    holdFired = false
                    if let onHold {
                        holdTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(550))
                            guard !Task.isCancelled, !moved else { return }
                            holdFired = true
                            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                            onHold()
                        }
                    }
                }
                var t = g.translation
                let d = hypot(t.width, t.height)
                if d > 8 && !moved { moved = true; holdTask?.cancel() }
                guard moved else { return }
                if d > radius { t = CGSize(width: t.width / d * radius, height: t.height / d * radius) }
                if knob == .zero && t != .zero { UISelectionFeedbackGenerator().selectionChanged() }
                knob = t
                value = CGVector(dx: t.width / radius, dy: t.height / radius)
            }
            .onEnded { _ in
                holdTask?.cancel()
                if !moved, !holdFired, let onTap, let start = touchStart, Date().timeIntervalSince(start) < 0.35 {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onTap()
                }
                touchStart = nil
                withAnimation(reduceMotion ? nil : .spring(duration: 0.2)) { knob = .zero }
                value = .zero
            })
    }
}
