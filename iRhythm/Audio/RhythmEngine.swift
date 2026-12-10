import AVFoundation

/// 一輪循環要播的內容（已經換算成 tick）。建立後不再修改，可以安全地交給音訊執行緒。
final class RhythmLoop {
    let patternID: String
    let length: Int
    let barTicks: Int
    /// 節奏音的起點 tick（已排除休止符），由小到大
    let hits: [Int]
    /// 節拍器每一拍的 tick；accents 標記每小節第一拍
    let clicks: [Int]
    let accents: [Bool]

    init(pattern p: Pattern) {
        let ts = p.timeSignature
        var hits: [Int] = []
        for (b, bar) in p.bars.prefix(BAR_COUNT).enumerated() {
            let starts = bar.startTicks
            for (i, n) in bar.enumerated() where !n.rest { hits.append(b * ts.barTicks + starts[i]) }
        }
        var clicks: [Int] = [], accents: [Bool] = []
        for b in 0..<BAR_COUNT {
            for k in 0..<ts.beatsPerBar {
                clicks.append(b * ts.barTicks + k * ts.beatTicks)
                accents.append(k == 0)
            }
        }
        patternID = p.id
        length = p.loopTicks
        barTicks = ts.barTicks
        self.hits = hits
        self.clicks = clicks
        self.accents = accents
    }
}

/// 目前「聽到」的位置。tick < 0 表示還在預備拍。
struct PlayPosition {
    var patternID: String?
    var tick: Double
    var countIn: Bool
    var countInBeat: Int
}

/// 節奏播放引擎。
///
/// 不用計時器觸發聲音，而是在 AVAudioSourceNode 裡自己算出每一個取樣點：
/// 每個音都落在精確的取樣點上，長時間循環也不會飄掉。
/// 換速度會即時生效；換節奏則等到這一輪（兩小節）結束才無縫接上。
final class RhythmEngine {
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let state = RenderState()

    private(set) var isPlaying = false

    var bpm: Int {
        get { state.bpm }
        set { state.bpm = newValue }
    }
    var metronomeOn: Bool {
        get { state.metronomeOn }
        set { state.metronomeOn = newValue }
    }
    var rhythmSoundOn: Bool {
        get { state.rhythmSoundOn }
        set { state.rhythmSoundOn = newValue }
    }

    func start(_ loop: RhythmLoop, countIn: Bool) {
        if isPlaying { queue(loop); return }
        let session = AVAudioSession.sharedInstance()
        // .playback：靜音開關打開也會有聲音
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setPreferredIOBufferDuration(0.005)
        try? session.setActive(true)

        let sampleRate = session.sampleRate > 0 ? session.sampleRate : 48_000
        state.prepare(sampleRate: sampleRate, loop: loop, countIn: countIn)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        let state = self.state
        let node = AVAudioSourceNode(format: format) { _, timestamp, frameCount, bufferList in
            state.render(frames: Int(frameCount), bufferList: bufferList, hostTime: timestamp.pointee.mHostTime)
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        source = node
        do {
            try engine.start()
            isPlaying = true
        } catch {
            engine.detach(node)
            source = nil
        }
    }

    /// 這一輪播完後換成新的節奏（例如編輯中或切換到另一組）。
    func queue(_ loop: RhythmLoop) {
        guard isPlaying else { return }
        state.setPending(loop)
    }

    func stop() {
        guard isPlaying else { return }
        engine.stop()
        if let source { engine.detach(source) }
        source = nil
        isPlaying = false
    }

    func position(beatTicks: Int) -> PlayPosition? {
        guard isPlaying else { return nil }
        let latency = AVAudioSession.sharedInstance().outputLatency
        return state.position(beatTicks: beatTicks, outputLatency: latency)
    }
}

// MARK: - 音訊執行緒的狀態

/// 音訊執行緒會用到的所有東西都事先配置好，render 時不配置記憶體、不等鎖。
private final class RenderState {
    var bpm = 80
    var metronomeOn = true
    var rhythmSoundOn = true

    private var sampleRate = 48_000.0
    private var samples: [[Float]] = []      // 0 = 木魚, 1 = 重拍, 2 = 一般拍
    private let maxVoices = 16
    private var voiceSample = [Int](repeating: -1, count: 16)
    private var voicePos = [Int](repeating: 0, count: 16)

    private var loop: RhythmLoop!
    private var tick = 0.0
    private var hitIdx = 0
    private var clickIdx = 0
    private var countInTicks: [Int] = []
    private var ciIdx = 0
    private var countIn = false
    private var wrapped = false
    private var prevID: String?
    private var prevLen = 1

    private let pendingLock = NSLock()
    private var pending: RhythmLoop?

    // 給畫面讀的位置
    private var snapEndTick = 0.0
    private var snapEndSeconds = 0.0
    private var snapTicksPerSecond = 0.0
    private var snapLoopLen = 1
    private var snapBarTicks = 1
    private var snapID: String?
    private var snapPrevID: String?
    private var snapPrevLen = 1
    private var snapCountIn = false

    func prepare(sampleRate: Double, loop: RhythmLoop, countIn: Bool) {
        self.sampleRate = sampleRate
        samples = [Sounds.woodblock(sampleRate), Sounds.clickAccent(sampleRate), Sounds.click(sampleRate)]
        for v in 0..<maxVoices { voiceSample[v] = -1; voicePos[v] = 0 }
        self.loop = loop
        self.countIn = countIn
        // 預備拍：先打一小節節拍器，tick 從 -barTicks 開始
        tick = countIn ? -Double(loop.barTicks) : 0
        hitIdx = 0; clickIdx = 0; ciIdx = 0
        countInTicks = loop.clicks.filter { $0 < loop.barTicks }.map { $0 - loop.barTicks }
        wrapped = false
        prevID = nil
        prevLen = loop.length
        pendingLock.lock(); pending = nil; pendingLock.unlock()

        snapEndTick = tick
        snapEndSeconds = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        snapTicksPerSecond = 0
        snapLoopLen = loop.length
        snapBarTicks = loop.barTicks
        snapID = loop.patternID
        snapPrevID = nil
        snapPrevLen = loop.length
        snapCountIn = countIn
    }

    func setPending(_ l: RhythmLoop) {
        pendingLock.lock(); pending = l; pendingLock.unlock()
    }

    private func trigger(_ s: Int) {
        for v in 0..<maxVoices where voiceSample[v] < 0 {
            voiceSample[v] = s; voicePos[v] = 0
            return
        }
    }

    func render(frames: Int, bufferList: UnsafeMutablePointer<AudioBufferList>, hostTime: UInt64) {
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        let tpf = Double(bpm * PPQ) / (60 * sampleRate)

        for i in 0..<frames {
            if tick < 0 {
                while ciIdx < countInTicks.count, tick >= Double(countInTicks[ciIdx]) {
                    trigger(ciIdx == 0 ? 1 : 2); ciIdx += 1
                }
            } else {
                while hitIdx < loop.hits.count, tick >= Double(loop.hits[hitIdx]) {
                    if rhythmSoundOn { trigger(0) }
                    hitIdx += 1
                }
                while clickIdx < loop.clicks.count, tick >= Double(loop.clicks[clickIdx]) {
                    if metronomeOn { trigger(loop.accents[clickIdx] ? 1 : 2) }
                    clickIdx += 1
                }
            }

            var mix: Float = 0
            for v in 0..<maxVoices {
                let s = voiceSample[v]
                if s < 0 { continue }
                let data = samples[s]
                mix += data[voicePos[v]]
                voicePos[v] += 1
                if voicePos[v] >= data.count { voiceSample[v] = -1 }
            }
            mix = Swift.max(-1, Swift.min(1, mix))
            for b in buffers {
                b.mData?.assumingMemoryBound(to: Float.self)[i] = mix
            }

            tick += tpf
            if tick >= Double(loop.length) {
                // 一輪結束：有排隊的新節奏就在這裡接上
                tick -= Double(loop.length)
                prevID = loop.patternID
                prevLen = loop.length
                wrapped = true
                if pendingLock.try() {
                    if let p = pending { loop = p; pending = nil }
                    pendingLock.unlock()
                }
                hitIdx = 0
                clickIdx = 0
            }
        }

        let start = hostTime != 0 ? AVAudioTime.seconds(forHostTime: hostTime)
                                  : AVAudioTime.seconds(forHostTime: mach_absolute_time())
        snapEndSeconds = start + Double(frames) / sampleRate
        snapTicksPerSecond = tpf * sampleRate
        snapLoopLen = loop.length
        snapBarTicks = loop.barTicks
        snapID = loop.patternID
        snapPrevID = prevID
        snapPrevLen = prevLen
        snapCountIn = countIn && !wrapped
        snapEndTick = tick
    }

    func position(beatTicks: Int, outputLatency: Double) -> PlayPosition {
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        var heard = snapEndTick - (snapEndSeconds - now + outputLatency) * snapTicksPerSecond
        var id = snapID
        if !snapCountIn && heard < 0 {
            // 剛跨過一輪，耳朵聽到的還是上一輪尾巴
            heard += Double(snapPrevLen)
            id = snapPrevID ?? id
        }
        if heard < 0 && snapCountIn {
            let beat = Swift.max(1, Int((heard + Double(snapBarTicks)) / Double(beatTicks)) + 1)
            return PlayPosition(patternID: id, tick: heard, countIn: true, countInBeat: beat)
        }
        return PlayPosition(patternID: id, tick: heard, countIn: false, countInBeat: 0)
    }
}

// MARK: - 音色

/// 用程式合成的短音色（不需要音檔）。
enum Sounds {
    /// 節奏音：木魚聲，清楚好辨認。
    static func woodblock(_ sr: Double) -> [Float] {
        synth(sr, 0.09) { t in
            let env = exp(-t * 55)
            let body = sin(2 * .pi * 1050 * t) * 0.75 + sin(2 * .pi * 1720 * t) * 0.25
            let attack = t < 0.002 ? (1 - t / 0.002) * 0.4 : 0
            return (body * env + attack) * 0.85
        }
    }

    /// 節拍器重拍（每小節第一拍）。
    static func clickAccent(_ sr: Double) -> [Float] {
        synth(sr, 0.04) { t in sin(2 * .pi * 2400 * t) * exp(-t * 110) * 0.55 }
    }

    /// 節拍器一般拍。
    static func click(_ sr: Double) -> [Float] {
        synth(sr, 0.035) { t in sin(2 * .pi * 1600 * t) * exp(-t * 130) * 0.32 }
    }

    private static func synth(_ sr: Double, _ seconds: Double, _ f: (Double) -> Double) -> [Float] {
        let n = Int(sr * seconds)
        let fadeOut = Int(sr * 0.004)
        return (0..<n).map { i in
            let t = Double(i) / sr
            let fade = i > n - fadeOut ? Double(n - i) / Double(fadeOut) : 1
            return Float(f(t) * fade)
        }
    }
}
