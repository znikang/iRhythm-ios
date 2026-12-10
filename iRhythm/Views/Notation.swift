import SwiftUI

enum Ink {
    static let text = Color(red: 0x2B / 255, green: 0x25 / 255, blue: 0x20 / 255)
    static let accent = Color(red: 0xF0 / 255, green: 0xB4 / 255, blue: 0x3C / 255)
    static let background = Color(red: 0xF6 / 255, green: 0xEC / 255, blue: 0xDC / 255)
    static let paper = Color(red: 1, green: 0xFB / 255, blue: 0xF4 / 255)
    static let playing = accent.opacity(0.4)
    static let empty = Color.black.opacity(0.07)
    static let grid = Color.black.opacity(0.13)
    static let ok = Color(red: 0x3A / 255, green: 0x9D / 255, blue: 0x5D / 255)
    static let bad = Color(red: 0xD9 / 255, green: 0x53 / 255, blue: 0x4F / 255)
}

/// 小節內 tick ↔ 畫面 x 的換算（依時間比例排版）。
struct BarGeometry {
    let width: CGFloat
    let pad: CGFloat
    let barTicks: Int

    func x(_ tick: Double) -> CGFloat { pad + CGFloat(tick / Double(barTicks)) * (width - 2 * pad) }
    func tick(_ x: CGFloat) -> Double {
        let t = Double((x - pad) / (width - 2 * pad)) * Double(barTicks)
        return min(max(t, 0), Double(barTicks))
    }
}

/// 一顆要畫的音符。
struct Glyph {
    var headX: CGFloat
    var value: NoteValue
    var rest: Bool
    var beamKey: String?
    var tupletID: UUID?
    var alpha: Double = 1
}

struct Metrics {
    let u: CGFloat
    var headRx: CGFloat { 6.2 * u }
    var headRy: CGFloat { 4.6 * u }
    var stem: CGFloat { 30 * u }
    var beam: CGFloat { 4.2 * u }
    var beamGap: CGFloat { 3.2 * u }
    var strokeW: CGFloat { 1.6 * u }
}

private func line(_ a: CGPoint, _ b: CGPoint) -> Path {
    Path { p in p.move(to: a); p.addLine(to: b) }
}

/// 背景（單線譜、拍子格線、空白區、播放中音符的底色、拖放提示）＋音符。
func drawBar(
    _ ctx: GraphicsContext, size: CGSize, notes: [Note], ts: TimeSignature, geo: BarGeometry,
    lineY: CGFloat, m: Metrics, playheadTick: Double?, dragRange: ClosedRange<Int>?,
    drop: (index: Int, ok: Bool)?, dropTicks: Int
) {
    let starts = notes.startTicks
    let used = notes.usedTicks

    // 還沒填滿的部分
    if used < ts.barTicks {
        let x0 = geo.x(Double(used)), x1 = geo.x(Double(ts.barTicks))
        ctx.fill(Path(CGRect(x: x0, y: 6, width: x1 - x0, height: size.height - 12)), with: .color(Ink.empty))
    }
    // 拍子格線
    for k in 1..<max(ts.beatsPerBar, 1) {
        let x = geo.x(Double(k * ts.beatTicks))
        ctx.stroke(line(CGPoint(x: x, y: 10), CGPoint(x: x, y: size.height - 10)), with: .color(Ink.grid), lineWidth: 1)
    }
    // 播放中的音符
    if let t = playheadTick,
       let i = notes.indices.first(where: { t >= Double(starts[$0]) && t < Double(starts[$0] + notes[$0].value.ticks) }) {
        let x0 = geo.x(Double(starts[i])), x1 = geo.x(Double(starts[i] + notes[i].value.ticks))
        ctx.fill(Path(roundedRect: CGRect(x: x0, y: 8, width: x1 - x0, height: size.height - 16), cornerRadius: 6),
                 with: .color(Ink.playing))
    }
    // 單線譜與小節線
    ctx.stroke(line(CGPoint(x: geo.pad * 0.4, y: lineY), CGPoint(x: size.width - geo.pad * 0.4, y: lineY)),
               with: .color(Ink.text), lineWidth: 1.2)
    for x in [1.5, size.width - 1.5] {
        ctx.stroke(line(CGPoint(x: x, y: lineY - 18 * m.u), CGPoint(x: x, y: lineY + 18 * m.u)), with: .color(Ink.text), lineWidth: 1.5 * m.u)
    }

    // 拖放位置提示：綠色 = 放得下，紅色 = 放不下
    if let drop {
        let t = drop.index < notes.count ? starts[drop.index] : used
        let x = geo.x(Double(t))
        let c = drop.ok ? Ink.ok : Ink.bad
        let w = drop.ok ? geo.x(Double(t + dropTicks)) - x : 14
        ctx.fill(Path(roundedRect: CGRect(x: x, y: 8, width: w, height: size.height - 16), cornerRadius: 5),
                 with: .color(c.opacity(0.18)))
        ctx.stroke(line(CGPoint(x: x, y: 8), CGPoint(x: x, y: size.height - 8)), with: .color(c), lineWidth: 3)
    }

    let glyphs = notes.enumerated().map { i, n -> Glyph in
        let span = geo.x(Double(starts[i] + n.value.ticks)) - geo.x(Double(starts[i]))
        return Glyph(
            headX: geo.x(Double(starts[i])) + min(m.headRx + 3, span / 2),
            value: n.value, rest: n.rest,
            beamKey: n.tupletID.map { "t\($0)" } ?? "b\(starts[i] / ts.beatTicks)",
            tupletID: n.tupletID,
            alpha: dragRange?.contains(i) == true ? 0.25 : 1
        )
    }
    drawGlyphs(ctx, glyphs, lineY: lineY, m: m)

    // 播放線
    if let t = playheadTick {
        let x = geo.x(t)
        ctx.stroke(line(CGPoint(x: x, y: 4), CGPoint(x: x, y: size.height - 4)), with: .color(Ink.accent),
                   style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
    }
}

/// 畫音符（符頭、符桿、符尾、符槓、三連音記號）與休止符。
func drawGlyphs(_ ctx: GraphicsContext, _ glyphs: [Glyph], lineY: CGFloat, m: Metrics) {
    let stemTop = lineY - m.stem
    func stemX(_ g: Glyph) -> CGFloat { g.headX + m.headRx - m.strokeW / 2 }

    // 找出要用符槓連起來的群組
    var beamed = [Bool](repeating: false, count: glyphs.count)
    var i = 0
    while i < glyphs.count {
        let g = glyphs[i]
        if g.rest || !g.value.hasFlag { i += 1; continue }
        var j = i
        while j + 1 < glyphs.count, !glyphs[j + 1].rest, glyphs[j + 1].value.hasFlag, glyphs[j + 1].beamKey == g.beamKey { j += 1 }
        if j > i {
            for k in i...j { beamed[k] = true }
            let c = Ink.text.opacity(min(glyphs[i].alpha, glyphs[j].alpha))
            let x0 = stemX(glyphs[i]) - m.strokeW / 2
            ctx.fill(Path(CGRect(x: x0, y: stemTop, width: stemX(glyphs[j]) - stemX(glyphs[i]) + m.strokeW, height: m.beam)),
                     with: .color(c))
            // 十六分音符的第二條符槓
            let y2 = stemTop + m.beam + m.beamGap
            for k in i...j where glyphs[k].value.looksLike >= 16 {
                let x = stemX(glyphs[k])
                if k < j, glyphs[k + 1].value.looksLike >= 16 {
                    ctx.fill(Path(CGRect(x: x - m.strokeW / 2, y: y2, width: stemX(glyphs[k + 1]) - x + m.strokeW, height: m.beam)),
                             with: .color(c))
                } else if k > i, glyphs[k - 1].value.looksLike >= 16 {
                    continue
                } else if k < j {
                    ctx.fill(Path(CGRect(x: x - m.strokeW / 2, y: y2, width: 8 * m.u, height: m.beam)), with: .color(c))
                } else {
                    ctx.fill(Path(CGRect(x: x - 8 * m.u, y: y2, width: 8 * m.u + m.strokeW / 2, height: m.beam)), with: .color(c))
                }
            }
        }
        i = j + 1
    }

    for (k, g) in glyphs.enumerated() {
        let c = Ink.text.opacity(g.alpha)
        if g.rest { drawRest(ctx, g.value.looksLike, x: g.headX, lineY: lineY, m: m, color: c); continue }
        // 符頭（全音符、二分音符是空心）
        var head = ctx
        head.translateBy(x: g.headX, y: lineY)
        head.rotate(by: .degrees(-20))
        let oval = Path(ellipseIn: CGRect(x: -m.headRx, y: -m.headRy, width: m.headRx * 2, height: m.headRy * 2))
        if g.value.looksLike <= 2 {
            head.stroke(oval, with: .color(c), lineWidth: m.strokeW * 1.3)
        } else {
            head.fill(oval, with: .color(c))
        }
        if g.value.looksLike == 1 { continue }
        let sx = stemX(g)
        ctx.stroke(line(CGPoint(x: sx, y: lineY - m.u), CGPoint(x: sx, y: stemTop)), with: .color(c), lineWidth: m.strokeW)
        if g.value.hasFlag && !beamed[k] {
            let flags = g.value.looksLike >= 16 ? 2 : 1
            for f in 0..<flags {
                let y = stemTop + CGFloat(f) * 7 * m.u
                var p = Path()
                p.move(to: CGPoint(x: sx, y: y))
                p.addCurve(to: CGPoint(x: sx + 7 * m.u, y: y + 17 * m.u),
                           control1: CGPoint(x: sx + 2 * m.u, y: y + 6 * m.u),
                           control2: CGPoint(x: sx + 10 * m.u, y: y + 8 * m.u))
                ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: m.strokeW * 1.4, lineCap: .round))
            }
        }
    }

    // 三連音的「3」
    var k = 0
    while k < glyphs.count {
        guard let tid = glyphs[k].tupletID else { k += 1; continue }
        var e = k
        while e + 1 < glyphs.count, glyphs[e + 1].tupletID == tid { e += 1 }
        let first = glyphs[k], last = glyphs[e]
        let c = Ink.text.opacity(first.alpha)
        let x0 = first.headX - m.headRx
        let x1 = stemX(last) + m.strokeW
        let y = stemTop - 9 * m.u
        let cx = (x0 + x1) / 2
        let text = ctx.resolve(Text("3").font(.system(size: 11 * m.u, weight: .bold).italic()).foregroundColor(c))
        let size = text.measure(in: CGSize(width: 100, height: 100))
        if !(k...e).allSatisfy({ beamed[$0] }) {
            let gap = size.width / 2 + 3 * m.u
            var p = Path()
            p.move(to: CGPoint(x: x0, y: y + 4 * m.u)); p.addLine(to: CGPoint(x: x0, y: y)); p.addLine(to: CGPoint(x: cx - gap, y: y))
            p.move(to: CGPoint(x: cx + gap, y: y)); p.addLine(to: CGPoint(x: x1, y: y)); p.addLine(to: CGPoint(x: x1, y: y + 4 * m.u))
            ctx.stroke(p, with: .color(c), lineWidth: m.u)
        }
        ctx.draw(text, at: CGPoint(x: cx, y: y))
        k = e + 1
    }
}

/// 休止符圖形，中心在 (x, lineY)。
func drawRest(_ ctx: GraphicsContext, _ looksLike: Int, x: CGFloat, lineY: CGFloat, m: Metrics, color c: Color) {
    let u = m.u
    switch looksLike {
    case 1: // 全休止：掛在線下
        ctx.fill(Path(CGRect(x: x - 6 * u, y: lineY, width: 12 * u, height: 5 * u)), with: .color(c))
    case 2: // 二分休止：坐在線上
        ctx.fill(Path(CGRect(x: x - 6 * u, y: lineY - 5 * u, width: 12 * u, height: 5 * u)), with: .color(c))
    case 4:
        var p = Path()
        p.move(to: CGPoint(x: x - 2 * u, y: lineY - 14 * u))
        p.addLine(to: CGPoint(x: x + 3.5 * u, y: lineY - 7 * u))
        p.addLine(to: CGPoint(x: x - 2.5 * u, y: lineY - 1 * u))
        p.addLine(to: CGPoint(x: x + 3.5 * u, y: lineY + 5 * u))
        p.addQuadCurve(to: CGPoint(x: x - 0.5 * u, y: lineY + 11 * u), control: CGPoint(x: x - 4 * u, y: lineY + 3 * u))
        ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: 2.2 * u, lineCap: .round, lineJoin: .round))
    default:
        let dots = looksLike >= 16 ? 2 : 1
        ctx.stroke(line(CGPoint(x: x + 4 * u, y: lineY - 9 * u), CGPoint(x: x - 1.5 * u, y: lineY + 9 * u)),
                   with: .color(c), style: StrokeStyle(lineWidth: 1.8 * u, lineCap: .round))
        for d in 0..<dots {
            let dy = CGFloat(d) * 6 * u, dx = CGFloat(d) * 1.8 * u
            let center = CGPoint(x: x - 2.5 * u - dx, y: lineY - 8 * u + dy)
            ctx.fill(Path(ellipseIn: CGRect(x: center.x - 2.6 * u, y: center.y - 2.6 * u, width: 5.2 * u, height: 5.2 * u)),
                     with: .color(c))
            ctx.stroke(line(CGPoint(x: center.x, y: lineY - 7 * u + dy), CGPoint(x: x + 4 * u - dx, y: lineY - 9 * u + dy)),
                       with: .color(c), lineWidth: 1.6 * u)
        }
    }
}

/// 音符盤上的一個項目（三連音畫成三顆）。
func drawPaletteItem(_ ctx: GraphicsContext, size: CGSize, value: NoteValue, rest: Bool, m: Metrics) {
    let lineY = size.height * 0.72
    if !value.isTriplet {
        drawGlyphs(ctx, [Glyph(headX: size.width / 2 - m.headRx / 2, value: value, rest: rest)], lineY: lineY, m: m)
        return
    }
    let step = 15 * m.u
    let x0 = size.width / 2 - step - m.headRx / 2
    let group = UUID()
    let glyphs = (0..<3).map { Glyph(headX: x0 + CGFloat($0) * step, value: value, rest: rest, beamKey: "p", tupletID: group) }
    drawGlyphs(ctx, glyphs, lineY: lineY, m: m)
}
