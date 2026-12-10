import Foundation
import Observation
import UIKit

/// App 的資料中心：節奏清單、編輯、播放設定，存在 UserDefaults。
@MainActor
@Observable
final class RhythmModel {
    static let minBPM = 30
    static let maxBPM = 220

    private(set) var patterns: [Pattern]
    private(set) var selectedID: String
    private(set) var bpm: Int
    private(set) var metronome: Bool
    private(set) var rhythmSound: Bool
    private(set) var countIn: Bool
    private(set) var playing = false

    let engine = RhythmEngine()
    private let defaults = UserDefaults.standard

    var selected: Pattern { patterns.first { $0.id == selectedID } ?? patterns[0] }

    init() {
        let d = UserDefaults.standard
        var loaded: [Pattern] = []
        if let data = d.data(forKey: Keys.patterns),
           let decoded = try? JSONDecoder().decode([Pattern].self, from: data) {
            loaded = decoded.map { p in
                var p = p
                // 保證一定有兩個小節
                while p.bars.count < BAR_COUNT { p.bars.append([]) }
                return p
            }
        }
        if loaded.isEmpty { loaded = Presets.all() }
        patterns = loaded
        selectedID = d.string(forKey: Keys.selected).flatMap { id in loaded.contains { $0.id == id } ? id : nil } ?? loaded[0].id
        bpm = d.object(forKey: Keys.bpm) as? Int ?? 80
        metronome = d.object(forKey: Keys.metronome) as? Bool ?? true
        rhythmSound = d.object(forKey: Keys.rhythm) as? Bool ?? true
        countIn = d.object(forKey: Keys.countIn) as? Bool ?? true

        engine.bpm = bpm
        engine.metronomeOn = metronome
        engine.rhythmSoundOn = rhythmSound
    }

    // MARK: - 播放

    func togglePlay() {
        if playing { stop() } else {
            engine.start(RhythmLoop(pattern: selected), countIn: countIn)
            playing = engine.isPlaying
            // 練習時螢幕不要自動關掉
            UIApplication.shared.isIdleTimerDisabled = playing
        }
    }

    func stop() {
        engine.stop()
        playing = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// 播放中：畫面上看到的節奏，就是下一輪要播的節奏。
    private func syncEngine() {
        if playing { engine.queue(RhythmLoop(pattern: selected)) }
    }

    func setBPM(_ v: Int) {
        bpm = min(max(v, Self.minBPM), Self.maxBPM)
        engine.bpm = bpm
        defaults.set(bpm, forKey: Keys.bpm)
    }

    func setMetronome(_ v: Bool) { metronome = v; engine.metronomeOn = v; defaults.set(v, forKey: Keys.metronome) }
    func setRhythmSound(_ v: Bool) { rhythmSound = v; engine.rhythmSoundOn = v; defaults.set(v, forKey: Keys.rhythm) }
    func setCountIn(_ v: Bool) { countIn = v; defaults.set(v, forKey: Keys.countIn) }

    // MARK: - 節奏清單

    func select(_ id: String) {
        guard patterns.contains(where: { $0.id == id }) else { return }
        selectedID = id
        defaults.set(id, forKey: Keys.selected)
        syncEngine()
    }

    func addPattern() {
        let n = (1...999).first { i in !patterns.contains { $0.name == "節奏 \(i)" } } ?? 1
        let p = Pattern(id: "u-\(UUID().uuidString)", name: "節奏 \(n)",
                        timeSignature: selected.timeSignature, bars: Array(repeating: [], count: BAR_COUNT))
        patterns.append(p)
        save()
        select(p.id)
    }

    func duplicateSelected() {
        let src = selected
        var copy = src
        copy.id = "u-\(UUID().uuidString)"
        copy.name = src.name + " 複製"
        copy.bars = src.bars.map { $0.withNewIDs() }
        let idx = patterns.firstIndex { $0.id == src.id } ?? patterns.count - 1
        patterns.insert(copy, at: idx + 1)
        save()
        select(copy.id)
    }

    func renameSelected(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update { $0.name = trimmed }
    }

    func deleteSelected() {
        guard patterns.count > 1, let idx = patterns.firstIndex(where: { $0.id == selectedID }) else { return }
        patterns.remove(at: idx)
        save()
        select(patterns[max(idx - 1, 0)].id)
    }

    func setTimeSignature(_ ts: TimeSignature) {
        update { p in
            p.timeSignature = ts
            p.bars = p.bars.map { Self.trimToFit($0, capacity: ts.barTicks) }
        }
    }

    func clearBar(_ bar: Int) { editBar(bar) { _ in [] } }

    // MARK: - 編輯小節

    func fits(_ bar: Int, ticks: Int) -> Bool {
        selected.bars[bar].usedTicks + ticks <= selected.timeSignature.barTicks
    }

    /// 從音符盤拖進來。tick = 放開位置換算成小節內的 tick。
    @discardableResult
    func insert(bar: Int, tick: Double, value: NoteValue, rest: Bool) -> Bool {
        guard fits(bar, ticks: value.groupTicks) else { return false }
        editBar(bar) { notes in
            var n = notes
            n.insert(contentsOf: notesFor(value, rest: rest), at: notes.insertionIndex(forTick: tick))
            return n
        }
        return true
    }

    /// 把小節裡的音符（三連音整組）拖到另一個位置或另一個小節。
    @discardableResult
    func move(fromBar: Int, index: Int, toBar: Int, tick: Double) -> Bool {
        let p = selected
        let src = p.bars[fromBar]
        guard src.indices.contains(index) else { return false }
        let range = src.groupRange(index)
        let group = Array(src[range])
        let groupTicks = group.usedTicks
        var remaining = src
        remaining.removeSubrange(range)

        let target = toBar == fromBar ? remaining : p.bars[toBar]
        if toBar != fromBar && target.usedTicks + groupTicks > p.timeSignature.barTicks { return false }

        // 同一小節往後拖：拿掉自己之後，後面的位置都往前挪
        let groupStart = Double(src.startTicks[range.lowerBound])
        let adjTick = toBar == fromBar && tick > groupStart ? tick - Double(groupTicks) : tick
        var newTarget = target
        newTarget.insert(contentsOf: group, at: target.insertionIndex(forTick: adjTick))

        update { pat in
            if toBar == fromBar {
                pat.bars[toBar] = newTarget
            } else {
                pat.bars[fromBar] = remaining
                pat.bars[toBar] = newTarget
            }
        }
        return true
    }

    func delete(bar: Int, index: Int) {
        editBar(bar) { notes in
            guard notes.indices.contains(index) else { return notes }
            var n = notes
            n.removeSubrange(notes.groupRange(index))
            return n
        }
    }

    /// 點一下：音符 ↔ 休止符（三連音只換點到的那一顆）。
    func toggleRest(bar: Int, index: Int) {
        editBar(bar) { notes in
            guard notes.indices.contains(index) else { return notes }
            var n = notes
            n[index].rest.toggle()
            return n
        }
    }

    // MARK: - 內部

    private func editBar(_ bar: Int, _ f: ([Note]) -> [Note]) {
        update { $0.bars[bar] = f($0.bars[bar]) }
    }

    private func update(_ f: (inout Pattern) -> Void) {
        guard let idx = patterns.firstIndex(where: { $0.id == selectedID }) else { return }
        f(&patterns[idx])
        save()
        syncEngine()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(patterns) { defaults.set(data, forKey: Keys.patterns) }
    }

    private static func trimToFit(_ bar: [Note], capacity: Int) -> [Note] {
        var out: [Note] = []
        var used = 0
        var i = 0
        while i < bar.count {
            let r = bar.groupRange(i)
            let t = Array(bar[r]).usedTicks
            if used + t > capacity { break }
            out.append(contentsOf: bar[r])
            used += t
            i = r.upperBound + 1
        }
        return out
    }

    private enum Keys {
        static let patterns = "patterns"
        static let selected = "selected"
        static let bpm = "bpm"
        static let metronome = "metronome"
        static let rhythm = "rhythm"
        static let countIn = "countIn"
    }
}
