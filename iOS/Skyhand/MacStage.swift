import RemoteProtocol
import SwiftUI

/// How the Mac on the home screen is shown. `.symbol` is the way back should Apple object to a drawn Mac in
/// review: Apple's own symbols, unchanged, on the same desk with the same light.
enum DeviceArt {
    case drawn, symbol
    static let current: DeviceArt = {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "deviceArt") == "symbol" { return .symbol }
        #endif
        return .drawn
    }()

    /// The first of Apple's symbols for this Mac that the iOS running here has.
    static func symbol(_ shape: MacModel.Shape) -> String {
        let names: [String] = switch shape {
        case .pro14, .pro16, .air13, .air15, .pro13, .pro16Old, .airOld, .neo: ["macbook.gen2", "macbook", "laptopcomputer"]
        case .iMac, .iMacOld: ["desktopcomputer"]
        case .mini, .miniOld: ["macmini"]
        case .studio: ["macstudio"]
        case .macPro: ["macpro.gen3"]
        }
        return names.first { UIImage(systemName: $0) != nil } ?? "desktopcomputer"
    }

    static func image(_ shape: MacModel.Shape) -> Image {
        let thin = UIImage.SymbolConfiguration(pointSize: 150, weight: .thin)
        guard let i = UIImage(systemName: symbol(shape), withConfiguration: thin) else { return Image(systemName: "desktopcomputer") }
        return Image(uiImage: i.withRenderingMode(.alwaysTemplate))
    }
}

/// Fast at first, then settling: 1 − (1 − t)^3.2. The only curve on the home screen.
struct Settle: CustomAnimation {
    var duration: Double
    var delay = 0.0
    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard time > delay else { return .zero }
        let t = (time - delay) / duration
        return t < 1 ? value.scaled(by: 1 - pow(1 - t, 3.2)) : nil
    }
}

extension Animation {
    static func settle(_ duration: Double, delay: Double = 0) -> Animation { Animation(Settle(duration: duration, delay: delay)) }
}

/// What the Mac on the desk is doing. `away`: out of reach, and nothing says why.
enum MacMood: Equatable {
    case ready, checking, login, waking, asleep, away, dark

    /// The lid (laptops) and the light it settles at. `wasAsleep`: how it looked before we started checking.
    /// For a Mac without a screen of its own (`MacDesk`) the lid is how much we know of it: 1 it answers, 0.5 it
    /// sleeps, 0 nothing.
    func pose(_ shape: MacModel.Shape?, wasAsleep: Bool) -> (lid: Double, light: Double) {
        let laptop = shape.map { MacPainter.kind($0).body == .laptop } ?? false
        if let shape, MacDesk.has(shape) {
            switch self {
            case .ready: return (1, 1)
            case .checking: return wasAsleep ? (0.5, 0) : (1, 0.34)
            case .login: return (1, 0.34)
            case .waking: return (0.75, 0)
            case .asleep: return (0.5, 0)
            case .away: return (0, 0)
            case .dark: return (1, 0)
            }
        }
        return switch self {
        case .ready: (1, 1)
        case .checking: wasAsleep ? (laptop ? 0 : 1, 0) : (1, 0.34)
        case .login: (1, 0.34)
        case .waking: (laptop ? 0.05 : 1, 0)
        case .asleep, .away: (laptop ? 0 : 1, 0)
        case .dark: (1, 0)
        }
    }
}

/// The middle Mac as it is drawn right now; read when a flight starts (`MacFlight`).
final class ScreenFrame {
    var shape: MacModel.Shape?
    var desk: MacDesk?
    var finish: MacFinish?
    var glow = MacGlow.ivory
    var scale = 1.0, lid = 1.0, light = 1.0
    /// From the points of the drawing to those of the whole display, and the size that has.
    var toPage = CGAffineTransform.identity
    var display = CGSize.zero
    /// The display is free from here down: the end of the Mac's name.
    var clear = 0.0
}

/// One Mac on the desk, moving from one state to the next. `shape` nil: we don't know which Mac it is, so
/// only light on an empty desk.
struct MacOnDesk: View {
    let shape: MacModel.Shape?
    var finish: MacFinish?
    var displays: [MacDisplay]?
    let glow: MacGlow
    let mood: MacMood
    var wasAsleep = false
    var scale = 1.0
    var frame: ScreenFrame?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Reduce Motion: no lid or light in between, one picture fades into the next.
        Moving(shape: shape, finish: finish, displays: displays, glow: glow, mood: mood, wasAsleep: wasAsleep, scale: scale, frame: frame)
            .id(reduceMotion ? "\(mood)" : "")
            .transition(.opacity)
            .animation(reduceMotion ? .linear(duration: 0.18) : nil, value: mood)
            .id("\(shape.map(\.rawValue) ?? "") \(finish.map(\.rawValue) ?? "") \(displays?.hashValue ?? 0)")
            .transition(.opacity)
            .animation(reduceMotion ? .linear(duration: 0.18) : .settle(0.3), value: shape)
            .animation(reduceMotion ? .linear(duration: 0.18) : .settle(0.6), value: finish)
            .animation(reduceMotion ? .linear(duration: 0.18) : .settle(0.6), value: displays)
    }

    private struct Moving: View {
        let shape: MacModel.Shape?
        let finish: MacFinish?
        let displays: [MacDisplay]?
        let glow: MacGlow
        let mood: MacMood
        let wasAsleep: Bool
        let scale: Double
        let frame: ScreenFrame?
        @State private var lid: Double
        @State private var light: Double
        @State private var wakingSince = Date()
        @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.scenePhase) private var phase

        init(shape: MacModel.Shape?, finish: MacFinish?, displays: [MacDisplay]?, glow: MacGlow, mood: MacMood, wasAsleep: Bool, scale: Double, frame: ScreenFrame?) {
            (self.shape, self.finish, self.displays, self.glow) = (shape, finish, displays, glow)
            (self.mood, self.wasAsleep, self.scale, self.frame) = (mood, wasAsleep, scale, frame)
            let p = mood.pose(shape, wasAsleep: wasAsleep)
            _lid = State(initialValue: p.lid)
            _light = State(initialValue: p.light)
        }

        static func isLaptop(_ s: MacModel.Shape?) -> Bool { s.map { MacPainter.kind($0).body == .laptop } ?? false }
        private var breathes: Bool { mood == .waking && !reduceMotion && !lowPower }

        var body: some View {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !breathes || phase != .active)) { t in
                MacCanvas(shape: shape, desk: shape.flatMap { MacDesk($0, displays: displays, aspect: glow.aspect, scale: scale) }, finish: finish, glow: glow, mood: mood, scale: scale, frame: frame,
                          breath: breathes ? Self.breath(t.date.timeIntervalSince(wakingSince)) : 0.75, lid: lid, light: light)
                    // Another desktop picture: one fades into the other.
                    .id(glow.name)
                    .transition(.opacity)
            }
            .animation(reduceMotion ? .linear(duration: 0.18) : .settle(0.9), value: glow.name)
            .onChange(of: mood) { old, new in
                guard !reduceMotion else { return }
                if new == .waking { wakingSince = Date() }
                let p = new.pose(shape, wasAsleep: wasAsleep)
                // A lamp or screen that was breathing goes on from where it is.
                if old == .waking, !Self.isLaptop(shape) {
                    light = MacCanvas.breathingLight(shape, breathes ? Self.breath(Date().timeIntervalSince(wakingSince)) : 0.75)
                }
                let opening = p.lid > lid
                let desk = shape.map(MacDesk.has) ?? false
                DispatchQueue.main.async {
                    if desk {
                        withAnimation(.settle(new == .ready ? 0.75 : 0.45)) { (lid, light) = p }
                        return
                    }
                    withAnimation(.settle(opening ? 0.90 : 0.55, delay: opening ? 0 : 0.08)) { lid = p.lid }
                    withAnimation(.settle(p.light > light ? 0.60 : 0.30)) { light = p.light }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }

        /// 0…1 and back, once in 2.6 seconds.
        static func breath(_ t: TimeInterval) -> Double { 0.5 - 0.5 * cos(max(0, t) * 2 * .pi / 2.6) }
    }
}

/// The drawing itself. Drawn again only while `lid` or `light` moves, or a waking Mac breathes.
private struct MacCanvas: View, Animatable {
    let shape: MacModel.Shape?
    /// A Mac without a screen of its own: what stands on its desk.
    let desk: MacDesk?
    let finish: MacFinish?
    let glow: MacGlow
    let mood: MacMood
    let scale: Double
    let frame: ScreenFrame?
    let breath: Double
    var lid: Double
    var light: Double
    @Environment(\.macFineness) private var fine

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(lid, light) }
        set { lid = newValue.first; light = newValue.second }
    }

    static func breathingLight(_ shape: MacModel.Shape?, _ b: Double) -> Double {
        switch shape.map({ MacPainter.kind($0).body }) {
        case .iMac?: 0.04 + 0.24 * b
        case .laptop?: 0
        case .box?, .tower?: 0.20 * b
        case nil: (0.10 + 0.24 * b) / 0.34
        }
    }

    private var waking: Bool { mood == .waking }

    var body: some View {
        if let shape, DeviceArt.current == .symbol {
            symbol(shape).scaleEffect(fine, anchor: .topLeading)
        } else {
            Canvas { c, _ in
                if fine != 1 { c.scaleBy(x: fine, y: fine) }
                c.translateBy(x: MacStage.margin, y: -MacStage.roof)
                frame?.shape = shape
                guard let shape else {
                    MacStage.pool(c, glow, 0.34 * max(waking ? Self.breathingLight(nil, breath) : 0, light, mood == .waking ? 0 : 0.10 / 0.34))
                    return
                }
                if let desk {
                    MacPainter.draw(desk, finish, in: c, pose: pose(shape), glow: glow)
                } else {
                    MacPainter.draw(shape, finish, in: c, cx: 220, scale: scale, pose: pose(shape), glow: glow)
                }
                if let frame { (frame.desk, frame.finish, frame.glow, frame.scale, frame.lid, frame.light) = (desk, finish, glow, scale, lid, light) }
            }
        }
    }

    private func pose(_ shape: MacModel.Shape) -> MacPainter.Pose {
        if desk != nil {
            return .init(lid: lid, light: max(light, waking ? Self.breathingLight(shape, breath) : 0),
                         lamp: waking ? 0.12 + 0.88 * breath : MacPainter.smooth(0.5, 1, lid))
        }
        guard MacPainter.kind(shape).body == .laptop else {
            return .init(lid: 1, light: max(light, waking ? Self.breathingLight(shape, breath) : 0))
        }
        let closed = lid < 0.2
        // The light through the gap appears with the gap itself.
        let gap = min(1, lid / 0.05)
        return .init(lid: lid + (waking && closed ? breath * 0.022 * gap : 0), light: closed ? 0 : light,
                     slit: !closed ? 0 : waking ? (0.45 + 0.55 * breath) * gap : lid > 0.005 ? 0.5 * gap : 0)
    }

    private func symbol(_ shape: MacModel.Shape) -> some View {
        let lit = max(light, waking ? breath : 0)
        // Displays aren't Apple's: they stay, and the symbol stands where the Mac does.
        let place = desk?.machine ?? CGRect(x: 220 - 130 * scale, y: 566 - 150 * scale, width: 260 * scale, height: 150 * scale)
        let bright = desk == nil ? lit : waking ? breath : lid
        return Canvas { c, _ in
            c.translateBy(x: MacStage.margin, y: -MacStage.roof)
            if let desk {
                for part in [MacPainter.Part.ground, .lid] where part == .ground || !desk.alone {
                    MacPainter.draw(desk, finish, in: c, pose: pose(shape), glow: glow, part: part)
                }
            } else {
                MacStage.pool(c, glow, 0.30 * lit)
            }
        }
        .overlay(alignment: .topLeading) {
            DeviceArt.image(shape).resizable().scaledToFit()
                .foregroundStyle(.white.opacity(0.35 + 0.50 * bright))
                .frame(width: place.width, height: max(place.height, 40), alignment: .bottom)
                .offset(x: place.minX + MacStage.margin, y: place.maxY - max(place.height, 40) - MacStage.roof)
        }
    }
}

/// The desk and everything on it. Laid out on a 440 × 956 page and made smaller where there is less room.
struct MacStage: View {
    struct Item: Identifiable {
        var id: SavedHost.ID
        var shape: MacModel.Shape?
        var finish: MacFinish?
        var displays: [MacDisplay]?
        var glow: MacGlow
        var mood: MacMood
        var wasAsleep: Bool
    }
    /// No items: an empty desk with light waiting on it.
    let items: [Item]
    let index: Int
    let frame: ScreenFrame
    /// The whole display, and the coordinates of this view in it.
    let display: CGSize
    let pageTop: CGFloat
    let pageLeading: CGFloat
    /// How large it may be drawn: 1 on iPhone, more where there is room for it.
    var most = 1.0
    /// Something else stands to the right of it: the next Mac fades away before that.
    var ends = false
    /// nil: the Mac can't be changed now.
    var turn: ((Int) -> Void)?

    @State private var drag = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The part of the page the Macs are drawn on, with room at the sides for the light on the desk.
    static let top = 230.0, bottom = 710.0, margin = 60.0
    /// They are painted up to here: a display standing upright is higher than any Mac.
    static let roof = 150.0
    /// How much higher than usual the tallest of them is.
    private var tall: Double {
        max(0, min(Self.top - Self.roof, items.compactMap { i in
            i.shape.flatMap { MacDesk($0, displays: i.displays, aspect: i.glow.aspect, scale: scale) }.map { Self.top - $0.highest }
        }.max() ?? 0))
    }
    private static let crowd = 0.84, gap = 34.0

    static func pool(_ c: GraphicsContext, _ glow: MacGlow, _ a: Double) {
        MacPainter.oval(c, CGPoint(x: 220, y: 560), 210, 74,
                        [(0, 1), (0.35, 0.59), (0.7, 0.147), (1, 0)].map { ($0.0, glow.color(a * $0.1)) })
    }

    private var scale: Double { items.count > 1 ? Self.crowd : 1 }

    /// How far each Mac stands from the first.
    private var places: [Double] {
        let half = items.map { i in
            i.shape.flatMap { MacDesk($0, displays: i.displays, aspect: i.glow.aspect, scale: scale)?.half } ?? (i.shape.map { MacPainter.kind($0).px } ?? 280) * scale / 2
        }
        var x = [0.0]
        for i in items.indices.dropFirst() { x.append(x[i - 1] + half[i - 1] + Self.gap + half[i]) }
        return x
    }

    var body: some View {
        GeometryReader { slot in
            let here = slot.frame(in: .named(ConnectView.page))
            let s = max(0.2, min(most, slot.size.width / 440, slot.size.height / (470 + tall)))
            // A tall page (iPad) has its desk lower; a low one keeps it above the text.
            let lower = display.height > 1000 ? (display.height - 956 * s) / 2 : 0
            let shift = most > 1 ? here.midY + pageTop - (Self.top - tall + Self.bottom) / 2 * s   // in the middle of its place
                : max(here.minY + pageTop - (Self.top - tall) * s, min(lower, here.maxY + pageTop - Self.bottom * s))
            let y0 = shift - here.minY - pageTop   // the page's top, in this view
            let floor = y0 + 590 * s
            ZStack(alignment: .topLeading) {
                LinearGradient(stops: [.init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(0.045), location: 0.36),
                                       .init(color: .white.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(width: 3000, height: 350 * s)
                    .position(x: slot.size.width / 2, y: floor + 55 * s)
                Group {
                    if items.isEmpty {
                        Canvas { c, _ in
                            c.scaleBy(x: max(1, s), y: max(1, s))
                            c.translateBy(x: Self.margin, y: -Self.roof)
                            Self.pool(c, .ivory, 0.34)
                        }
                        .modifier(OnPage(s: s, x: slot.size.width / 2, y: y0))
                    } else {
                        let x = places
                        let at = min(max(0, index), items.count - 1)
                        let seen = min(max(-0.25, Double(at) - drag), Double(items.count) - 0.75)
                        let k = min(max(0, Int(seen.rounded(.down))), max(0, items.count - 2))
                        let camera = items.count > 1 ? x[k] + (x[k + 1] - x[k]) * (seen - Double(k)) : 0
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            if abs(i - at) <= 2 {
                                MacOnDesk(shape: item.shape, finish: item.finish, displays: item.displays, glow: item.glow, mood: item.mood, wasAsleep: item.wasAsleep, scale: scale,
                                          frame: i == at ? frame : nil)
                                    .modifier(OnPage(s: s, x: slot.size.width / 2 + (x[i] - camera) * s, y: y0))
                                    .opacity(1 - 0.62 * min(1, abs(Double(i) - seen)))
                            }
                        }
                    }
                }
                .modifier(FadeOut(on: ends && items.count > 1, width: slot.size.width))
                if items.count > 1 {
                    HStack(spacing: 9) {
                        ForEach(items.indices, id: \.self) { i in
                            Circle().fill(i == index ? .white : Color(white: 0.34)).frame(width: 7, height: 7)
                        }
                    }
                    .position(x: slot.size.width / 2, y: min(y0 + 706 * s, slot.size.height - 6))
                }
            }
            .environment(\.macFineness, max(1, s))
            .onAppear { place(slot, s, shift) }
            .onChange(of: [slot.size.width, slot.size.height, shift, here.midX]) { _, _ in place(slot, s, shift) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 12)
                .onChanged { if turn != nil { drag = $0.translation.width / (300 * s) } }
                .onEnded { g in
                    let next = abs(g.translation.width) > 36 ? index + (g.translation.width < 0 ? 1 : -1) : index
                    withAnimation(reduceMotion ? .linear(duration: 0.18) : .settle(0.42)) {
                        drag = 0
                        if next != index, items.indices.contains(next) { turn?(next) }
                    }
                }, including: items.count > 1 ? .all : .none)
        }
        .accessibilityHidden(true)   // the name and the state above and below say it in words
    }

    private func place(_ slot: GeometryProxy, _ s: Double, _ shift: Double) {
        let here = slot.frame(in: .named(ConnectView.page))
        frame.toPage = CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: pageLeading + here.midX - 220 * s, ty: shift)
        frame.display = display
        frame.clear = here.minY + pageTop
    }

    private struct FadeOut: ViewModifier {
        let on: Bool, width: CGFloat
        func body(content: Content) -> some View {
            if on {
                content.mask(alignment: .topLeading) {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 90)
                    }
                    .frame(width: width + 400, height: 3000)
                    .offset(x: -400, y: -1000)
                }
            } else { content }
        }
    }

    /// Puts a drawing made in page points at its place.
    private struct OnPage: ViewModifier {
        let s: Double, x: Double, y: Double
        func body(content: Content) -> some View {
            let fine = max(1, s)   // larger than its own points: drawn that large, not blown up
            content
                .frame(width: (440 + margin * 2) * fine, height: (MacStage.bottom - MacStage.roof) * fine)
                .scaleEffect(s / fine)
                .position(x: x, y: y + (MacStage.roof + MacStage.bottom) / 2 * s)
        }
        private var margin: Double { MacStage.margin }
    }
}

/// How much finer than its own points a Mac is drawn.
private struct MacFineness: EnvironmentKey { static let defaultValue = 1.0 }
extension EnvironmentValues {
    var macFineness: Double {
        get { self[MacFineness.self] }
        set { self[MacFineness.self] = newValue }
    }
}
