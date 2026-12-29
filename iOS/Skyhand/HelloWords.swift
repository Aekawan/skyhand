import CoreGraphics
import Foundation

/// "Hello" in many languages, as the path of a pen: drawn for Skyhand point by point, from no font. A round pen of one
/// width follows it, so a word can write itself.
///
/// A stroke is a list of points "x,y" with the baseline at y = 0, y going up. The pen goes through them in one smooth
/// curve. "x,y>90" gives its direction there in degrees; "x,y>90/-90" comes in one way and goes on another.
struct HelloWord: Identifiable {
    let id: String
    let text: String
    let path: CGPath
    /// How far the pen goes.
    let length: Double
    /// How wide the pen is, in the units of `path`.
    static let pen = 17.0

    private init(_ id: String, _ text: String, lean: Double = 0, scale: Double = 1, _ strokes: [String]) {
        self.id = id
        self.text = text
        let path = CGMutablePath()
        var t = CGAffineTransform(a: scale, b: 0, c: lean * scale, d: scale, tx: 0, ty: 0)
        for s in strokes { path.addPath(Pen.curve(s), transform: t) }
        // Its middle at the origin, and y going down as on a display.
        let b = path.boundingBoxOfPath
        t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -b.midX, ty: b.midY)
        self.path = path.copy(using: &t) ?? path
        var length = 0.0, at = CGPoint.zero
        path.copy(dashingWithPhase: 0, lengths: [8, 0]).applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: at = p[0]
            case .addLineToPoint: length += hypot(p[0].x - at.x, p[0].y - at.y); at = p[0]
            case .addQuadCurveToPoint: length += hypot(p[1].x - at.x, p[1].y - at.y); at = p[1]
            case .addCurveToPoint: length += hypot(p[2].x - at.x, p[2].y - at.y); at = p[2]
            default: break
            }
        }
        self.length = length
    }

    /// Joined-up letters, then their dots and accents.
    private init(_ id: String, _ text: String, joined: String) {
        var x = 0.0, strokes: [String] = [], late: [String] = [], now: [String] = []
        var high = false, first = true   // where the letter before ends, and whether there is one
        func lift() { if !now.isEmpty { strokes.append(now.joined(separator: " ")); now = [] } }
        for l in joined {
            guard let g = Self.letters[l] else { lift(); first = true; x += 50; continue }
            if first, !g.lead.isEmpty { now = [Pen.moved(g.lead, x)] }
            if let r = g.reach {
                if !first, !high { now.append(Pen.moved(r, x)) }
                lift()
            }
            for (i, p) in g.line.components(separatedBy: " | ").enumerated() {
                if i > 0 { lift() }
                now.append(Pen.moved(p, x))
            }
            late += g.marks.map { Pen.moved($0, x) }
            (x, high, first) = (x + g.width, g.high, false)
        }
        lift()
        self.init(id, text, lean: 0.18, strokes + late)
    }

    // MARK: The words

    static let all: [HelloWord] = [
        HelloWord("th", "สวัสดี", thai),
        HelloWord("en", "hello", joined: "hello"),
        HelloWord("es", "hola", joined: "hola"),
        HelloWord("fr", "bonjour", joined: "bonjour"),
        HelloWord("ja", "こんにちは", japanese),
        HelloWord("ko", "안녕하세요", korean),
        HelloWord("zh", "你好", chinese),
        HelloWord("ar", "مرحبا", arabic),
        HelloWord("hi", "नमस्ते", hindi),
        HelloWord("it", "ciao", joined: "ciao"),
        HelloWord("de", "hallo", joined: "hallo"),
        HelloWord("pt", "olá", joined: "olá"),
        HelloWord("ru", "привет", joined: "привет"),
        HelloWord("vi", "xin chào", joined: "xin chào"),
    ]

    private static func at(_ x: Double, _ strokes: [String]) -> [String] { strokes.map { Pen.moved($0, x) } }
    private static func ring(_ x: Double, _ y: Double, _ a: Double, _ b: Double) -> String {
        "\(x),\(y + b)>180 \(x - a),\(y)>-90 \(x),\(y - b)>0 \(x + a),\(y)>90 \(x),\(y + b)>180"
    }

    private static let so = ["12,22>90 29,39>0 46,22>-90 29,5>180 12,22>90 20,64 41,84>0 62,54 79,12 89,4>10 101,58>90 89,109 49,132>180 13,118 2,90>-95",
                             "95,115 104,130 108,152>87"]
    private static let thai = so + [
        Pen.moved("75,22>90 58,39>180 41,22>-90 58,5>0 75,22>90 76,82>92 65,118 39,132>180 10,119 2,90>-95", 132),
        "170,154>0 185,169>90 170,184>180 154,168>-90 178,152>0 205,164 214,196>86"] + at(236, so) + at(368, [
        "52,46>180 35,63>90 52,80>0 69,63>-90 44,22 20,4>195 5,52>90 14,104 49,132>0 86,106 96,60>-90 96,2>-90",
        "92,160>180 34,159>180 6,170>90 44,194>0 92,160>-52/90 91,208>91"])

    private static let japanese = at(0, ["26,130>-6 70,126 116,134>22", "24,46>-85 44,18 82,10>0 126,16>10"])
        + at(150, ["84,146>-115 48,72 10,4>-114/66 46,64>0 66,40>-85 88,6>0 130,54>66"])
        + at(306, ["20,138>-98 12,74>-90 22,6>-72", "60,120>-4 90,118 124,122>8", "58,46>-90 76,16 100,9>0 130,14>12"])
        + at(462, ["10,112>-3 66,112 122,120>9", "62,148>-95 50,92 34,52>-108/48 78,80>0 118,42>-90 90,8 50,-2>186"])
        + at(610, ["20,138>-98 12,74>-90 22,6>-72", "52,104>-3 90,103 130,107>7", "94,142>-90 97,70>-90 96,28>-95 74,5>180 56,20>90 78,34>0 130,8>-42"])

    private static let korean = at(0, [ring(44, 106, 32, 32), "106,146 106,60", "106,104 134,104", "28,46>-90 28,24>-90 46,8>0 122,8>0"])
        + at(156, ["14,138>-90 14,96>-90 32,80>0 66,85>9", "84,126 116,126", "84,104 116,104", "116,146 116,60", ring(76, 24, 36, 23)])
        + at(300, ["34,142 66,142", "8,114 92,114", ring(50, 60, 32, 32), "116,146 116,0", "116,74 144,74"])
        + at(462, ["40,130>-92 32,78 4,32>-128", "37,84>-55 64,40>-42", "70,92 94,92", "94,140 94,8", "124,146 124,0"])
        + at(606, [ring(74, 106, 36, 32), "52,60 52,20", "96,60 96,20", "6,18 142,18"])

    private static let chinese = at(0, ["46,146>-112 30,108 4,74>-130", "32,102 32,2", "80,146>-108 70,118 52,94>-132", "72,120>0 128,120>0 138,112>-90 128,92>-112",
                                        "98,92>-90 98,20>-90 82,4>180 72,8", "76,68>-108 56,30>-125", "118,68>-62 138,30>-62"])
        + at(166, ["44,146>-100 32,96 18,56>-108 24,46>-38 66,10>-42", "66,110>-94 48,48 6,4>-138", "2,108 72,108",
                   "86,136>0 128,136>0 132,126>-120 110,100>-140", "110,98>-62 116,66>-90 116,20>-90 100,4>180 88,8", "80,68 150,68"])

    /// From right to left, as it is written.
    private static let arabic = ["398,26>78 424,74>0 450,36>-90 422,3>180 394,16 366,2>180 340,18>95 337,52>92/-86 326,-8 278,-46>188",
                                 "222,58>30 252,72>0 300,42>-18/196 250,22 206,0>180 180,18>95 178,52>90/-90 170,12 150,0>180 126,0>180 104,22>90 104,150>90",
                                 "178,-40 178,-41"]

    private static let hindi = ["80,60>180 34,60>180 14,46>-90 26,32>0 36,40", "84,110 84,0",
                                "136,110>-90 136,48>-90 122,30>180 110,42>90 128,56>0 192,56>0", "192,110 192,0",
                                "222,106>10 256,82>-90 224,58>185/-48 270,2>-48", "240,58>0 300,58>0",
                                "356,74>180 318,66 300,40>-90 324,2>-58", "356,110 356,0", "356,110>122 336,142>150 306,146>200",
                                "-6,110 384,110"]

    /// `lead`: how the pen comes to it at the start of a word. `reach`: a round letter is a stroke of its own, and this is
    /// where the letter before touches it. " | " lifts the pen. `high`: it ends at the top, not on the line.
    private struct Letter { var lead = "", reach: String? = nil, line: String, width: Double, high = false, marks: [String] = [] }
    private static let touch = "11,40>94"
    private static let a = "76,82>122 44,99>180 8,48>-90 40,0>0 72,44>72 82,98>88/-92 79,32>-90 104,0>0"
    private static let n = "20,98>50/-92 20,0>-91/80 40,72 72,98>0 96,62 98,30 124,0>5"
    private static let e = "68,74>90 42,100>180 10,50>-90 48,0>0"
    private static let u = "22,98>72/-92 22,38>-90 52,0>0 82,46 90,98>85/-92 88,32>-90 114,0>0"
    private static let letters: [Character: Letter] = [
        "a": Letter(reach: "8,40>93", line: a, width: 108),
        "á": Letter(reach: "8,40>93", line: a, width: 108, marks: ["52,138>45 78,168>50"]),
        "à": Letter(reach: "8,40>93", line: a, width: 108, marks: ["30,168>-45 60,138>-45"]),
        "b": Letter(lead: "-24,8>12 42,88", line: "72,192>92 50,240>180 26,190>-94 16,60 50,0>0 92,50>90 58,98>180 22,66>-118 | 84,84>-42 102,76>0 122,90>38", width: 118, high: true),
        "c": Letter(reach: touch, line: "72,80>125 44,99>180 8,48>-90 48,0>0", width: 80),
        "e": Letter(lead: "-14,24", line: e, width: 78),
        "h": Letter(lead: "-24,8>12 42,88", line: "70,192>92 48,240>180 24,190>-94 12,0>-91/82 34,72 64,98>0 88,62 90,30 116,0>5", width: 114),
        "i": Letter(lead: "-14,40", line: "24,98>72/-92 23,32>-90 48,0>0", width: 66, marks: ["32,146 32,147"]),
        "j": Letter(lead: "-14,40", line: "26,98>72/-92 24,-40>-93 -10,-106>180 -32,-76>80 14,-14", width: 46, marks: ["32,146 32,147"]),
        "l": Letter(lead: "-24,8>12 42,88", line: "72,192>92 50,240>180 26,190>-94 18,48 46,0>0", width: 72),
        "n": Letter(lead: "-14,40", line: n, width: 120),
        "o": Letter(reach: touch, line: "56,99>180 10,48>-90 52,0>0 96,52>90 56,99>180 | 84,86>-42 102,78>0 122,90>38", width: 116, high: true),
        "r": Letter(lead: "-14,40", line: "18,102>70/-62 40,86>0 62,84>-35 64,36>-90 92,0>0", width: 92),
        "u": Letter(lead: "-14,40", line: u, width: 112),
        "x": Letter(line: "90,98>220 6,0>222 | 0,80>55 28,98>0 48,50 72,0>0", width: 92),
        // Cyrillic.
        "п": Letter(lead: "-14,40", line: n, width: 120),
        "р": Letter(lead: "-14,40", line: "22,98>72/-92 14,-96>-91/84 40,72 72,98>0 96,62 98,30 124,0>5", width: 120),
        "и": Letter(lead: "-14,40", line: u, width: 112),
        "в": Letter(lead: "-14,24", line: "62,146>92 42,182>180 20,140>-94 14,50 48,0>0 84,40>90 54,76>180 26,58>-125 | 62,3>14", width: 94),
        "е": Letter(lead: "-14,24", line: e, width: 78),
        "т": Letter(lead: "-14,40", line: "20,98>50/-92 20,0>-91/80 36,72 60,98>0 80,62 80,0>-91/80 96,72 120,98>0 142,62 144,30 170,0>5", width: 166),
    ]
}

/// The way of the pen: John Hobby's curves, as METAFONT draws them through a few points.
enum Pen {
    static func moved(_ s: String, _ dx: Double, _ dy: Double = 0) -> String {
        s.split(separator: " ").map { p in
            let d = p.split(separator: ">", maxSplits: 1), xy = d[0].split(separator: ",").compactMap { Double($0) }
            return "\(xy[0] + dx),\(xy[1] + dy)" + (d.count > 1 ? ">" + d[1] : "")
        }.joined(separator: " ")
    }

    static func curve(_ s: String) -> CGPath {
        struct Knot { var p: SIMD2<Double>, into: Double?, out: Double? }
        let knots: [Knot] = s.split(separator: " ").map { t in
            let d = t.split(separator: ">", maxSplits: 1), xy = d[0].split(separator: ",").compactMap { Double($0) }
            let a = d.count > 1 ? d[1].split(separator: "/").compactMap { Double($0).map { $0 * .pi / 180 } } : []
            return Knot(p: [xy[0], xy[1]], into: a.first, out: a.last)
        }
        let path = CGMutablePath()
        guard let first = knots.first else { return path }
        path.move(to: CGPoint(x: first.p.x, y: first.p.y))
        // Between two points with a given direction the curve is worked out by itself.
        var from = 0
        for to in knots.indices.dropFirst() where knots[to].into != nil || to == knots.count - 1 {
            piece(knots[from...to].map(\.p), knots[from].out, knots[to].into, path)
            from = to
        }
        return path
    }

    private static func piece(_ z: [SIMD2<Double>], _ start: Double?, _ end: Double?, _ path: CGMutablePath) {
        let n = z.count - 1
        if n == 1, start == nil, end == nil { return path.addLine(to: CGPoint(x: z[1].x, y: z[1].y)) }
        func angle(_ v: SIMD2<Double>) -> Double { atan2(v.y, v.x) }
        func wrap(_ a: Double) -> Double { var a = a; while a > .pi { a -= 2 * .pi }; while a < -.pi { a += 2 * .pi }; return a }
        let chord = (0..<n).map { z[$0 + 1] - z[$0] }
        let d = chord.map { max(1e-6, ($0 * $0).sum().squareRoot()) }, way = chord.map(angle)
        // How much the way turns at each point.
        let psi = (0...n).map { $0 == 0 || $0 == n ? 0 : wrap(way[$0] - way[$0 - 1]) }
        var theta = [Double](repeating: 0, count: n + 1)
        // a·θ(i−1) + b·θ(i) + c·θ(i+1) = r
        var b = [Double](repeating: 1, count: n + 1), c = b, r = b
        if let start { (b[0], c[0], r[0]) = (1, 0, wrap(start - way[0])) } else { (b[0], c[0], r[0]) = (1, 1, n > 0 ? -psi[min(1, n)] : 0) }
        for i in 1..<max(1, n) {
            let A = 1 / d[i - 1], B = 2 / d[i - 1] + 2 / d[i], C = 1 / d[i]
            let m = A / b[i - 1]
            b[i] = B - m * c[i - 1]
            c[i] = C
            r[i] = -(2 * psi[i] / d[i - 1]) - (i + 1 <= n ? psi[i + 1] / d[i] : 0) - m * r[i - 1]
        }
        // At the end: φ = −θ.
        if let end { theta[n] = wrap(end - way[n - 1]) } else {
            let m = 1 / b[n - 1]
            theta[n] = (0 - m * r[n - 1]) / (1 - m * c[n - 1])
        }
        for i in stride(from: n - 1, through: 0, by: -1) { theta[i] = (r[i] - c[i] * theta[i + 1]) / b[i] }
        func rho(_ t: Double, _ p: Double) -> Double {
            let a = 2.0.squareRoot() * (sin(t) - sin(p) / 16) * (sin(p) - sin(t) / 16) * (cos(t) - cos(p))
            return max(0.1, (2 + a) / (3 * (1 + (5.0.squareRoot() - 1) / 2 * cos(t) + (3 - 5.0.squareRoot()) / 2 * cos(p))))
        }
        for i in 0..<n {
            let t = theta[i], p = -psi[i + 1] - (i + 1 == n ? theta[n] : theta[i + 1])
            let (u, w) = (way[i] + t, way[i] - p)
            let a = z[i] + d[i] * rho(t, p) * SIMD2(cos(u), sin(u)), e = z[i + 1] - d[i] * rho(p, t) * SIMD2(cos(w), sin(w))
            path.addCurve(to: CGPoint(x: z[i + 1].x, y: z[i + 1].y), control1: CGPoint(x: a.x, y: a.y), control2: CGPoint(x: e.x, y: e.y))
        }
    }
}
