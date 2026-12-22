import Foundation

/// A single-voice melody read from ABC notation. Times and durations are in eighth notes.
struct ABCTune {
    struct Note { var time: Double; var duration: Double; var midi: Int }
    struct Chord { var time: Double; var symbol: String }

    var title = ""
    var meter = (num: 4, den: 4)
    var secondsPerEighth: Double?
    var tonic = 0          // pitch class
    var minor = false
    var notes: [Note] = []
    var chords: [Chord] = []
    var barTimes: [Double] = []
    var length: Double = 0

    var barLength: Double { 8 * Double(meter.num) / Double(meter.den) }
    var isCompound: Bool { meter.den == 8 && meter.num % 3 == 0 }
}

/// Reads enough of ABC 2.1 for hymn and carol melodies: header fields, key signatures and modes,
/// accidentals (bar-scoped), octaves, lengths, broken rhythms, ties, tuplets, rests, chord symbols,
/// bracketed chords (top note kept), repeats with first/second endings, inline fields.
/// Only the first voice is read; lyrics, decorations and grace notes are skipped.
struct ABCParser {
    private var tune = ABCTune()
    private var unit = 1.0                 // eighths per ABC unit note length
    private var unitSet = false
    private var keySig: [Int: Int] = [:]   // letter index (C=0...B=6) -> semitone offset
    private var barAcc: [Int: Int] = [:]   // letter index * 100 + octave -> offset, cleared at bar lines
    private var t = 0.0
    private var tiePending = false
    private var nextMultiplier = 1.0       // from broken rhythm (> <)
    private var tupletLeft = 0
    private var tupletFactor = 1.0
    private var repeatStart = (note: 0, chord: 0, time: 0.0)
    private var ending1: (note: Int, chord: Int, time: Double)?
    private var firstVoice: String?
    private var skippingVoice = false

    static func parse(_ text: String) -> ABCTune {
        var p = ABCParser()
        p.run(text)
        return p.tune
    }

    private static let letters: [Character] = ["C", "D", "E", "F", "G", "A", "B"]
    private static let semis = [0, 2, 4, 5, 7, 9, 11]

    // MARK: Fields

    private mutating func run(_ text: String) {
        var inBody = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { if inBody { break } else { continue } }
            if line.hasPrefix("%") { continue }
            let chars = Array(line)
            if chars.count >= 2, chars[1] == ":", chars[0].isLetter, chars[0] != "|" {
                field(chars[0], String(chars.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                if chars[0] == "K" { inBody = true }
                continue
            }
            if inBody && !skippingVoice { music(chars) }
        }
        tune.length = t
        if tune.barTimes.last != t { tune.barTimes.append(t) }
    }

    private mutating func field(_ key: Character, _ value: String) {
        let v = value.components(separatedBy: "%")[0].trimmingCharacters(in: .whitespaces)
        switch key {
        case "T": if tune.title.isEmpty { tune.title = v }
        case "M":
            if v == "C" { tune.meter = (4, 4) } else if v == "C|" { tune.meter = (2, 2) } else if let f = fraction(v) { tune.meter = (f.0, f.1) }
            if !unitSet { unit = Double(tune.meter.num) / Double(tune.meter.den) < 0.75 ? 0.5 : 1 }
        case "L":
            if let f = fraction(v) { unit = 8 * Double(f.0) / Double(f.1); unitSet = true }
        case "Q":
            // "1/4=100", "3/8=60" or a bare "100" (= unit notes per minute)
            let parts = v.split(separator: "=")
            if parts.count == 2, let f = fraction(String(parts[0]).components(separatedBy: " ").last ?? ""),
               let bpm = Double(parts[1].trimmingCharacters(in: .whitespaces).prefix(while: { $0.isNumber || $0 == "." })) {
                tune.secondsPerEighth = 60 / bpm / (8 * Double(f.0) / Double(f.1))
            } else if let bpm = Double(v) {
                tune.secondsPerEighth = 60 / bpm / unit
            }
        case "K": setKey(v)
        case "V":
            let id = String(v.split(separator: " ").first ?? "")
            if firstVoice == nil { firstVoice = id }
            skippingVoice = id != firstVoice
        default: break
        }
    }

    private func fraction(_ s: String) -> (Int, Int)? {
        let p = s.split(separator: "/")
        guard p.count == 2, let a = Int(p[0].trimmingCharacters(in: .whitespaces)),
              let b = Int(p[1].trimmingCharacters(in: .whitespaces)), b > 0 else { return nil }
        return (a, b)
    }

    private mutating func setKey(_ v: String) {
        keySig = [:]
        guard let first = v.first, "ABCDEFG".contains(first.uppercased()) else { return }
        var name = String(first).uppercased()
        var rest = Substring(v.dropFirst())
        if let a = rest.first, a == "#" || a == "b" { name += String(a); rest = rest.dropFirst() }
        let mode = rest.trimmingCharacters(in: .whitespaces).lowercased()
        let fifths: [String: Int] = ["C": 0, "G": 1, "D": 2, "A": 3, "E": 4, "B": 5, "F#": 6, "C#": 7, "G#": 8, "D#": 9,
                                     "F": -1, "Bb": -2, "Eb": -3, "Ab": -4, "Db": -5, "Gb": -6, "Cb": -7]
        var offset = 0
        if mode.hasPrefix("mix") { offset = -1 }
        else if mode.hasPrefix("dor") { offset = -2 }
        else if mode.hasPrefix("phr") { offset = -4 }
        else if mode.hasPrefix("lyd") { offset = 1 }
        else if mode.hasPrefix("loc") { offset = -5 }
        else if mode.hasPrefix("aeo") || (mode.hasPrefix("m") && !mode.hasPrefix("maj")) { offset = -3 }
        let count = (fifths[name] ?? 0) + offset
        let sharps: [Character] = ["F", "C", "G", "D", "A", "E", "B"]
        let flats: [Character] = ["B", "E", "A", "D", "G", "C", "F"]
        for i in 0..<min(abs(count), 7) {
            let letter = count > 0 ? sharps[i] : flats[i]
            keySig[Self.letters.firstIndex(of: letter)!] = count > 0 ? 1 : -1
        }
        let li = Self.letters.firstIndex(of: name.first!)!
        tune.tonic = (Self.semis[li] + (name.count > 1 ? (name.last == "#" ? 1 : -1) : 0) + 12) % 12
        tune.minor = offset == -3
    }

    // MARK: Music

    private var current: (note: Int, chord: Int, time: Double) { (tune.notes.count, tune.chords.count, t) }

    private mutating func bar() {
        barAcc = [:]
        if tune.barTimes.last != t { tune.barTimes.append(t) }
    }

    private mutating func endRepeat() {
        let end = ending1 ?? current
        let shift = t - repeatStart.time
        let notes = tune.notes[repeatStart.note..<end.note].map { ABCTune.Note(time: $0.time + shift, duration: $0.duration, midi: $0.midi) }
        let chords = tune.chords[repeatStart.chord..<end.chord].map { ABCTune.Chord(time: $0.time + shift, symbol: $0.symbol) }
        // Bars inside the repeated section, shifted.
        let bars = tune.barTimes.filter { $0 > repeatStart.time && $0 <= end.time }.map { $0 + shift }
        tune.notes += notes
        tune.chords += chords
        t += end.time - repeatStart.time
        for b in bars where tune.barTimes.last.map({ b > $0 }) ?? true { tune.barTimes.append(b) }
        ending1 = nil
        repeatStart = current
    }

    private mutating func music(_ c: [Character]) {
        var i = 0
        func peek(_ k: Int = 0) -> Character? { i + k < c.count ? c[i + k] : nil }

        while i < c.count {
            let ch = c[i]
            switch ch {
            case "%", "&":
                return
            case "\"":
                var j = i + 1
                while j < c.count, c[j] != "\"" { j += 1 }
                let sym = String(c[min(i + 1, c.count)..<min(j, c.count)])
                if let f = sym.first, "ABCDEFG".contains(f) { tune.chords.append(.init(time: t, symbol: sym)) }
                i = j + 1
            case "!", "+":
                var j = i + 1
                while j < c.count, c[j] != ch { j += 1 }
                i = j + 1
            case "{":
                while i < c.count, c[i] != "}" { i += 1 }
                i += 1
            case "[" where peek(1).map { $0.isLetter && peek(2) == ":" } == true:
                var j = i + 1
                while j < c.count, c[j] != "]" { j += 1 }
                let inner = String(c[(i + 1)..<min(j, c.count)])
                if let k = inner.first { field(k, String(inner.dropFirst(2))) }
                i = j + 1
            case "[" where peek(1)?.isNumber == true:
                if peek(1) == "1" { ending1 = current }
                i += 2
                while let p = peek(), p.isNumber || p == "," || p == "-" { i += 1 }
            case "[" where peek(1) == "|":
                bar(); i += 2
            case "[":
                // Chord of notes: keep the top note as the melody.
                i += 1
                var top: (midi: Int, dur: Double)?
                while i < c.count, c[i] != "]" {
                    if let n = readNote(c, &i) { if top == nil || n.midi > top!.midi { top = (n.midi, top?.dur ?? n.dur) } } else { i += 1 }
                }
                i += 1
                let mult = readLength(c, &i)
                if let top { emit(midi: top.midi, length: top.dur * mult) }
            case "|", ":":
                var token = ""
                while let p = peek(), "|:]".contains(p) { token.append(p); i += 1 }
                bar()
                if token.hasPrefix(":") { endRepeat() }
                if token.hasSuffix(":") && !token.hasPrefix(":") || token == "::" { repeatStart = current }
                if let n = peek(), n.isNumber {
                    if n == "1" { ending1 = current }
                    while let p = peek(), p.isNumber || p == "," { i += 1 }
                }
            case "(" where peek(1)?.isNumber == true:
                let p = Int(String(c[i + 1]))!
                tupletLeft = p
                tupletFactor = (p == 2 ? 3.0 : p == 3 || p == 6 ? 2.0 : p == 4 ? 3.0 : (tune.isCompound ? 3.0 : 2.0)) / Double(p)
                i += 2
                while let q = peek(), q == ":" || q.isNumber { i += 1 }
            case ">", "<":
                var k = 0
                while peek() == ch { k += 1; i += 1 }
                let half = pow(0.5, Double(k))
                let factor = ch == ">" ? 2 - half : half
                if var last = tune.notes.popLast() {
                    t += last.duration * (factor - 1)
                    last.duration *= factor
                    tune.notes.append(last)
                }
                nextMultiplier = ch == ">" ? half : 2 - half
            case "-":
                tiePending = true; i += 1
            case "z", "x":
                i += 1
                t += readLength(c, &i) * unit * consumeMultipliers()
            case "Z":
                i += 1
                let n = readLength(c, &i)
                t += n * tune.barLength
            default:
                if let n = readNote(c, &i) {
                    emit(midi: n.midi, length: n.dur)
                } else {
                    i += 1
                }
            }
        }
    }

    private mutating func consumeMultipliers() -> Double {
        var m = nextMultiplier
        nextMultiplier = 1
        if tupletLeft > 0 { m *= tupletFactor; tupletLeft -= 1 }
        return m
    }

    private mutating func emit(midi: Int, length: Double) {
        let dur = length * consumeMultipliers()
        if tiePending, var last = tune.notes.last, last.midi == midi, abs(last.time + last.duration - t) < 0.001 {
            last.duration += dur
            tune.notes[tune.notes.count - 1] = last
        } else {
            tune.notes.append(.init(time: t, duration: dur, midi: midi))
        }
        tiePending = false
        t += dur
    }

    /// Reads accidentals, a note letter, octave marks and a length. Returns duration in eighths.
    private mutating func readNote(_ c: [Character], _ i: inout Int) -> (midi: Int, dur: Double)? {
        var j = i
        var acc: Int?
        while j < c.count, "^_=".contains(c[j]) {
            switch c[j] {
            case "^": acc = (acc ?? 0) + 1
            case "_": acc = (acc ?? 0) - 1
            default: acc = 0
            }
            j += 1
        }
        guard j < c.count, let li = Self.letters.firstIndex(of: Character(c[j].uppercased())), "ABCDEFGabcdefg".contains(c[j]) else {
            return nil
        }
        var octave = c[j].isUppercase ? 4 : 5
        j += 1
        while j < c.count, c[j] == "'" || c[j] == "," { octave += c[j] == "'" ? 1 : -1; j += 1 }
        let slot = li * 100 + octave
        if let acc { barAcc[slot] = acc }
        let offset = barAcc[slot] ?? keySig[li] ?? 0
        let midi = (octave + 1) * 12 + Self.semis[li] + offset
        i = j
        return (midi, readLength(c, &i) * unit)
    }

    /// "2", "3/2", "/2", "/", "//" -> multiplier of the unit length.
    private func readLength(_ c: [Character], _ i: inout Int) -> Double {
        var num = 0.0, hasNum = false
        while i < c.count, let d = c[i].wholeNumberValue { num = num * 10 + Double(d); hasNum = true; i += 1 }
        var value = hasNum ? num : 1
        while i < c.count, c[i] == "/" {
            i += 1
            var den = 0.0, hasDen = false
            while i < c.count, let d = c[i].wholeNumberValue { den = den * 10 + Double(d); hasDen = true; i += 1 }
            value /= hasDen ? den : 2
        }
        return value
    }
}
