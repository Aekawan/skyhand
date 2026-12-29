import RemoteProtocol
import SwiftUI
import UIKit

/// The drawn Mac says hello: a word writes itself on its screen, then makes way for the desktop picture. All
/// of them, one after the other, when the app is opened, the iPhone's own language first; a single one when the Mac
/// wakes up while it is looked at; and over and over on the empty desk before a Mac is paired.
///
/// It lies over the home page and is moved by Core Animation, so it takes nothing from a connection being made. Any
/// touch, and the Mac's own picture arriving, ends it at once.
@MainActor
final class Greeting {
    let view = GreetingView()
    private let frame: ScreenFrame
    private var telling: Task<Void, Never>?, resting: Task<Void, Never>?
    /// What is owed: all of them, as the app was just opened, or one word, as this Mac just woke.
    private enum Due { case round, word }
    private var due: Due? = .round
    private var now = Stage()
    private var away: Date?
    /// The Mac's own screen is there, or on its way.
    var covered = false {
        didSet {
            if covered {
                end()
                // Straight to the screen: the word belonged to the opening, not to coming back from there.
                if let mac = now.mac, Words.met(mac) { due = nil }
            } else if oldValue { start() }
        }
    }

    /// What the home page shows.
    struct Stage: Equatable {
        /// The Mac in the middle; nil: an empty desk.
        var mac: SavedHost.ID?
        var mood = MacMood.dark
        /// Seen, with nothing over it.
        var open = false
    }

    init(frame: ScreenFrame) {
        self.frame = frame
        view.touched = { [weak self] in self?.end() }
    }

    func show(_ stage: Stage) {
        let before = now
        guard stage != before else { return }
        now = stage
        if stage.mac != before.mac || !stage.open || !lit(stage) { end() }
        if stage.mac == before.mac, stage.mac != nil, stage.mood == .ready, [.asleep, .away, .waking].contains(before.mood), due == nil { due = .word }
        start()
    }

    /// Back after a while is like opening it anew.
    func wentAway() { if away == nil { away = Date() }; end() }
    func cameBack() {
        if let away, Date().timeIntervalSince(away) > 30 * 60 { due = .round }
        away = nil
        start()
    }

    /// The live picture is there, or a finger.
    private func end() {
        guard telling != nil else { return }
        telling?.cancel()
        telling = nil
        view.fade(0.16)
        // The empty desk goes on later.
        guard now.mac == nil else { return }
        resting?.cancel()
        resting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.due = .round
            self?.start()
        }
    }

    private func lit(_ s: Stage) -> Bool { s.mac == nil || s.mood == .ready || s.mood == .checking || s.mood == .login }

    private func start() {
        guard telling == nil, let due, now.open, !covered, lit(now), away == nil else { return }
        guard now.mac == nil || DeviceArt.current == .drawn else { return }
        resting?.cancel()
        let mac = now.mac
        telling = Task { [weak self] in
            await self?.tell(mac, due)
            if !Task.isCancelled { self?.telling = nil }
        }
    }

    private var ready: Bool { frame.shape != nil && frame.lid >= 0.995 }

    private func tell(_ mac: SavedHost.ID?, _ what: Due) async {
        // Until the start picture is gone and the lid is open.
        try? await Task.sleep(for: .milliseconds(mac == nil ? 700 : 480))
        for _ in 0..<60 where mac != nil && !ready { try? await Task.sleep(for: .milliseconds(50)) }
        // Still closed: later, when it opens.
        guard !Task.isCancelled, mac == nil || ready, let place = mac == nil ? GreetingView.Place(desk: frame) : GreetingView.Place(screen: frame) else { return }
        var words = what == .word ? Words.others().prefix(1) : (Words.own() + Words.others())[...]
        due = nil
        if let mac { Words.meet(mac) }
        view.dim(true, place)
        // The first one takes its time; a whole round of them at that pace would be 40 seconds.
        var brisk = false
        while let word = words.popFirst(), !Task.isCancelled {
            if mac == nil { words.append(word) }   // the empty desk waits as long as it takes
            Words.shown(word)
            let time = view.write(word, place, frame.glow, brisk: brisk), last = words.isEmpty
            try? await Task.sleep(for: .seconds(time + (last ? 1.1 : mac == nil ? 0.9 : brisk ? 0.42 : 0.7)))
            guard !Task.isCancelled else { return }
            let gone = last ? 0.7 : mac == nil ? 0.4 : 0.24
            view.fade(gone, light: last)
            try? await Task.sleep(for: .seconds(gone))
            brisk = mac != nil
        }
    }

    /// Whose turn it is, and which Macs have been greeted before.
    private enum Words {
        private static let store = UserDefaults.standard
        private static var mine: String? {
            #if DEBUG
            if let one = store.string(forKey: "hello") { return one }
            #endif
            return Locale.preferredLanguages.first.map { String($0.prefix(2)) }
        }
        /// In the iPhone's own language.
        static func own() -> [HelloWord] { HelloWord.all.filter { $0.id == mine } }
        /// The others, going on after the last one that was seen: a round may have been ended by a touch.
        static func others() -> [HelloWord] {
            let all = HelloWord.all.filter { $0.id != mine }, i = (all.firstIndex { $0.id == store.string(forKey: "helloLast") } ?? -1) + 1
            return Array(all[i...] + all[..<i])
        }
        static func shown(_ word: HelloWord) { if word.id != mine { store.set(word.id, forKey: "helloLast") } }
        static func met(_ id: SavedHost.ID) -> Bool { (store.stringArray(forKey: "helloMet") ?? []).contains("\(id)") }
        static func meet(_ id: SavedHost.ID) {
            if !met(id) { store.set((store.stringArray(forKey: "helloMet") ?? []) + ["\(id)"], forKey: "helloMet") }
        }
    }
}

/// Covers the display and lets every touch through.
final class GreetingView: UIView {
    /// Where a word is written: a flat piece of the size the screen has there, and how it is bent to lie on it.
    struct Place {
        var size: CGSize, middle: CGPoint
        var bend = CATransform3DIdentity
        /// The corners of the screen; nil: there is no screen, only air.
        var corner: CGFloat?
        /// How much of the height a word takes at most.
        static let tall = 0.42

        /// The screen of the drawn Mac.
        @MainActor init?(screen frame: ScreenFrame) {
            guard let shape = frame.shape else { return nil }
            if let desk = frame.desk, desk.alone {   // in the air between the page's title and the Mac
                let top = desk.top, room = top - (frame.clear - frame.toPage.ty) / frame.toPage.a, high = min(92, room - 36)
                guard high >= 36 else { return nil }   // a Mac Pro on a small iPhone reaches up to the title
                let gap = min(40, (room - high) / 2)
                size = CGSize(width: 440 * frame.toPage.a, height: high / Self.tall * frame.toPage.a)
                middle = CGPoint(x: 220, y: top - gap - high / 2).applying(frame.toPage)
                return
            }
            let scene = MacScene(shape, scale: frame.scale, desk: frame.desk), camera = scene.home(frame.toPage)
            size = CGSize(width: scene.lit.width * camera.scale, height: scene.lit.height * camera.scale)
            middle = camera.at
            let flat = CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height)
            bend = CATransform3D(scene.bend(flat: flat, width: scene.lit.width, now: camera), around: middle)
            corner = scene.desk != nil ? MacPainter.corner * frame.toPage.a : scene.kind.notch ? 3.4 * camera.scale : 1
        }

        /// Over the light on an empty desk.
        @MainActor init?(desk frame: ScreenFrame) {
            guard frame.display.width > 0 else { return nil }
            size = CGSize(width: 440 * frame.toPage.a, height: 270 * frame.toPage.a)
            middle = CGPoint(x: 220, y: 425).applying(frame.toPage)
        }
    }

    var touched: () -> Void = {}
    private let board = CALayer(), dimmed = CALayer(), word = CALayer(), shadow = CAShapeLayer(), face = CALayer(), written = CAShapeLayer()
    private lazy var finger = AnyTouch { [weak self] in self?.touched() }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        layer.addSublayer(board)
        board.addSublayer(dimmed)
        board.addSublayer(word)
        word.addSublayer(shadow)
        word.addSublayer(face)
        face.mask = written
        dimmed.backgroundColor = UIColor.black.cgColor
        dimmed.opacity = 0
        for l in [shadow, written] {
            l.fillColor = nil
            l.lineCap = .round
            l.lineJoin = .round
            l.strokeColor = UIColor.black.cgColor
        }
        shadow.shadowColor = UIColor.black.cgColor
        word.opacity = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        finger.view?.removeGestureRecognizer(finger)
        window?.addGestureRecognizer(finger)
    }

    func dim(_ on: Bool, _ place: Place) {
        still {
            board.transform = CATransform3DIdentity
            board.bounds = CGRect(origin: .zero, size: place.size)
            board.position = place.middle
            board.transform = place.bend
            dimmed.frame = board.bounds
            dimmed.cornerRadius = place.corner ?? 0
        }
        if place.corner != nil { to(dimmed, on ? 0.5 : 0, 0.5) }
    }

    /// Lets it write itself; returns how long that takes.
    func write(_ hello: HelloWord, _ place: Place, _ glow: MacGlow, brisk: Bool = false) -> Double {
        let quiet = UIAccessibility.isReduceMotionEnabled
        let b = hello.path.boundingBoxOfPath, area = place.size
        // The pen is as good as the same for all; only long words are smaller.
        let k = min(area.width * 0.62 / b.width, area.height * Place.tall / max(240, b.height)), pen = HelloWord.pen * k
        var t = CGAffineTransform(translationX: area.width / 2, y: area.height / 2).scaledBy(x: k, y: k)
        let path = hello.path.copy(using: &t) ?? hello.path
        still {
            word.removeAllAnimations()
            word.frame = CGRect(origin: .zero, size: area)
            face.frame = word.bounds
            face.contentsScale = UIScreen.main.scale
            face.contents = Self.relief(path, pen, area, glow, on: place.corner != nil)
            for l in [shadow, written] {
                l.frame = word.bounds
                l.contentsScale = UIScreen.main.scale
                l.path = path
                l.lineWidth = pen
                l.removeAllAnimations()
            }
            shadow.strokeColor = UIColor.black.withAlphaComponent(place.corner == nil ? 0 : 0.3).cgColor
            shadow.shadowOpacity = 0.75
            shadow.shadowRadius = pen * 0.75
            shadow.shadowOffset = CGSize(width: 0, height: pen * 0.5)
            word.opacity = quiet ? 0 : 1
        }
        guard !quiet else { to(word, 1, 0.3); return 0.6 }
        let time = brisk ? min(1.25, max(0.75, hello.length / 2100)) : min(2.1, max(1.1, hello.length / 1250))
        for l in [shadow, written] {
            let a = CABasicAnimation(keyPath: "strokeEnd")
            a.fromValue = 0
            a.toValue = 1
            a.duration = time
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0.42, 0.05, 0.42, 1)
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            l.add(a, forKey: "write")
        }
        return time
    }

    /// The word goes, and with the last one the picture on the screen gets its light back.
    func fade(_ time: Double, light: Bool = true) {
        to(word, 0, light ? time * 0.7 : time)
        if light { to(dimmed, 0, time) }
    }

    private func to(_ l: CALayer, _ value: Float, _ time: Double) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = l.presentation()?.opacity ?? l.opacity
        a.toValue = value
        a.duration = time
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        still { l.opacity = value }
        l.add(a, forKey: "opacity")
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    /// The surface of the letters, as if pressed out of the picture behind them: warm white with some of its colours,
    /// lit from the top left. Only the pen's way cuts it out.
    private static func relief(_ path: CGPath, _ pen: CGFloat, _ size: CGSize, _ glow: MacGlow, on screen: Bool) -> CGImage? {
        let small = ImageRenderer(content: Canvas { c, s in glow.paint(c, CGRect(origin: .zero, size: s)) }.frame(width: 9, height: 6))
        small.scale = 1
        let colours = small.cgImage
        let shape = path.copy(strokingWithWidth: pen, lineCap: .round, lineJoin: .round, miterLimit: 1).normalized(using: .winding)
        let all = CGRect(origin: .zero, size: size)
        return UIGraphicsImageRenderer(size: size).image { r in
            let c = r.cgContext
            UIColor(red: 1, green: 0.99, blue: 0.965, alpha: 1).setFill()
            c.fill(all)
            if let colours {
                c.interpolationQuality = .high
                UIImage(cgImage: colours).draw(in: all, blendMode: .normal, alpha: screen ? 0.16 : 0.06)
            }
            // Everything but the word throws its shadow, and its light, into it.
            let around = CGMutablePath()
            around.addRect(all.insetBy(dx: -40, dy: -40))
            around.addPath(shape)
            c.addPath(shape)
            c.clip()
            let px = UIScreen.main.scale   // shadows are measured in pixels
            for (dx, dy, blur, color) in [(-0.10, -0.20, 0.42, UIColor(red: 0.16, green: 0.15, blue: 0.20, alpha: 0.50)), (0.07, 0.11, 0.14, UIColor.white)] {
                c.saveGState()
                c.setShadow(offset: CGSize(width: dx * pen * px, height: dy * pen * px), blur: blur * pen * px, color: color.cgColor)
                c.setFillColor(UIColor.black.cgColor)
                c.addPath(around)
                c.fillPath(using: .evenOdd)
                c.restoreGState()
            }
        }.cgImage
    }
}

/// Notices every touch of the window and takes none.
private final class AnyTouch: UIGestureRecognizer {
    private let seen: () -> Void
    init(_ seen: @escaping () -> Void) {
        self.seen = seen
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { seen(); state = .failed }
}

struct GreetingLayer: UIViewRepresentable {
    let greeting: Greeting
    func makeUIView(context: Context) -> GreetingView { greeting.view }
    func updateUIView(_ view: GreetingView, context: Context) {}
}
