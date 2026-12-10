import Foundation

/// 一個四分音符 = 480 tick。所有長度都用 tick 計算，三連音也能整除。
let PPQ = 480
let BAR_COUNT = 2

/// 音符盤上的音符種類。三連音一次放三顆。
enum NoteValue: String, Codable, CaseIterable, Identifiable {
    case whole, half, quarter, eighth, sixteenth, eighthTriplet, quarterTriplet

    var id: String { rawValue }

    var ticks: Int {
        switch self {
        case .whole: return PPQ * 4
        case .half: return PPQ * 2
        case .quarter: return PPQ
        case .eighth: return PPQ / 2
        case .sixteenth: return PPQ / 4
        case .eighthTriplet: return PPQ / 3
        case .quarterTriplet: return PPQ * 2 / 3
        }
    }

    var label: String {
        switch self {
        case .whole: return "全音符"
        case .half: return "二分"
        case .quarter: return "四分"
        case .eighth: return "八分"
        case .sixteenth: return "十六分"
        case .eighthTriplet: return "八分三連音"
        case .quarterTriplet: return "四分三連音"
        }
    }

    /// 畫譜時看起來像哪一種音符（1 = 全音符、2 = 二分 …）
    var looksLike: Int {
        switch self {
        case .whole: return 1
        case .half: return 2
        case .quarter, .quarterTriplet: return 4
        case .eighth, .eighthTriplet: return 8
        case .sixteenth: return 16
        }
    }

    var tupletCount: Int { isTriplet ? 3 : 1 }
    var isTriplet: Bool { self == .eighthTriplet || self == .quarterTriplet }
    /// 放進小節時佔用的總長度（三連音是三顆加起來）
    var groupTicks: Int { ticks * tupletCount }
    var hasFlag: Bool { looksLike >= 8 }
}

struct Note: Identifiable, Codable, Equatable {
    var id = UUID()
    var value: NoteValue
    var rest: Bool
    /// 同一組三連音共用同一個 id；一般音符是 nil
    var tupletID: UUID?
}

struct TimeSignature: Codable, Hashable {
    var beats: Int
    var unit: Int

    var barTicks: Int { beats * (PPQ * 4 / unit) }
    /// 6/8、9/8、12/8 是複拍子：一拍是附點四分
    var isCompound: Bool { unit == 8 && beats % 3 == 0 && beats > 3 }
    var beatTicks: Int { isCompound ? PPQ * 3 / 2 : PPQ * 4 / unit }
    var beatsPerBar: Int { barTicks / beatTicks }
    var label: String { "\(beats)/\(unit)" }

    static let all = [TimeSignature(beats: 4, unit: 4), TimeSignature(beats: 3, unit: 4),
                      TimeSignature(beats: 2, unit: 4), TimeSignature(beats: 6, unit: 8)]
}

struct Pattern: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var timeSignature: TimeSignature
    var bars: [[Note]]

    var loopTicks: Int { timeSignature.barTicks * BAR_COUNT }
}

/// 從音符盤拖出來的一個項目變成要放進小節的音符（三連音 = 三顆）。
func notesFor(_ value: NoteValue, rest: Bool) -> [Note] {
    guard value.isTriplet else { return [Note(value: value, rest: rest)] }
    let group = UUID()
    return (0..<value.tupletCount).map { _ in Note(value: value, rest: rest, tupletID: group) }
}

extension Array where Element == Note {
    var usedTicks: Int { reduce(0) { $0 + $1.value.ticks } }

    /// 每顆音符的起始 tick
    var startTicks: [Int] {
        var t = 0
        return map { n in
            defer { t += n.value.ticks }
            return t
        }
    }

    /// 把 index 調整到三連音組的邊界，避免把一組三連音拆開。
    func snapToGroupBoundary(_ index: Int) -> Int {
        var i = Swift.min(Swift.max(index, 0), count)
        while i > 0, i < count, let t = self[i].tupletID, t == self[i - 1].tupletID { i += 1 }
        return i
    }

    /// index 這顆音符所屬整組（三連音整組，一般音符就是自己）的範圍。
    func groupRange(_ index: Int) -> ClosedRange<Int> {
        guard let tid = self[index].tupletID else { return index...index }
        var start = index, end = index
        while start > 0, self[start - 1].tupletID == tid { start -= 1 }
        while end < count - 1, self[end + 1].tupletID == tid { end += 1 }
        return start...end
    }

    /// 依放開的位置（以 tick 表示）找插入點：放在中心點早於該位置的音符之後。
    func insertionIndex(forTick tick: Double) -> Int {
        let starts = startTicks
        var idx = 0
        for i in indices where Double(starts[i]) + Double(self[i].value.ticks) / 2 < tick { idx = i + 1 }
        return snapToGroupBoundary(idx)
    }

    /// 換成新的 id（複製節奏時用）
    func withNewIDs() -> [Note] {
        var remap: [UUID: UUID] = [:]
        return map { n in
            var c = n
            c.id = UUID()
            if let t = n.tupletID {
                if remap[t] == nil { remap[t] = UUID() }
                c.tupletID = remap[t]
            }
            return c
        }
    }
}

/// 預設節奏：第一次打開 App 時放進清單。
enum Presets {
    private static func bar(_ items: [(NoteValue, Bool)]) -> [Note] {
        items.flatMap { notesFor($0.0, rest: $0.1) }
    }

    static func all() -> [Pattern] {
        let q = (NoteValue.quarter, false), qr = (NoteValue.quarter, true)
        let e = (NoteValue.eighth, false), er = (NoteValue.eighth, true)
        let s = (NoteValue.sixteenth, false), h = (NoteValue.half, false)
        let t8 = (NoteValue.eighthTriplet, false)
        let ts44 = TimeSignature(beats: 4, unit: 4)
        return [
            Pattern(id: "p-quarter", name: "四分與二分", timeSignature: ts44,
                    bars: [bar([q, q, q, q]), bar([q, q, h])]),
            Pattern(id: "p-eighth", name: "八分音符", timeSignature: ts44,
                    bars: [bar([e, e, e, e, q, q]), bar([e, e, q, e, e, q])]),
            Pattern(id: "p-sync", name: "切分", timeSignature: ts44,
                    bars: [bar([e, q, e, e, q, e]), bar([er, e, er, e, q, qr])]),
            Pattern(id: "p-16th", name: "十六分", timeSignature: ts44,
                    bars: [bar([s, s, s, s, q, s, s, s, s, q]), bar([e, s, s, s, s, e, q, q])]),
            Pattern(id: "p-triplet", name: "三連音", timeSignature: ts44,
                    bars: [bar([t8, t8, q, q]), bar([q, t8, q, t8])]),
            Pattern(id: "p-68", name: "6/8 基本", timeSignature: TimeSignature(beats: 6, unit: 8),
                    bars: [bar([e, e, e, e, e, e]), bar([q, e, q, e])]),
        ]
    }
}
