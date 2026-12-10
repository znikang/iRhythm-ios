import SwiftUI

/// 正在拖的東西
enum DragItem {
    case new(NoteValue, rest: Bool)
    case existing(bar: Int, index: Int, range: ClosedRange<Int>, value: NoteValue, rest: Bool, ticks: Int)

    var value: NoteValue {
        switch self {
        case .new(let v, _): return v
        case .existing(_, _, _, let v, _, _): return v
        }
    }
    var rest: Bool {
        switch self {
        case .new(_, let r): return r
        case .existing(_, _, _, _, let r, _): return r
        }
    }
    var ticks: Int {
        switch self {
        case .new(let v, _): return v.groupTicks
        case .existing(_, _, _, _, _, let t): return t
        }
    }
    var sourceBar: Int? {
        if case .existing(let b, _, _, _, _, _) = self { return b }
        return nil
    }
}

private let barPad: CGFloat = 16
private let barHeight: CGFloat = 124
private let root = "root"

private let noteItems: [NoteValue] = [.whole, .half, .quarter, .eighth, .sixteenth, .eighthTriplet, .quarterTriplet]
private let restItems: [NoteValue] = [.whole, .half, .quarter, .eighth, .sixteenth]

struct MainView: View {
    @Environment(RhythmModel.self) private var vm
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var hSize

    /// iPad 等寬螢幕放大譜面與音符盤
    private var k: CGFloat { hSize == .regular ? 1.6 : 1 }

    @State private var dragItem: DragItem?
    @State private var dragPos: CGPoint = .zero
    @State private var dragRejected = false
    @GestureState private var gestureActive = false
    @State private var barFrames = [CGRect](repeating: .zero, count: BAR_COUNT)
    @State private var toast: String?
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        ZStack(alignment: .topLeading) {
            Ink.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    header
                    patternChips
                    timeSignatureChips
                    TimelineView(.animation(minimumInterval: nil, paused: !vm.playing)) { _ in
                        let pos = vm.playing ? vm.engine.position(beatTicks: vm.selected.timeSignature.beatTicks) : nil
                        VStack(alignment: .leading, spacing: 6) {
                            playBar(pos)
                            ForEach(0..<BAR_COUNT, id: \.self) { b in barSection(b, pos: pos) }
                        }
                        .overlay {
                            if let pos, pos.countIn {
                                Text("預備 \(pos.countInBeat)")
                                    .font(.system(size: 40, weight: .bold))
                                    .foregroundStyle(Ink.accent)
                                    .padding(.horizontal, 28).padding(.vertical, 14)
                                    .background(Ink.text.opacity(0.87), in: RoundedRectangle(cornerRadius: 20))
                            }
                        }
                    }
                    palette
                    bottomControls
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollDisabled(dragItem != nil)

            ghost
            if let toast {
                Text(toast)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Ink.text.opacity(0.9), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 40)
                    .transition(.opacity)
            }
        }
        .coordinateSpace(.named(root))
        .onChange(of: gestureActive) { _, active in
            // 手勢被系統取消（沒有 onEnded）時，把拖曳狀態清掉
            if !active { dragItem = nil; dragRejected = false }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { vm.stop() }
        }
        .alert("節奏名稱", isPresented: $renaming) {
            TextField("名稱", text: $newName)
            Button("確定") { vm.renameSelected(newName) }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 上方

    private var header: some View {
        HStack {
            Text("節奏練習").font(.title.bold()).foregroundStyle(Ink.text)
            Spacer()
            Menu {
                Button("重新命名「\(vm.selected.name)」") { newName = vm.selected.name; renaming = true }
                Button("複製這個節奏") { vm.duplicateSelected() }
                Button("刪除這個節奏", role: .destructive) { vm.deleteSelected() }
                    .disabled(vm.patterns.count <= 1)
            } label: {
                Image(systemName: "ellipsis.circle").font(.title2).foregroundStyle(Ink.text)
            }
        }
    }

    /// 節奏清單：播放中點別的，會在這一輪結束時無縫換過去
    private var patternChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(vm.patterns) { p in
                    chip(p.name, selected: p.id == vm.selectedID) { vm.select(p.id) }
                }
                chip("＋ 新增", selected: false) { vm.addPattern() }
            }
        }
    }

    private var timeSignatureChips: some View {
        HStack(spacing: 8) {
            Text("拍號").font(.subheadline)
            ForEach(TimeSignature.all, id: \.self) { t in
                chip(t.label, selected: t == vm.selected.timeSignature) { vm.setTimeSignature(t) }
            }
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(Ink.text)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(selected ? Ink.accent : Color.white.opacity(0.6), in: Capsule())
                .overlay(Capsule().stroke(Color.black.opacity(selected ? 0 : 0.15)))
        }
        .buttonStyle(.plain)
    }

    /// 放在小節正上方：開始 / 停止、速度微調
    private func playBar(_ pos: PlayPosition?) -> some View {
        HStack(spacing: 12) {
            Button { vm.togglePlay() } label: {
                ZStack {
                    Circle().fill(vm.playing ? Ink.bad : Ink.text)
                    if vm.playing {
                        RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 20, height: 20)
                    } else {
                        Image(systemName: "play.fill").font(.system(size: 26)).foregroundStyle(Ink.accent).offset(x: 2)
                    }
                }
                .frame(width: 56, height: 56)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(vm.playing ? "停止" : "開始")

            VStack(alignment: .leading, spacing: 2) {
                Text("♩ = \(vm.bpm)").font(.title3.bold()).foregroundStyle(Ink.text).monospacedDigit()
                // 播放中切換節奏：提示下一輪才會換
                if vm.playing, let pos, !pos.countIn, pos.patternID != vm.selectedID {
                    Text("這一輪結束後換成「\(vm.selected.name)」").font(.caption).foregroundStyle(.brown)
                }
            }
            Spacer()
            Button("－") { vm.setBPM(vm.bpm - 1) }.font(.title2).buttonRepeatBehavior(.enabled)
            Button("＋") { vm.setBPM(vm.bpm + 1) }.font(.title2).buttonRepeatBehavior(.enabled)
        }
        .tint(Ink.text)
        .padding(.top, 4)
    }

    // MARK: - 小節

    private func barSection(_ b: Int, pos: PlayPosition?) -> some View {
        let pattern = vm.selected
        let ts = pattern.timeSignature
        let notes = pattern.bars[b]
        let left = ts.barTicks - notes.usedTicks

        let playheadTick: Double? = {
            guard let pos, !pos.countIn, pos.patternID == pattern.id else { return nil }
            let t = min(max(pos.tick, 0), Double(pattern.loopTicks) - 0.001)
            return Int(t / Double(ts.barTicks)) == b ? t - Double(b * ts.barTicks) : nil
        }()
        var drop: (index: Int, ok: Bool)?
        if let item = dragItem, let h = hit(dragPos), h.bar == b {
            let ok = item.sourceBar == b || notes.usedTicks + item.ticks <= ts.barTicks
            drop = (notes.insertionIndex(forTick: h.tick), ok)
        }
        var dragRange: ClosedRange<Int>?
        if case .existing(let fb, _, let r, _, _, _) = dragItem, fb == b { dragRange = r }
        let dropTicks = dragItem?.ticks ?? 0

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("第 \(b + 1) 小節").font(.subheadline.bold())
                Text(left == 0 ? "已填滿" : "還差 \(beatsText(left, ts))").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                if !notes.isEmpty {
                    Button("清空") { vm.clearBar(b) }.font(.subheadline).tint(Ink.text)
                }
            }
            .foregroundStyle(Ink.text)

            Canvas { ctx, size in
                drawBar(ctx, size: size, notes: notes, ts: ts,
                        geo: BarGeometry(width: size.width, pad: barPad * k, barTicks: ts.barTicks),
                        lineY: size.height * 0.66, m: Metrics(u: k),
                        playheadTick: playheadTick, dragRange: dragRange, drop: drop, dropTicks: dropTicks)
            }
            .frame(height: barHeight * k)
            .background(Ink.paper, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.black.opacity(0.13)))
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(root)) } action: { barFrames[b] = $0 }
            .onTapGesture { loc in
                if let i = noteAt(bar: b, x: loc.x, width: barFrames[b].width) { vm.toggleRest(bar: b, index: i) }
            }
            .gesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .named(root))
                    .updating($gestureActive) { _, s, _ in s = true }
                    .onChanged { g in
                        if dragItem == nil && !dragRejected {
                            let f = barFrames[b]
                            if let i = noteAt(bar: b, x: g.startLocation.x - f.minX, width: f.width) {
                                let ns = vm.selected.bars[b]
                                let r = ns.groupRange(i)
                                dragItem = .existing(bar: b, index: i, range: r, value: ns[i].value, rest: ns[i].rest,
                                                     ticks: Array(ns[r]).usedTicks)
                            } else {
                                dragRejected = true
                            }
                        }
                        dragPos = g.location
                    }
                    .onEnded { g in
                        dragPos = g.location
                        dragRejected = false
                        finishDrag()
                    }
            )
        }
    }

    // MARK: - 音符盤

    private var palette: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("拖曳音符到小節｜點一下音符切換休止符｜拖出小節就刪除")
                .font(.footnote).foregroundStyle(.secondary)
            FlowLayout(spacing: 6) {
                ForEach(noteItems) { v in paletteChip(v, rest: false) }
            }
            FlowLayout(spacing: 6) {
                ForEach(restItems) { v in paletteChip(v, rest: true) }
            }
        }
        .padding(.top, 6)
    }

    private func paletteChip(_ value: NoteValue, rest: Bool) -> some View {
        VStack(spacing: 0) {
            Canvas { ctx, size in drawPaletteItem(ctx, size: size, value: value, rest: rest, m: Metrics(u: 0.8 * k)) }
                .frame(height: 56 * k)
            Text(rest ? value.label.replacingOccurrences(of: "音符", with: "") + "休止" : value.label)
                .font(.system(size: 11 * k)).foregroundStyle(Ink.text.opacity(0.8))
        }
        .frame(width: (value.isTriplet ? 92 : 58) * k)
        .padding(.vertical, 4)
        .background(.white, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.black.opacity(0.13)))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named(root))
                .updating($gestureActive) { _, s, _ in s = true }
                .onChanged { g in
                    if dragItem == nil { dragItem = .new(value, rest: rest) }
                    dragPos = g.location
                }
                .onEnded { g in
                    dragPos = g.location
                    finishDrag()
                }
        )
    }

    // MARK: - 下方

    private var bottomControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("速度").font(.subheadline).foregroundStyle(Ink.text)
            Slider(
                value: Binding(get: { Double(vm.bpm) }, set: { vm.setBPM(Int($0.rounded())) }),
                in: Double(RhythmModel.minBPM)...Double(RhythmModel.maxBPM), step: 1
            )
            .tint(Ink.accent)
            HStack(spacing: 8) {
                chip("節拍器", selected: vm.metronome) { vm.setMetronome(!vm.metronome) }
                chip("節奏音", selected: vm.rhythmSound) { vm.setRhythmSound(!vm.rhythmSound) }
                chip("預備拍", selected: vm.countIn) { vm.setCountIn(!vm.countIn) }
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 24)
    }

    // MARK: - 拖曳

    /// 拖曳中的影子（畫在手指上方，避免被手指擋住）
    @ViewBuilder private var ghost: some View {
        if let item = dragItem {
            let outside = item.sourceBar != nil && hit(dragPos) == nil
            VStack(spacing: 2) {
                Canvas { ctx, size in drawPaletteItem(ctx, size: size, value: item.value, rest: item.rest, m: Metrics(u: 0.85 * k)) }
                    .frame(width: 72 * k, height: 72 * k)
                    .background((outside ? Ink.bad : Ink.accent).opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
                if outside {
                    Text("放開即刪除").font(.caption.bold()).foregroundStyle(Ink.bad)
                }
            }
            .position(x: dragPos.x, y: dragPos.y - 70 * k)
            .allowsHitTesting(false)
        }
    }

    /// 手指目前在哪一個小節、換算成小節內的哪個 tick
    private func hit(_ p: CGPoint) -> (bar: Int, tick: Double)? {
        for b in 0..<BAR_COUNT {
            let r = barFrames[b]
            // 上下放寬一點，比較好放
            if r.width > 0, p.x >= r.minX, p.x <= r.maxX, p.y >= r.minY - 24, p.y <= r.maxY + 24 {
                let geo = BarGeometry(width: r.width, pad: barPad * k, barTicks: vm.selected.timeSignature.barTicks)
                return (b, geo.tick(p.x - r.minX))
            }
        }
        return nil
    }

    private func finishDrag() {
        guard let item = dragItem else { return }
        dragItem = nil
        let target = hit(dragPos)
        switch item {
        case .new(let v, let rest):
            if let target, !vm.insert(bar: target.bar, tick: target.tick, value: v, rest: rest) {
                showToast("這個小節放不下了")
            }
        case .existing(let bar, let index, _, _, _, _):
            if let target {
                if !vm.move(fromBar: bar, index: index, toBar: target.bar, tick: target.tick) { showToast("那個小節放不下了") }
            } else {
                vm.delete(bar: bar, index: index)
            }
        }
    }

    /// 在小節上，x 位置點到的是第幾顆音符。
    private func noteAt(bar: Int, x: CGFloat, width: CGFloat) -> Int? {
        let p = vm.selected
        let notes = p.bars[bar]
        guard width > 0 else { return nil }
        let tick = BarGeometry(width: width, pad: barPad * k, barTicks: p.timeSignature.barTicks).tick(x)
        let starts = notes.startTicks
        return notes.indices.first { tick >= Double(starts[$0]) && tick < Double(starts[$0] + notes[$0].value.ticks) }
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation { if toast == text { toast = nil } }
        }
    }
}

private func beatsText(_ ticks: Int, _ ts: TimeSignature) -> String {
    let beats = Double(ticks) / Double(ts.beatTicks)
    let whole = Int(beats)
    let frac = beats - Double(whole)
    let fracs: [(Double, String)] = [(0.5, "½"), (0.25, "¼"), (0.75, "¾"), (1.0 / 3, "⅓"), (2.0 / 3, "⅔")]
    var fracText = ""
    if frac >= 0.01 {
        fracText = fracs.first { abs(frac - $0.0) < 0.01 }?.1 ?? String(String(format: "%.2f", frac).dropFirst())
    }
    let num = whole == 0 && !fracText.isEmpty ? fracText : "\(whole)\(fracText)"
    return "\(num) 拍"
}

/// 會自動換行的橫向排列。
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for (i, p) in rows.positions.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (positions: [CGPoint], width: CGFloat, height: CGFloat) {
        var positions: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxW: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowH = max(rowH, size.height)
            maxW = max(maxW, x - spacing)
        }
        return (positions, maxW, y + rowH)
    }
}
