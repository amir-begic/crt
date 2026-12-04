// Fancam-style alpha overlays for CRT's overlay pads (group B).
// 1920x1080, 30 fps, ProRes 4444, 4 bars at 128 BPM (225 frames), each a seamless loop,
// with a thumbnail PNG next to every movie. Import them as overlays (nativeBPM 128, loopBars 4).
//
//   swiftc -O Scripts/overlay-generator.swift -o /tmp/crt-overlays
//   /tmp/crt-overlays <output folder> [stem ...]     # e.g. B02-hearts B07-flash; none = all
//
// Spotlight and drama lines hit on bar 4 (`freezeAt`), to land with a freeze-frame in the clip.
import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let W = 1920, H = 1080
let fps: Int32 = 30
let beat = 60.0 / 128.0
let period = 16 * beat              // 7.5 s
let frames = 225
let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let only = Set(CommandLine.arguments.dropFirst(2))

// MARK: - helpers (top-left coordinates)

func rgba(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}
let white = rgba(1, 1, 1)
let pink = rgba(1, 0.42, 0.66)
let hotPink = rgba(1, 0.24, 0.52)
let red = rgba(1, 0.17, 0.25)

struct RNG { // deterministic
    var s: UInt64
    mutating func next() -> Double {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Double((s >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
    }
}

func flip(_ y: Double) -> Double { Double(H) - y }

func font(_ name: String, _ size: Double) -> CTFont { CTFontCreateWithName(name as CFString, size, nil) }

/// Draws text; `anchor` 0 = left, 0.5 = centre, 1 = right. y is the visual centre line (top-left coords).
@discardableResult
func text(_ ctx: CGContext, _ s: String, _ f: CTFont, _ color: CGColor, x: Double, y: Double,
          anchor: Double = 0.5, stroke: Double = 0, strokeColor: CGColor = rgba(0, 0, 0), shadow: Bool = false) -> CGRect {
    func line(_ attrs: [NSAttributedString.Key: Any]) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    }
    let base: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): f,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ]
    let l = line(base)
    let b = CTLineGetBoundsWithOptions(l, [])
    let asc = CTFontGetAscent(f), desc = CTFontGetDescent(f)
    let px = x - b.width * anchor
    let py = flip(y) - (asc - desc) / 2
    ctx.saveGState()
    if shadow { ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 12, color: rgba(0, 0, 0, 0.55)) }
    if stroke > 0 {
        var sa = base
        sa[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = stroke
        sa[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = strokeColor
        ctx.setLineJoin(.round)
        ctx.textPosition = CGPoint(x: px, y: py)
        CTLineDraw(line(sa), ctx)
    }
    ctx.textPosition = CGPoint(x: px, y: py)
    CTLineDraw(l, ctx)
    ctx.restoreGState()
    return CGRect(x: px, y: y - (asc + desc) / 2, width: b.width, height: asc + desc)
}

func textWidth(_ s: String, _ f: CTFont) -> Double {
    let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): f]))
    return CTLineGetBoundsWithOptions(l, []).width
}

func roundRect(_ ctx: CGContext, _ x: Double, _ y: Double, _ w: Double, _ h: Double, r: Double) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: flip(y + h), width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}

func heartPath(cx: Double, cy: Double, size s: Double) -> CGPath {
    // cy in top-left coords
    let p = CGMutablePath()
    let x = cx, y = flip(cy)
    p.move(to: CGPoint(x: x, y: y - s * 0.55))
    p.addCurve(to: CGPoint(x: x - s * 0.5, y: y + s * 0.15), control1: CGPoint(x: x - s * 0.2, y: y - s * 0.35), control2: CGPoint(x: x - s * 0.5, y: y - s * 0.12))
    p.addCurve(to: CGPoint(x: x, y: y + s * 0.3), control1: CGPoint(x: x - s * 0.5, y: y + s * 0.45), control2: CGPoint(x: x - s * 0.1, y: y + s * 0.5))
    p.addCurve(to: CGPoint(x: x + s * 0.5, y: y + s * 0.15), control1: CGPoint(x: x + s * 0.1, y: y + s * 0.5), control2: CGPoint(x: x + s * 0.5, y: y + s * 0.45))
    p.addCurve(to: CGPoint(x: x, y: y - s * 0.55), control1: CGPoint(x: x + s * 0.5, y: y - s * 0.12), control2: CGPoint(x: x + s * 0.2, y: y - s * 0.35))
    p.closeSubpath()
    return p
}

func sparklePath(cx: Double, cy: Double, r: Double, thin: Double = 0.18) -> CGPath {
    let p = CGMutablePath()
    let c = CGPoint(x: cx, y: flip(cy))
    for i in 0..<8 {
        let a = Double(i) * .pi / 4 + .pi / 2
        let rr = i % 2 == 0 ? r : r * thin
        let pt = CGPoint(x: c.x + cos(a) * rr, y: c.y + sin(a) * rr)
        if i == 0 { p.move(to: pt) } else {
            p.addQuadCurve(to: pt, control: c)
        }
    }
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: c)
    p.closeSubpath()
    return p
}

/// Envelope after each beat: 1 at the hit, decays.
func pulse(_ t: Double, every: Double = beat, decay: Double = 8) -> Double {
    exp(-(t.truncatingRemainder(dividingBy: every)) * decay)
}

/// Age of a looping spawn born at `birth` (seconds in the loop).
func age(_ t: Double, _ birth: Double) -> Double {
    var a = (t - birth).truncatingRemainder(dividingBy: period)
    if a < 0 { a += period }
    return a
}

let fancamW = 608.0, fancamX = (1920.0 - 608.0) / 2

// MARK: - overlays

typealias Draw = (CGContext, Double) -> Void

struct Overlay { let stem: String; let name: String; let thumbT: Double; let draw: Draw }

let hud: Draw = { ctx, t in
    let m = 70.0, L = 90.0
    ctx.setStrokeColor(rgba(1, 1, 1, 0.9)); ctx.setLineWidth(5); ctx.setLineCap(.round)
    for (cx, cy, sx, sy) in [(m, m, 1.0, 1.0), (1920 - m, m, -1.0, 1.0), (m, 1080 - m, 1.0, -1.0), (1920 - m, 1080 - m, -1.0, -1.0)] {
        ctx.move(to: CGPoint(x: cx, y: flip(cy + sy * L))); ctx.addLine(to: CGPoint(x: cx, y: flip(cy)))
        ctx.addLine(to: CGPoint(x: cx + sx * L, y: flip(cy))); ctx.strokePath()
    }
    // centre focus square, snaps on every bar
    let p = pulse(t, every: beat * 4, decay: 10)
    let s = 150 + 40 * p
    ctx.setLineWidth(3); ctx.setStrokeColor(rgba(1, 0.85, 0.3, 0.9))
    ctx.stroke(CGRect(x: 960 - s / 2, y: flip(470 + s / 2), width: s, height: s))
    // REC
    let on = t.truncatingRemainder(dividingBy: beat * 2) < beat
    if on { ctx.setFillColor(red); ctx.fillEllipse(in: CGRect(x: 120, y: flip(140) - 14, width: 28, height: 28)) }
    let mono = font("Menlo-Bold", 34)
    text(ctx, "REC", mono, white, x: 164, y: 140, anchor: 0, shadow: true)
    let secs = Int(t) // within loop only
    text(ctx, String(format: "00:00:%02d", secs), font("Menlo-Regular", 30), white, x: 280, y: 140, anchor: 0, shadow: true)
    text(ctx, "4K · 60", mono, white, x: 1800, y: 140, anchor: 1, shadow: true)
    // battery
    ctx.setStrokeColor(white); ctx.setLineWidth(3)
    ctx.stroke(CGRect(x: 1560, y: flip(156), width: 64, height: 32))
    ctx.setFillColor(white); ctx.fill(CGRect(x: 1626, y: flip(148), width: 6, height: 16))
    ctx.setFillColor(rgba(0.3, 1, 0.45)); ctx.fill(CGRect(x: 1566, y: flip(150), width: 40, height: 20))
    // zoom pills
    let zooms = [".5", "1×", "2", "3"]
    let active = Int(t / (beat * 4)) % 4
    for (i, z) in zooms.enumerated() {
        let cx = 960 + Double(i - 2) * 96 + 48
        let r = i == active ? 38.0 : 30.0
        ctx.setFillColor(rgba(0, 0, 0, 0.45))
        ctx.fillEllipse(in: CGRect(x: cx - r, y: flip(960) - r, width: 2 * r, height: 2 * r))
        text(ctx, i == active ? z.replacingOccurrences(of: "×", with: "") + "×" : z,
             font("HelveticaNeue-Bold", i == active ? 28 : 24), i == active ? rgba(1, 0.85, 0.3) : white, x: cx, y: 960)
    }
}

let hearts: Draw = { ctx, t in
    var rng = RNG(s: 7)
    let colors = [hotPink, pink, red, white, rgba(1, 0.6, 0.75)]
    for i in 0..<40 {
        let birth = Double(i) * period / 40 + rng.next() * 0.15
        let life = 2.6 + rng.next() * 1.2
        let x0 = 1640 + rng.next() * 140
        let wob = 40 + rng.next() * 60, ph = rng.next() * 6.28
        let size = 46 + rng.next() * 40
        let c = colors[Int(rng.next() * Double(colors.count)) % colors.count]
        let a = age(t, birth)
        guard a < life else { continue }
        let k = a / life
        let y = 1040 - k * 860
        let x = x0 + sin(a * 2.4 + ph) * wob - k * 120
        let pop = min(1, a / 0.18)
        let alpha = (1 - pow(k, 3)) * pop
        let s = size * (0.6 + 0.4 * pop)
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.setShadow(offset: .zero, blur: 14, color: rgba(1, 0.3, 0.55, 0.8))
        ctx.setFillColor(c); ctx.addPath(heartPath(cx: x, cy: y, size: s)); ctx.fillPath()
        ctx.restoreGState()
    }
}

let sparkles: Draw = { ctx, t in
    var rng = RNG(s: 11)
    for i in 0..<64 { // 4 per beat
        let birth = Double(i / 4) * beat + Double(i % 4) * beat / 4 * rng.next()
        let x = rng.next() * 1920, y = rng.next() * 1080
        let r = 20 + rng.next() * 46
        let life = 0.55 + rng.next() * 0.3
        let warm = rng.next() > 0.5
        let a = age(t, birth)
        guard a < life else { continue }
        let k = a / life
        let env = sin(k * .pi)
        ctx.saveGState()
        ctx.setAlpha(env)
        ctx.setShadow(offset: .zero, blur: 24, color: warm ? rgba(1, 0.8, 0.5, 1) : rgba(1, 0.6, 0.9, 1))
        ctx.setFillColor(white)
        ctx.addPath(sparklePath(cx: x, cy: y, r: r * (0.5 + 0.5 * env))); ctx.fillPath()
        ctx.restoreGState()
    }
}

let focusFrame: Draw = { ctx, t in
    let p = pulse(t, decay: 7)
    let inset = 18 - 8 * p
    let x = fancamX + inset, y = inset, w = fancamW - 2 * inset, h = 1080 - 2 * inset
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 22 + 30 * p, color: rgba(1, 0.4, 0.7, 0.9))
    ctx.setStrokeColor(rgba(1, 1, 1, 0.75 + 0.25 * p)); ctx.setLineWidth(4 + 3 * p)
    ctx.addPath(roundRect(ctx, x, y, w, h, r: 36)); ctx.strokePath()
    ctx.restoreGState()
    // label pill at the bottom
    let label = "focus ♡"
    let f = font("AvenirNext-Heavy", 34)
    let tw = textWidth(label, f) + 48
    ctx.setFillColor(rgba(1, 0.3, 0.6, 0.92))
    ctx.addPath(roundRect(ctx, 960 - tw / 2, 960, tw, 58, r: 29)); ctx.fillPath()
    text(ctx, label, f, white, x: 960, y: 989)
}

let stories: Draw = { ctx, t in
    // top gradient for legibility
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgba(0, 0, 0, 0.45), rgba(0, 0, 0, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: flip(0)), end: CGPoint(x: 0, y: flip(220)), options: [])
    let n = 4, gap = 10.0, x0 = fancamX + 16, total = fancamW - 32
    let seg = (total - gap * Double(n - 1)) / Double(n)
    let cur = t / (beat * 4)
    for i in 0..<n {
        let x = x0 + Double(i) * (seg + gap)
        ctx.setFillColor(rgba(1, 1, 1, 0.35)); ctx.addPath(roundRect(ctx, x, 22, seg, 6, r: 3)); ctx.fillPath()
        let fill = min(1, max(0, cur - Double(i)))
        if fill > 0 { ctx.setFillColor(white); ctx.addPath(roundRect(ctx, x, 22, seg * fill, 6, r: 3)); ctx.fillPath() }
    }
    // avatar ring + name
    let ax = x0 + 34, ay = 78.0
    let ring = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgba(1, 0.75, 0.2), hotPink, rgba(0.6, 0.25, 1)] as CFArray, locations: [0, 0.5, 1])!
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: ax - 30, y: flip(ay) - 30, width: 60, height: 60)); ctx.clip()
    ctx.drawLinearGradient(ring, start: CGPoint(x: ax - 30, y: flip(ay) - 30), end: CGPoint(x: ax + 30, y: flip(ay) + 30), options: [])
    ctx.restoreGState()
    ctx.setFillColor(rgba(0.15, 0.12, 0.16)); ctx.fillEllipse(in: CGRect(x: ax - 24, y: flip(ay) - 24, width: 48, height: 48))
    text(ctx, "♡", font("HelveticaNeue-Bold", 26), pink, x: ax, y: ay)
    text(ctx, "crt.fancam", font("HelveticaNeue-Bold", 28), white, x: ax + 46, y: ay - 2, anchor: 0, shadow: true)
    text(ctx, "2h", font("HelveticaNeue", 26), rgba(1, 1, 1, 0.75), x: ax + 46 + textWidth("crt.fancam", font("HelveticaNeue-Bold", 28)) + 14, y: ay - 2, anchor: 0, shadow: true)
}

let flash: Draw = { ctx, t in
    let bar = beat * 4
    let p = pulse(t, every: bar, decay: 9)
    let half = pulse(t + bar / 2, every: bar, decay: 14) * 0.35 // softer hit on beat 3
    let a = max(p * 0.9, half)
    ctx.setFillColor(rgba(1, 0.97, 0.98, a)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
}

let lightLeak: Draw = { ctx, t in
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ph = t / period * 2 * .pi
    let breathe = 0.75 + 0.25 * pulse(t, decay: 5)
    let blobs: [(Double, Double, Double, CGColor)] = [
        (300 + 220 * sin(ph), 200 + 120 * cos(ph), 700, rgba(1, 0.45, 0.15, 0.55 * breathe)),
        (1650 + 180 * cos(ph), 850 + 140 * sin(ph * 2), 760, rgba(1, 0.25, 0.55, 0.5 * breathe)),
        (1500 + 300 * sin(ph + 1), 120 + 80 * cos(ph), 420, rgba(1, 0.8, 0.45, 0.45 * breathe)),
    ]
    for (x, y, r, c) in blobs {
        let g = CGGradient(colorsSpace: cs, colors: [c, c.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: x, y: flip(y)), startRadius: 0,
                               endCenter: CGPoint(x: x, y: flip(y)), endRadius: r, options: [])
    }
}

let comments: [(String, String)] = [
    ("lilacmoon", "SHE'S SO PRETTY 😭"), ("hyunjinsleftsock", "who is she??"), ("crt.archive", "the way the camera follows her"),
    ("velvetdusk", "MOTHER"), ("ok.but.why", "i've watched this 40 times"), ("nightswim_", "core memory unlocked"),
    ("stanlee2", "0:03 0:03 0:03"), ("marzipanic", "the hair flip omg"), ("softgrunge99", "fancam of the year"),
    ("ttalgi", "i'm not okay"), ("rewind.only", "SOMEONE GIVE HER A SHOW"), ("blue.hour", "💗💗💗"),
    ("zinedrop", "this angle >>>"), ("parasocial.fm", "protect her at all costs"),
]
let chat: Draw = { ctx, t in
    let rowH = 74.0
    let total = rowH * Double(comments.count)
    let off = t / period * total
    let fu = font("HelveticaNeue-Bold", 27), fm = font("HelveticaNeue-Medium", 27)
    ctx.saveGState()
    ctx.clip(to: CGRect(x: 0, y: flip(1040), width: 700, height: 520)) // y 520...1040
    for (i, c) in comments.enumerated() {
        var y = Double(i) * rowH - off
        y = y.truncatingRemainder(dividingBy: total); if y < 0 { y += total }
        let yy = 1040 - (total - y) + rowH // newest at bottom, moving up
        guard yy > 470, yy < 1100 else { continue }
        let fade = min(1, max(0, (yy - 520) / 120))
        ctx.saveGState(); ctx.setAlpha(fade)
        // avatar
        var rng = RNG(s: UInt64(i + 3) * 977)
        ctx.setFillColor(rgba(0.5 + 0.5 * rng.next(), 0.3 + 0.5 * rng.next(), 0.6 + 0.4 * rng.next()))
        ctx.fillEllipse(in: CGRect(x: 60, y: flip(yy) - 22, width: 44, height: 44))
        let r = text(ctx, c.0, fu, rgba(1, 1, 1, 0.72), x: 120, y: yy, anchor: 0, shadow: true)
        text(ctx, c.1, fm, white, x: r.maxX + 14, y: yy, anchor: 0, shadow: true)
        ctx.restoreGState()
    }
    ctx.restoreGState()
}

let bigHeart: Draw = { ctx, t in
    let p = pulse(t, decay: 6)
    let s = 520 * (1 + 0.14 * p)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 30 + 40 * p, color: rgba(1, 0.25, 0.55, 1))
    ctx.setStrokeColor(rgba(1, 0.55, 0.75, 0.7 + 0.3 * p)); ctx.setLineWidth(10 + 6 * p)
    ctx.addPath(heartPath(cx: 960, cy: 560, size: s)); ctx.strokePath()
    ctx.restoreGState()
    // echo ring on the bar
    let bp = (t.truncatingRemainder(dividingBy: beat * 4)) / (beat * 4)
    ctx.saveGState()
    ctx.setStrokeColor(rgba(1, 0.7, 0.85, 0.6 * (1 - bp))); ctx.setLineWidth(4)
    ctx.addPath(heartPath(cx: 960, cy: 560, size: s * (1 + bp * 0.9))); ctx.strokePath()
    ctx.restoreGState()
}

let glitter: Draw = { ctx, t in
    var rng = RNG(s: 23)
    let cols = [rgba(1, 0.85, 0.4), rgba(1, 0.6, 0.8), white, rgba(1, 0.75, 0.55)]
    for i in 0..<220 {
        let birth = rng.next() * period
        let life = 3.0 + rng.next() * 3
        let x0 = rng.next() * 2000 - 40
        let size = 3 + rng.next() * 7
        let c = cols[i % cols.count]
        let spin = rng.next() * 10, drift = (rng.next() - 0.5) * 160
        let a = age(t, birth)
        guard a < life else { continue }
        let k = a / life
        let y = -30 + k * 1140
        let x = x0 + drift * k + sin(a * 3 + spin) * 18
        let glint = 0.35 + 0.65 * abs(sin(a * 9 + spin)) // flicker as it tumbles
        let w = size * (0.3 + 0.7 * abs(cos(a * 5 + spin)))
        ctx.saveGState()
        ctx.setAlpha(glint * min(1, (1 - k) * 4))
        ctx.setFillColor(c)
        ctx.translateBy(x: x, y: flip(y)); ctx.rotate(by: a * 2 + spin)
        ctx.fill(CGRect(x: -w / 2, y: -size / 2, width: w, height: size))
        ctx.restoreGState()
    }
    // a few sparkle glints on the beat
    let p = pulse(t, decay: 10)
    if p > 0.05 {
        var r2 = RNG(s: UInt64(Int(t / beat)) + 99)
        for _ in 0..<5 {
            ctx.saveGState(); ctx.setAlpha(p)
            ctx.setShadow(offset: .zero, blur: 18, color: rgba(1, 0.85, 0.5, 1))
            ctx.setFillColor(white); ctx.addPath(sparklePath(cx: r2.next() * 1920, cy: r2.next() * 1080, r: 26)); ctx.fillPath()
            ctx.restoreGState()
        }
    }
}


let freezeAt = 12 * beat   // bar 4: when the stare clips freeze

let spotlight: Draw = { ctx, t in
    // dark vignette that slowly closes in, then slams shut to a tight circle on bar 4
    let k = t < freezeAt ? t / freezeAt : 1.0
    let snap = t < freezeAt ? 0.0 : 1.0 - exp(-(t - freezeAt) * 14)
    let r = 900 - 260 * k - 250 * snap
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let dark = 0.55 + 0.35 * snap
    let g = CGGradient(colorsSpace: cs, colors: [rgba(0, 0, 0, 0), rgba(0, 0, 0, 0), rgba(0, 0, 0, dark)] as CFArray,
                       locations: [0, 0.62, 1])!
    let c = CGPoint(x: 960, y: flip(420))
    ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [.drawsAfterEndLocation])
}

let dramaLines: Draw = { ctx, t in
    guard t >= freezeAt - 0.02 else { return }
    let a = t - freezeAt
    let env = min(1, a / 0.05 + 0.001) * (0.75 + 0.25 * pulse(t, decay: 6))
    var rng = RNG(s: UInt64(Int(t * 15)) + 5) // lines jitter like hand-drawn anime focus lines
    let c = CGPoint(x: 960, y: flip(430))
    for _ in 0..<90 {
        let ang = rng.next() * 2 * .pi
        let inner = 440 + rng.next() * 160
        let outer = 1300.0
        let w = (0.004 + rng.next() * 0.012)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: c.x + cos(ang) * inner, y: c.y + sin(ang) * inner))
        p.addLine(to: CGPoint(x: c.x + cos(ang - w) * outer, y: c.y + sin(ang - w) * outer))
        p.addLine(to: CGPoint(x: c.x + cos(ang + w) * outer, y: c.y + sin(ang + w) * outer))
        p.closeSubpath()
        ctx.setFillColor(rgba(1, 1, 1, 0.85 * env)); ctx.addPath(p); ctx.fillPath()
    }
    // sparkle burst flying outwards
    var r2 = RNG(s: 77)
    for _ in 0..<14 {
        let ang = r2.next() * 2 * .pi, sp = 500 + r2.next() * 500, size = 22 + r2.next() * 26
        let d = 200 + sp * (1 - exp(-a * 4))
        let fade = max(0, 1 - a / 1.8)
        ctx.saveGState(); ctx.setAlpha(fade)
        ctx.setShadow(offset: .zero, blur: 20, color: rgba(1, 0.8, 0.4, 1))
        ctx.setFillColor(white)
        ctx.addPath(sparklePath(cx: 960 + cos(ang) * d, cy: 430 - sin(ang) * d, r: size)); ctx.fillPath()
        ctx.restoreGState()
    }
}

let overlays: [Overlay] = [
    Overlay(stem: "B01-cam-hud", name: "cam hud", thumbT: 0.1, draw: hud),
    Overlay(stem: "B02-hearts", name: "heart stream", thumbT: 3.0, draw: hearts),
    Overlay(stem: "B03-sparkles", name: "sparkles", thumbT: 0.1, draw: sparkles),
    Overlay(stem: "B04-focus-frame", name: "focus frame", thumbT: 0.05, draw: focusFrame),
    Overlay(stem: "B05-spotlight", name: "spotlight", thumbT: 6.0, draw: spotlight),
    Overlay(stem: "B06-story-bar", name: "story bar", thumbT: 4.0, draw: stories),
    Overlay(stem: "B07-flash", name: "bar flash", thumbT: 0.03, draw: flash),
    Overlay(stem: "B08-light-leak", name: "light leak", thumbT: 0.0, draw: lightLeak),
    Overlay(stem: "B09-chat", name: "chat", thumbT: 2.0, draw: chat),
    Overlay(stem: "B10-big-heart", name: "big heart", thumbT: 0.05, draw: bigHeart),
    Overlay(stem: "B11-drama-lines", name: "drama lines", thumbT: 5.75, draw: dramaLines),
    Overlay(stem: "B12-glitter", name: "glitter", thumbT: 2.0, draw: glitter),
]

// MARK: - writing

func makeContext(_ data: UnsafeMutableRawPointer?, _ bpr: Int) -> CGContext {
    CGContext(data: data, width: W, height: H, bitsPerComponent: 8, bytesPerRow: bpr,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
}

func writeMovie(_ url: URL, _ draw: Draw) throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.proRes4444, AVVideoWidthKey: W, AVVideoHeightKey: H])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: .zero)
    for f in 0..<frames {
        while !input.isReadyForMoreMediaData { usleep(1000) }
        var buf: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buf)
        let b = buf!
        CVPixelBufferLockBaseAddress(b, [])
        let ctx = makeContext(CVPixelBufferGetBaseAddress(b), CVPixelBufferGetBytesPerRow(b))
        ctx.clear(CGRect(x: 0, y: 0, width: W, height: H))
        draw(ctx, Double(f) / Double(fps))
        CVPixelBufferUnlockBaseAddress(b, [])
        guard adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: fps)) else { throw writer.error! }
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    sem.wait()
    guard writer.status == .completed else { throw writer.error! }
}

func writeThumb(_ url: URL, _ draw: Draw, _ t: Double) throws {
    let ctx = makeContext(nil, 0)
    ctx.setFillColor(rgba(0.08, 0.07, 0.09)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    draw(ctx, t)
    let img = ctx.makeImage()!
    let small = CGContext(data: nil, width: 480, height: 270, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    small.interpolationQuality = .high
    small.draw(img, in: CGRect(x: 0, y: 0, width: 480, height: 270))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, small.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
for o in overlays where only.isEmpty || only.contains(o.stem) {
    try writeMovie(outDir.appendingPathComponent(o.stem + ".mov"), o.draw)
    try writeThumb(outDir.appendingPathComponent(o.stem + ".png"), o.draw, o.thumbT)
    print("done", o.stem)
}
