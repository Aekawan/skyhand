import RemoteProtocol
import simd
import SwiftUI

/// Into the Mac and back out of it: a camera moves from the home page to the drawn Mac's screen, on which the live
/// picture already is, until that fills the display; leaving goes the same way back.
///
/// The pieces of the Mac are painted before the flight and only bent on the way, and the whole way is handed to Core
/// Animation at once. So it runs in the system's own process at the display's full rate, whatever this app is doing at
/// that moment: opening the connection, decoding, building a page.
@MainActor
final class MacFlight {
    /// The drawn Mac as it stands on the home page; written there.
    let frame = ScreenFrame()
    /// Holds the live picture. Set by itself when it comes on the display.
    weak var view: RemoteScreenView? {
        didSet {
            guard let view, view !== oldValue else { return }
            glide = nil
            turn += 1
            listen()
            prepare()
            rest()
            view.layer.insertSublayer(stage, below: view.picture)
            view.layer.insertSublayer(bezel, above: view.picture)
            view.layer.insertSublayer(before, above: bezel)
            DispatchQueue.main.async { [weak self] in self?.load() }
        }
    }

    private struct Made: Equatable { var shape: MacModel.Shape, desk: MacDesk?, finish: MacFinish?, light: String, page: CGAffineTransform, display: CGSize }
    private var made: Made?
    private var scene: MacScene?
    private let stage = CALayer(), room = CALayer(), band = CAGradientLayer(), shade = CALayer(), bezel = CALayer(), off = CALayer()
    /// What stands before the live picture: a Mac without a screen of its own, and the desk its picture comes up from.
    private let before = CALayer(), table = CALayer(), sheen = CAGradientLayer()
    private var pieces: [(part: MacScene.Part, layer: CALayer)] = []

    private var glide: Glide?
    private var since = 0.0
    /// `lid` and `light`: how the home page shows the Mac when it starts.
    private var way: (home: MacScene.Camera, close: MacScene.Camera, place: CGRect, lid: Double, light: Double, zoom: CGFloat, offset: CGPoint)?
    private var turn = 0

    private var listening: NSObjectProtocol?
    private func listen() {
        guard listening == nil else { return }
        listening = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.flying else { return }
                self.made = nil   // painted again for the next flight
                for (_, l) in self.pieces { l.contents = nil }
            }
        }
    }

    // MARK: Getting ready

    /// Paints the pieces, if they aren't yet. Done while the connection is being made, so nothing is left for the start.
    private func prepare() {
        guard let shape = frame.shape, DeviceArt.current == .drawn else { return }
        let now = Made(shape: shape, desk: frame.desk, finish: frame.finish, light: frame.glow.key, page: frame.toPage, display: frame.display)
        guard made != now else { return }
        made = now
        let scene = MacScene(shape, scale: frame.scale, desk: frame.desk)
        self.scene = scene
        still {
            for l in [stage, before] { l.sublayers?.forEach { $0.removeFromSuperlayer() } }
            room.backgroundColor = UIColor(Theme.background).cgColor
            table.backgroundColor = room.backgroundColor
            table.masksToBounds = true
            for l in [band, sheen] {
                l.colors = [0, 0.045, 0].map { UIColor(white: 1, alpha: $0).cgColor }
                l.locations = [0, 0.36, 1]
            }
            table.addSublayer(sheen)
            shade.backgroundColor = UIColor.black.cgColor
            off.backgroundColor = UIColor.black.cgColor
            pieces = scene.pieces.map { ($0, layer($0, scene)) }
            let screen = layer(.bezel, scene)
            (bezel.contents, bezel.frame, bezel.contentsScale) = (screen.contents, screen.frame, screen.contentsScale)
            for l in [bezel, off] + pieces.map(\.layer) { l.allowsEdgeAntialiasing = true }
            for l in [room, band] + pieces.filter({ !scene.before($0.part) }).map(\.layer) + [shade, off] { stage.addSublayer(l) }
            if scene.desk?.alone == true { before.addSublayer(table) }
            for (part, l) in pieces where scene.before(part) { before.addSublayer(l) }
        }
    }

    /// Hands the pieces to the display once, unseen behind the home page: the first time takes a few frames.
    private func load() {
        guard glide == nil, view?.window != nil else { return }
        still { for l in [stage, bezel, before] { l.isHidden = false } }
        CATransaction.flush()
        still { for l in [stage, bezel, before] { l.isHidden = true } }
    }

    /// One piece as the home page shows it, but finer: the camera comes closer, much closer on its side (landscape).
    private func layer(_ part: MacScene.Part, _ scene: MacScene) -> CALayer {
        let l = CALayer(), page = frame.toPage
        let box = scene.box(part)
        let (shape, finish, glow, scale) = (scene.shape, frame.finish, frame.glow, frame.scale)
        let drawing = ImageRenderer(content: Canvas { c, _ in
            c.translateBy(x: -box.minX, y: -box.minY)
            if let desk = scene.desk {
                MacPainter.draw(desk, finish, in: c, glow: glow, part: part)
            } else {
                MacPainter.draw(part, of: shape, finish, in: c, cx: 220, scale: scale, glow: glow)
            }
        }.frame(width: box.width, height: box.height))
        let now = (scene.desk.map { $0.rect($0.panels[0]).width } ?? scene.kind.px * frame.scale) * page.a, closer = min(max(1.35, min(frame.display.width / now, frame.display.height / now * 1.5)), 4)
        let fine: Double = switch part { case .ground: 0.5; case .deck, .front: min(closer * 1.5, 4); default: closer }
        drawing.scale = UIScreen.main.scale * page.a * fine
        l.contents = drawing.cgImage
        l.frame = box.applying(page)
        return l
    }

    // MARK: Flying

    /// Whether the pieces can stand in for the Mac on the home page: not if it is still (nearly) closed.
    var fits: Bool { frame.lid > 0.4 }
    var flying: Bool { glide != nil }

    /// `place`: where the live picture stands on the display when it fills it. `near` is called shortly
    /// before the end, `end` when nothing moves any more; neither when it is sent the other way before.
    /// False: there is no drawn Mac to fly to.
    func fly(in inwards: Bool, place: CGRect, near: @escaping () -> Void = {}, end: @escaping () -> Void) -> Bool {
        prepare()
        guard let view, let scene, made != nil, scene.shape == frame.shape else { return false }
        // On the way out what else has changed goes first, not out of the time for the way. On the way in it starts in
        // the very frame in which the home page makes room: Core Animation fills in the time when all that is committed.
        if !inwards { CATransaction.flush() }
        let now = CACurrentMediaTime(), pace = inwards ? 11.5 : 12.5
        if glide != nil, let t = bezel.animation(forKey: "opacity")?.beginTime, t > 0 { since = t }
        let from = glide?.at(now - since) ?? (u: inwards ? 0 : 1, speed: 0, push: 0)
        let glide = Glide(from: from.u, speed: from.speed, push: from.push, to: inwards ? 1 : 0, pace: pace)
        let fresh = self.glide == nil
        self.glide = glide
        since = now
        if fresh || way?.place != place {
            let z = view.zoomed
            way = (scene.home(frame.toPage), scene.close(place), place, inwards ? max(0.4, frame.lid) : 1, inwards ? frame.light : 1, z.zoom, z.offset)
        }
        turn += 1
        let turn = turn, steps = max(2, Int((glide.duration * 120).rounded(.up)))
        var us = (0...steps).map { glide.at(Double($0) / 120).u }
        us[steps] = glide.target
        var time = Double(steps) / 120
        #if DEBUG
        if let hold = UserDefaults.standard.string(forKey: "flightHold").flatMap(Double.init) { us = [hold, hold]; time = 60 }   // for pictures of the way
        #endif
        shade.shadowRadius = CGFloat(turn % 2)   // seen by nobody, but now there is a transaction for what follows to be part of
        still {
            stage.frame = view.bounds
            room.frame = view.bounds
            shade.frame = view.bounds
            let page = frame.toPage, floor = page.ty + 645 * page.a
            band.frame = CGRect(x: 0, y: floor - 175 * page.a, width: view.bounds.width, height: 350 * page.a)
            before.frame = view.bounds
            for l in [stage, bezel, before] { l.isHidden = false }
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.turn == turn else { return }
                    self.glide = nil
                    if inwards { self.rest() }
                    end()
                }
            }
            move(scene, us, time, at: inwards ? 0 : now)
        }
        if !inwards { CATransaction.flush() }   // on its way before anything else is done here
        guard time < 60 else { return true }
        DispatchQueue.main.async { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + glide.reaches(within: inwards ? 0.03 : 0.16)) {
                if let self, self.turn == turn { near() }
            }
        }
        return true
    }

    /// The live picture alone.
    private func rest() {
        still {
            for l in [stage, bezel, before] { l.isHidden = true }
            for l in [view?.picture, shade, bezel, off, table].compactMap({ $0 }) + pieces.map(\.layer) { l.removeAllAnimations() }
        }
    }

    private func move(_ scene: MacScene, _ us: [Double], _ time: Double, at start: Double) {
        guard let view, let way else { return }
        let origin = view.convert(CGPoint.zero, to: nil)
        let cameras = us.map { MacScene.between(way.home, way.close, $0) }
        // A lid still opening goes on opening.
        let lids = us.map { MacPainter.lerp(way.lid, 1, MacPainter.smooth(0, 0.5, $0)) }
        func animate(_ l: CALayer, _ key: String, _ values: [Any]) {
            let a = CAKeyframeAnimation(keyPath: key)
            a.values = values
            a.duration = time
            a.beginTime = start
            a.fillMode = .both
            a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            l.add(a, forKey: key)
        }
        // A picture that was zoomed in: the whole room is seen through that lens, which goes back to normal on the way.
        let middle = CGPoint(x: view.picture.position.x + origin.x, y: view.picture.position.y + origin.y)
        let lens = us.map { u in
            let k = MacPainter.smooth(0, 1, u), z = pow(way.zoom, k), t = way.zoom > 1.001 ? (z - 1) / (way.zoom - 1) : k
            return simd_double3x3(rows: [[z, 0, middle.x * (1 - z) + way.offset.x * t], [0, z, middle.y * (1 - z) + way.offset.y * t], [0, 0, 1]])
        }
        func bend(_ l: CALayer, _ m: (Int) -> simd_double3x3) {
            let stands = CGPoint(x: l.position.x + origin.x, y: l.position.y + origin.y)
            animate(l, "transform", us.indices.map { CATransform3D(lens[$0] * m($0), around: stands) })
        }
        func fade(_ l: CALayer, _ f: (Double) -> Double) { animate(l, "opacity", us.map(f)) }

        // With no display connected, the picture comes up from the desk behind the Mac.
        let alone = scene.desk?.alone == true
        let sunk = us.map { alone ? scene.lit.height * (1 - MacPainter.smooth(0, 0.34, $0)) : 0 }
        func part(_ p: MacScene.Part) -> (Int) -> simd_double3x3 {
            { scene.bend(p, home: way.home, now: cameras[$0], lid: lids[$0], sunk: p == .lid || p == .bezel ? sunk[$0] : 0) }
        }
        for (p, l) in pieces { bend(l, part(p)) }
        bend(bezel, part(.bezel))
        let width = scene.picture(way.place).width
        bend(view.picture) { scene.bend(flat: way.place, width: width, now: cameras[$0], lid: lids[$0], sunk: sunk[$0]) }
        // Around a live picture of another shape the screen is black.
        let all = CGSize(width: 400, height: 400 * scene.lit.height / scene.lit.width)
        off.bounds = CGRect(origin: .zero, size: all)
        off.position = CGPoint(x: way.place.midX - origin.x, y: way.place.midY - origin.y)
        let screen = CGRect(x: way.place.midX - all.width / 2, y: way.place.midY - all.height / 2, width: all.width, height: all.height)
        bend(off) { scene.bend(flat: screen, width: scene.lit.width, now: cameras[$0], lid: lids[$0], sunk: sunk[$0]) }
        if alone, let desk = scene.desk {   // the desk hides what hasn't come up yet
            let edge = desk.on(0, 0, 0).applying(frame.toPage).y - origin.y
            table.frame = CGRect(x: -view.bounds.width, y: edge, width: view.bounds.width * 3, height: view.bounds.height * 2)
            sheen.frame = CGRect(x: 0, y: band.frame.minY - edge, width: table.bounds.width, height: band.frame.height)
            bend(table) { scene.bend(.lid, home: way.home, now: cameras[$0]) }
            fade(table) { 1 - MacPainter.smooth(0.36, 0.6, $0) }
        }
        // The screen wakes with the live picture. The eye gets used to its light, and the room around it goes dark.
        for l in [view.picture, off] { fade(l) { MacPainter.smooth(0, 0.14, $0) } }
        fade(shade) { MacPainter.smooth(0.36, 1, $0) }
        // A Mac whose light is still coming up goes on getting brighter.
        func lit(_ u: Double, from dark: Double) -> Double { MacPainter.lerp(dark, 1, MacPainter.smooth(0, 0.3, u)) }
        for (p, l) in pieces {
            guard scene.desk != nil, p != .lid else { fade(l) { lit($0, from: way.light) }; continue }
            // The Mac in front of its displays is seen by more than their light, and is gone when we stand before them.
            let dark = p == .ground ? way.light : 0.55 + 0.45 * way.light
            fade(l) { lit($0, from: dark) * (1 - MacPainter.smooth(0.34, 0.82, $0)) }
        }
        fade(bezel) { lit($0, from: way.light) * (1 - MacPainter.smooth(0.55, 0.95, $0)) }
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

extension MacScene {
    /// The part of the 440-point page a piece is painted on.
    func box(_ p: Part) -> CGRect {
        if let desk { return desk.box(p) }
        let c = home(.identity)
        func on(_ part: Part, _ a: Double, _ b: Double) -> CGPoint {
            let q = c.sees(plane(part)) * SIMD3(a, b, 1)
            return CGPoint(x: q.x / q.z, y: q.y / q.z)
        }
        func around(_ part: Part, _ a: Double, _ b0: Double, _ b1: Double) -> CGRect {
            let q = [on(part, -a, b0), on(part, a, b0), on(part, -a, b1), on(part, a, b1)]
            let x = q.map(\.x), y = q.map(\.y)
            return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
        }
        let w = kind.w / 2, d = kind.d / 2
        switch (p, kind.body) {
        case (.ground, _): return CGRect(x: -60, y: 440, width: 560, height: 270)
        case (.lid, .laptop), (.bezel, .laptop): return around(.lid, w, -10, kind.lidLength).insetBy(dx: -8, dy: -8)
        case (.deck, .laptop): return around(.deck, w, -d, d).insetBy(dx: -4, dy: -4)
        case (.front, .laptop): return around(.front, w, -4, kind.h - kind.lid + 8).insetBy(dx: -8, dy: -6)
        case (.lid, .iMac), (.bezel, .iMac): return around(.lid, w, 50, kind.h + 14).insetBy(dx: -8, dy: -8)
        case (.neck, _): return around(.neck, w * 0.5, -40, 160).insetBy(dx: -8, dy: -20)
        default: return .zero   // Macs without a screen: `MacDesk`
        }
    }
}
