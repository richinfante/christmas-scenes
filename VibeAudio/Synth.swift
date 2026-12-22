import Foundation
import Synchronization

// Procedural soundtrack DSP. Pure Swift with no platform dependencies so the same code
// runs on the audio render thread in the app and in tools/render_soundtrack.
// Nothing here allocates after init. Lives in its own framework so it is always built with
// -O: unoptimized, it can't keep up with the audio thread and the output breaks up.

// MARK: - Tunes (public-domain melodies)

public struct Tune {
    struct Event {
        var time: Double      // in eighth notes
        var midi: Int
        var duration: Double  // in eighth notes
        var velocity: Float
        var kind: VoiceKind
    }

    public let name: String
    let secondsPerEighth: Double
    let events: [Event]
    let lengthEighths: Double

    /// Every tune name the synth knows (the ABC carol library).
    public static var allNames: [String] { Carols.library.map(\.name) }

    public static func named(_ name: String) -> Tune {
        (Carols.library.first { $0.name == name } ?? Carols.library[0]).tune
    }

    /// Expands a playlist: tune names, plus "christmas" for every carol. Duplicates are dropped
    /// so a scene can lead with its signature tune and then continue through the rest.
    public static func playlist(_ names: [String]) -> [Tune] {
        var seen = Set<String>()
        var out: [Tune] = []
        for name in names.flatMap({ $0 == "christmas" ? allNames : [$0] }) where seen.insert(name).inserted {
            out.append(named(name))
        }
        return out.isEmpty ? [named("silentNight")] : out
    }

    private static let pitchClasses: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]

    /// Chord symbol ("F#m7", "Bb", "G/B") -> (root pitch class, third, has seventh)
    static func chord<S: StringProtocol>(_ symbol: S) -> (root: Int, third: Int, seventh: Bool)? {
        guard let letter = symbol.first, var pc = pitchClasses[letter] else { return nil }
        var rest = symbol.dropFirst()
        if rest.first == "#" { pc += 1; rest = rest.dropFirst() } else if rest.first == "b" { pc -= 1; rest = rest.dropFirst() }
        let quality = String(rest.prefix { $0 != "/" })
        let minor = (quality.hasPrefix("m") && !quality.hasPrefix("maj")) || quality.hasPrefix("dim")
        return ((pc + 12) % 12, minor ? 3 : 4, quality.contains("7"))
    }

    struct ChordSpan { var time: Double; var duration: Double; var root: Int; var third: Int; var seventh: Bool }

    /// Rolling left-hand arpeggio (R 5 10 12 10 5 in eighths) plus a soft pad under each chord.
    static func accompaniment(_ spans: [ChordSpan], rng: inout SplitMix) -> [Event] {
        let pattern = [0, 7, 16, 19, 16, 7]
        var events: [Event] = []
        for span in spans {
            var root = 45 + (span.root - 9 + 12) % 12  // A2...G#3
            if root > 54 { root -= 12 }
            var k = 0
            while Double(k) < span.duration - 0.01 {
                let interval = pattern[k % pattern.count]
                let iv = interval == 16 ? 12 + span.third : interval
                events.append(Event(time: span.time + Double(k), midi: root + iv, duration: 3,
                                    velocity: (k % pattern.count == 0 ? 0.3 : 0.2) + 0.05 * rng.nextFloat(), kind: .piano))
                k += 1
            }
            var padNotes = [root + 12, root + 12 + span.third, root + 19]
            if span.seventh { padNotes.append(root + 22) }
            for n in padNotes {
                events.append(Event(time: span.time, midi: n, duration: span.duration, velocity: 0.07, kind: .pad))
            }
        }
        return events
    }

    private static func seed(_ name: String) -> SplitMix {
        SplitMix(seed: name.utf8.reduce(0) { $0 &* 31 &+ UInt64($1) })
    }

    /// Builds a tune from ABC. Uses the ABC's chord symbols, or harmonizes the melody when it has none.
    /// The melody is transposed into a comfortable piano register (lowest note around G3...C4).
    static func fromABC(_ abc: String, name: String, secondsPerEighth: Double?) -> Tune {
        let parsed = ABCParser.parse(abc)
        var rng = seed(name)
        let lowest = parsed.notes.map(\.midi).min() ?? 60
        let shift = lowest < 55 ? 12 : (lowest > 67 ? -12 : 0)

        var events = parsed.notes.map { n in
            Event(time: n.time + Double(rng.nextFloat() - 0.5) * 0.08, midi: n.midi + shift, duration: n.duration,
                  velocity: 0.5 + 0.12 * rng.nextFloat(), kind: .piano)
        }
        var spans: [ChordSpan] = []
        let symbols = parsed.chords.compactMap { c in chord(c.symbol).map { (c.time, $0) } }
        if symbols.count >= 2 {
            for (i, (time, c)) in symbols.enumerated() {
                let end = i + 1 < symbols.count ? symbols[i + 1].0 : parsed.length
                if end > time { spans.append(ChordSpan(time: time, duration: end - time, root: c.root, third: c.third, seventh: c.seventh)) }
            }
        } else {
            spans = Harmonizer.harmonize(parsed)
        }
        events += accompaniment(spans, rng: &rng)
        // Let the last chord ring out before the next tune.
        let tail = 6.0
        events.sort { $0.time < $1.time }
        let spe = secondsPerEighth ?? parsed.secondsPerEighth.map { $0 * 1.3 } ?? 0.33
        return Tune(name: name, secondsPerEighth: spe, events: events, lengthEighths: parsed.length + tail)
    }
}

/// Hymn-style harmonization for melodies without chord symbols.
///
/// Chooses one chord per beat with a Viterbi search: each candidate chord scores by how much
/// of the melody it covers (accented and long notes count more), plus progression preferences
/// (dominant -> tonic, IV -> V, secondary dominants resolving, holding through weak beats).
/// Consecutive beats with the same chord merge into one span.
enum Harmonizer {
    private struct Candidate { var offset: Int; var third: Int; var prior: Double; var diatonic: Bool }

    static func harmonize(_ tune: ABCTune) -> [Tune.ChordSpan] {
        guard !tune.notes.isEmpty, tune.length > 0 else { return [] }

        // A major-key signature whose melody ends on the relative minor's tonic is really minor
        // (e.g. God Rest Ye written with one sharp).
        var tonic = tune.tonic
        var minor = tune.minor
        if !minor, let last = tune.notes.last, last.midi % 12 == (tonic + 9) % 12 {
            tonic = (tonic + 9) % 12
            minor = true
        }
        let candidates: [Candidate] = minor
            ? [.init(offset: 0, third: 3, prior: 0.3, diatonic: true),    // i
               .init(offset: 5, third: 3, prior: 0.15, diatonic: true),   // iv
               .init(offset: 7, third: 4, prior: 0.25, diatonic: true),   // V
               .init(offset: 3, third: 4, prior: 0.1, diatonic: true),    // III
               .init(offset: 8, third: 4, prior: 0.05, diatonic: true),   // VI
               .init(offset: 10, third: 4, prior: 0.05, diatonic: true),  // VII
               .init(offset: 7, third: 3, prior: -0.1, diatonic: true),   // v
               .init(offset: 2, third: 4, prior: -0.3, diatonic: false)]  // V/V
            : [.init(offset: 0, third: 4, prior: 0.3, diatonic: true),    // I
               .init(offset: 5, third: 4, prior: 0.2, diatonic: true),    // IV
               .init(offset: 7, third: 4, prior: 0.25, diatonic: true),   // V
               .init(offset: 9, third: 3, prior: 0.05, diatonic: true),   // vi
               .init(offset: 2, third: 3, prior: 0.05, diatonic: true),   // ii
               .init(offset: 4, third: 3, prior: -0.15, diatonic: true),  // iii
               .init(offset: 2, third: 4, prior: -0.25, diatonic: false), // V/V
               .init(offset: 4, third: 4, prior: -0.35, diatonic: false), // V/vi
               .init(offset: 9, third: 4, prior: -0.4, diatonic: false)]  // V/ii

        // Beat grid anchored on the first full bar line so pickups line up.
        let beat = tune.isCompound ? 3.0 : 2.0
        let anchor = tune.barTimes.first(where: { $0 > 0.01 }) ?? 0
        var grid: [Double] = []
        var g = anchor
        while g > 0.01 { g -= beat }
        g = max(g, 0)
        while g < tune.length - 0.01 { grid.append(g); g += beat }
        if grid.first.map({ $0 > 0.01 }) ?? true { grid.insert(0, at: 0) }
        func isDownbeat(_ t: Double) -> Bool {
            let r = (t - anchor).truncatingRemainder(dividingBy: tune.barLength)
            return abs(r) < 0.01 || abs(abs(r) - tune.barLength) < 0.01
        }

        func fit(_ c: Candidate, _ a: Double, _ b: Double) -> Double {
            let root = (tonic + c.offset) % 12
            let tones: Set<Int> = [root, (root + c.third) % 12, (root + 7) % 12]
            var score = 0.0
            for n in tune.notes where n.time < b - 0.001 && n.time + n.duration > a + 0.001 {
                let overlap = min(n.time + n.duration, b) - max(n.time, a)
                var w = abs(n.time - a) < 0.01 ? 1.4 : (n.time < a ? 1.0 : 0.6)  // struck on the beat counts most
                if isDownbeat(n.time) { w *= 1.25 }
                score += (tones.contains(n.midi % 12) ? 1 : -0.8) * overlap * w
            }
            return score
        }

        func barStart(_ t: Double) -> Double {
            let r = (t - anchor).truncatingRemainder(dividingBy: tune.barLength)
            return t - (r < 0 ? r + tune.barLength : r)
        }

        /// Fit on this beat, plus fit across the whole bar so passing notes don't each get a chord.
        func emission(_ c: Candidate, _ a: Double, _ b: Double) -> Double {
            let bs = max(barStart(a + 0.001), 0)
            return c.prior + 0.4 * fit(c, a, b) + 0.25 * fit(c, bs, min(bs + tune.barLength, tune.length))
        }

        func transition(_ from: Candidate, _ to: Candidate, downbeat: Bool) -> Double {
            let f = (tonic + from.offset) % 12, t = (tonic + to.offset) % 12
            if f == t && from.third == to.third { return 0 }
            var s = downbeat ? -0.25 : -1.1
            if from.third == 4 && f == (t + 7) % 12 { s += 0.5 }      // dominant resolves down a fifth
            else if f == (t + 5) % 12 { s += 0.25 }                   // up a fifth / plagal
            else if (f + 2) % 12 == t { s += 0.15 }                   // step up (IV-V, V-vi)
            else if (f + 9) % 12 == t { s += 0.1 }                    // down a third (I-vi, vi-IV)
            if !from.diatonic && !(f == (t + 7) % 12) { s -= 0.6 }    // secondary dominants must resolve
            if from.offset == 7 && to.offset == 5 && !minor { s -= 0.3 } // V -> IV retrogression
            return s
        }

        // Viterbi over beats.
        let n = grid.count, k = candidates.count
        var score = [[Double]](repeating: [Double](repeating: -.infinity, count: k), count: n)
        var back = [[Int]](repeating: [Int](repeating: 0, count: k), count: n)
        for i in 0..<n {
            let a = grid[i], b = i + 1 < n ? grid[i + 1] : tune.length
            let down = isDownbeat(a)
            for c in 0..<k {
                var e = emission(candidates[c], a, b)
                if i == n - 1 { e += c == 0 ? 6 : -6 }  // end on the tonic
                if i == 0 { e += c == 0 ? 1.5 : 0 }
                if i == 0 { score[i][c] = e; continue }
                for p in 0..<k {
                    let v = score[i - 1][p] + transition(candidates[p], candidates[c], downbeat: down) + e
                    if v > score[i][c] { score[i][c] = v; back[i][c] = p }
                }
            }
        }
        var path = [Int](repeating: 0, count: n)
        path[n - 1] = (0..<k).max { score[n - 1][$0] < score[n - 1][$1] }!
        for i in stride(from: n - 1, to: 0, by: -1) { path[i - 1] = back[i][path[i]] }

        var spans: [Tune.ChordSpan] = []
        for i in 0..<n {
            let c = candidates[path[i]]
            let root = (tonic + c.offset) % 12
            let a = grid[i], b = i + 1 < n ? grid[i + 1] : tune.length
            if var last = spans.last, last.root == root, last.third == c.third {
                last.duration = b - last.time
                spans[spans.count - 1] = last
            } else {
                spans.append(Tune.ChordSpan(time: a, duration: b - a, root: root, third: c.third, seventh: !c.diatonic || c.offset == 7 && c.third == 4 && i + 1 < n && path[i + 1] == 0))
            }
        }
        return spans
    }
}

enum VoiceKind { case piano, pad }

// MARK: - Music synth

/// Soft felt-piano + pad voices playing a playlist of `Tune`s, in order or shuffled.
///
/// Partials are rotation oscillators (a complex multiply per sample, no `sin` calls), and all
/// voice state lives in flat preallocated buffers indexed [voice * partials + k].
public final class MusicSynth {
    private let sampleRate: Double
    private let tunes: [Tune]
    private var order: [Int]
    private var position = 0
    private let shuffle: Bool
    private let loops: Bool
    /// Playback rate like a turntable: 0.8 = "slowed" (slower, ~4 semitones lower, longer tails).
    private let rate: Double
    private var finished = false
    /// Set from the UI thread, consumed on the render thread.
    private let skipRequested = Atomic<Bool>(false)
    /// Index into `tunes` of a song requested to play now (-1: none). Set from the UI thread.
    private let requestedTune = Atomic<Int>(-1)
    /// Index into `tunes` of the song playing, published by the render thread for the UI.
    private let playingIndex = Atomic<Int>(0)
    private var rng = SplitMix(seed: UInt64.random(in: 0...UInt64.max))
    private var tune: Tune { tunes[order[position]] }
    private let partials = 6
    private let maxVoices = 48

    // Per partial: oscillator state (re, im), per-sample rotation (cos, sin), amplitude, decay.
    private let re: UnsafeMutablePointer<Float>
    private let im: UnsafeMutablePointer<Float>
    private let rotC: UnsafeMutablePointer<Float>
    private let rotS: UnsafeMutablePointer<Float>
    private let amp: UnsafeMutablePointer<Float>
    private let decay: UnsafeMutablePointer<Float>
    // Per voice.
    private let active: UnsafeMutablePointer<Bool>
    private let env: UnsafeMutablePointer<Float>
    private let envCoef: UnsafeMutablePointer<Float>
    private let releaseCoef: UnsafeMutablePointer<Float>
    private let samplesLeft: UnsafeMutablePointer<Int>
    private let gainL: UnsafeMutablePointer<Float>
    private let gainR: UnsafeMutablePointer<Float>

    private var sampleClock: Double = 0
    private var nextEvent = 0
    private var loopStart: Double = 0

    public convenience init(tune: Tune, sampleRate: Double) {
        self.init(tunes: [tune], sampleRate: sampleRate, shuffle: false)
    }

    /// With `shuffle`, tunes play in random order, reshuffled after each full pass and never
    /// repeating back to back.
    /// Without `loops`, playback stops after one pass through the playlist (used for exports).
    public init(tunes: [Tune], sampleRate: Double, shuffle: Bool = true, loops: Bool = true, rate: Double = 1) {
        precondition(!tunes.isEmpty)
        self.tunes = tunes
        self.shuffle = shuffle
        self.loops = loops
        self.rate = rate
        order = Array(tunes.indices)
        self.sampleRate = sampleRate
        func buffer<T>(_ count: Int, _ value: T) -> UnsafeMutablePointer<T> {
            let p = UnsafeMutablePointer<T>.allocate(capacity: count)
            p.initialize(repeating: value, count: count)
            return p
        }
        let n = maxVoices * partials
        re = buffer(n, 0); im = buffer(n, 0); rotC = buffer(n, 1); rotS = buffer(n, 0)
        amp = buffer(n, 0); decay = buffer(n, 1)
        active = buffer(maxVoices, false); env = buffer(maxVoices, 0)
        envCoef = buffer(maxVoices, 0); releaseCoef = buffer(maxVoices, 0)
        samplesLeft = buffer(maxVoices, 0); gainL = buffer(maxVoices, 0); gainR = buffer(maxVoices, 0)
        if shuffle { reshuffle() }
        playingIndex.store(order[0], ordering: .relaxed)
    }

    deinit {
        [re, im, rotC, rotS, amp, decay, env, envCoef, releaseCoef, gainL, gainR].forEach { $0.deallocate() }
        active.deallocate()
        samplesLeft.deallocate()
    }

    private func start(_ e: Tune.Event) {
        // Take a free voice, or steal the quietest.
        var v = 0
        var quietest = Float.greatestFiniteMagnitude
        for i in 0..<maxVoices {
            if !active[i] { v = i; break }
            let level = env[i] * amp[i * partials]
            if level < quietest { quietest = level; v = i }
        }
        let f = 440.0 * pow(2.0, Double(e.midi - 69) / 12.0) * rate
        let stretch = Float(1 / rate)  // a slowed recording stretches every decay and release too
        let base = v * partials
        let sr = Float(sampleRate)
        func setPartial(_ k: Int, freq: Double, amplitude: Float, decayRate: Float, phase: Double) {
            let w = 2 * Double.pi * min(freq, sampleRate * 0.45) / sampleRate
            rotC[base + k] = Float(cos(w)); rotS[base + k] = Float(sin(w))
            re[base + k] = Float(cos(phase)); im[base + k] = Float(sin(phase))
            amp[base + k] = freq < sampleRate * 0.45 ? amplitude : 0
            decay[base + k] = decayRate == 0 ? 1 : exp(-decayRate / sr)
        }
        switch e.kind {
        case .piano:
            // Slightly inharmonic partials; upper partials and higher notes die faster.
            let pitchRate = 0.55 + Float(max(e.midi - 48, 0)) * 0.035
            for k in 0..<partials {
                let kk = Double(k + 1)
                setPartial(k, freq: f * kk * (1 + 0.0004 * kk * kk).squareRoot(),
                           amplitude: e.velocity / pow(Float(k + 1), 1.6) * (k == 1 ? 0.7 : 1),
                           decayRate: pitchRate * (1 + 0.7 * Float(k)) / stretch, phase: 0)
            }
            envCoef[v] = 1 - exp(-1 / (0.005 * stretch * sr))
            releaseCoef[v] = 1 - exp(-1 / (0.35 * stretch * sr))
        case .pad:
            // Two detuned fundamentals and quiet octaves, no partial decay.
            let detune = [1.0, 1.004, 0.997, 2.0, 2.003, 3.0]
            let level: [Float] = [1, 0.8, 0.8, 0.25, 0.2, 0.08]
            for k in 0..<partials {
                setPartial(k, freq: f * detune[k], amplitude: e.velocity * level[k], decayRate: 0, phase: Double(k) * 1.7)
            }
            envCoef[v] = 1 - exp(-1 / (1.2 * stretch * sr))
            releaseCoef[v] = 1 - exp(-1 / (2.5 * stretch * sr))
        }
        let pan = Float(max(-0.6, min(0.6, Double(e.midi - 62) / 30)))
        gainL[v] = cos((pan + 1) * .pi / 4)
        gainR[v] = sin((pan + 1) * .pi / 4)
        env[v] = 0
        samplesLeft[v] = Int(e.duration * tune.secondsPerEighth / rate * sampleRate)
        active[v] = true
    }

    /// Skip to the next tune: current notes are released (they ring out naturally) and the next
    /// tune starts about a second later. Safe to call from any thread.
    public func skipToNext() {
        skipRequested.store(true, ordering: .relaxed)
    }

    /// Play a specific song now (by tune name); the shuffle continues from it afterwards.
    /// Ignored if the song isn't in this synth's playlist. Safe to call from any thread.
    public func play(tuneNamed name: String) {
        guard let i = tunes.firstIndex(where: { $0.name == name }) else { return }
        requestedTune.store(i, ordering: .relaxed)
    }

    /// Name of the song playing now. Safe to read from any thread.
    public var playingTuneName: String { tunes[playingIndex.load(ordering: .relaxed)].name }

    /// Name of the tune currently playing, as seen on the render thread (for tests).
    var currentTuneName: String { tune.name }

    /// Release what's playing (it rings out naturally) and start the tune now at `position`
    /// after `gap` seconds.
    private func restart(after gap: Double) {
        for v in 0..<maxVoices where active[v] { samplesLeft[v] = 0 }
        nextEvent = 0
        finished = false
        loopStart = sampleClock + sampleRate * gap
        playingIndex.store(order[position], ordering: .relaxed)
    }

    private func performSkip() {
        advance()
        restart(after: 1.0)
    }

    /// Jump to tune `index`: swap it into the current slot of the shuffle order. No allocation.
    private func performJump(to index: Int) {
        if let p = order.firstIndex(of: index) { order.swapAt(p, position) }
        restart(after: 0.3)
    }

    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        if skipRequested.exchange(false, ordering: .relaxed) { performSkip() }
        let requested = requestedTune.exchange(-1, ordering: .relaxed)
        if requested >= 0 { performJump(to: requested) }
        for i in 0..<frames {
            left[i] = 0
            right[i] = 0
        }
        var i = 0
        while i < frames {
            // Fire events due now, then render up to the next event (or the buffer end).
            var until = frames
            while true {
                let samplesPerEighth = tune.secondsPerEighth / rate * sampleRate
                if finished { break }
                if nextEvent >= tune.events.count {
                    let loopEnd = loopStart + tune.lengthEighths * samplesPerEighth
                    if sampleClock >= loopEnd {
                        if !loops && position == order.count - 1 { finished = true; break }
                        loopStart = loopEnd
                        nextEvent = 0
                        advance()
                        playingIndex.store(order[position], ordering: .relaxed)
                        continue
                    }
                    until = min(until, i + max(Int((loopEnd - sampleClock).rounded(.up)), 1))
                    break
                }
                let due = loopStart + max(tune.events[nextEvent].time, 0) * samplesPerEighth
                if due <= sampleClock {
                    start(tune.events[nextEvent])
                    nextEvent += 1
                } else {
                    until = min(until, i + max(Int((due - sampleClock).rounded(.up)), 1))
                    break
                }
            }
            let n = until - i
            for v in 0..<maxVoices where active[v] {
                renderVoice(v, left: left + i, right: right + i, frames: n)
            }
            sampleClock += Double(n)
            i = until
        }
        for i in 0..<frames {
            left[i] *= 0.45
            right[i] *= 0.45
        }
    }

    /// Next tune. Runs on the render thread: reshuffles `order` in place, no allocation.
    private func advance() {
        position += 1
        guard position >= order.count else { return }
        position = 0
        guard shuffle, order.count > 1 else { return }
        let last = order[order.count - 1]
        reshuffle()
        if order[0] == last { order.swapAt(0, 1 + Int(rng.next() % UInt64(order.count - 1))) }
    }

    private func reshuffle() {
        for i in stride(from: order.count - 1, to: 0, by: -1) {
            order.swapAt(i, Int(rng.next() % UInt64(i + 1)))
        }
    }

    private func renderVoice(_ v: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        let base = v * partials
        var e = env[v]
        var left_ = samplesLeft[v]
        let attack = envCoef[v], release = releaseCoef[v]
        let gl = gainL[v], gr = gainR[v]
        for j in 0..<frames {
            var s: Float = 0
            for k in base..<(base + partials) {
                let r = re[k], m = im[k]
                re[k] = r * rotC[k] - m * rotS[k]
                im[k] = r * rotS[k] + m * rotC[k]
                s += amp[k] * m
                amp[k] *= decay[k]
            }
            if left_ > 0 {
                left_ -= 1
                e += (1 - e) * attack
            } else {
                e -= e * release
            }
            s *= e
            left[j] += s * gl
            right[j] += s * gr
        }
        // Renormalize the oscillators once per block so float rounding can't make them drift.
        for k in base..<(base + partials) {
            let mag = (re[k] * re[k] + im[k] * im[k]).squareRoot()
            if mag > 0 { re[k] /= mag; im[k] /= mag }
        }
        env[v] = e
        samplesLeft[v] = left_
        if (left_ == 0 && e < 0.0005) || amp[base] < 0.00005 { active[v] = false }
    }
}

// MARK: - RNG

/// Tiny deterministic RNG safe to use on the render thread.
struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func nextFloat() -> Float { Float(next() >> 40) / Float(1 << 24) }
}
