// Offline render of a procedural music track, using the app's own synth + the same reverb.
//   tools/render_soundtrack.sh silentNight 180 out.m4a
import AVFoundation

let args = CommandLine.arguments
if args.count == 2, args[1] == "--check" {
    // Parse every ABC carol and report bars whose length doesn't match the meter.
    for carol in Carols.library {
        let t = ABCParser.parse(carol.abc)
        var bad: [String] = []
        let bars = zip([0] + t.barTimes, t.barTimes).map { $1 - $0 }.filter { $0 > 0.001 }
        for (i, len) in bars.enumerated() where abs(len - t.barLength) > 0.01 && i != 0 && i != bars.count - 1 {
            bad.append("bar \(i + 1)=\(len)")
        }
        let range = (t.notes.map(\.midi).min() ?? 0, t.notes.map(\.midi).max() ?? 0)
        let tune = carol.tune
        print("\(carol.name): \(t.notes.count) notes, \(t.chords.count) chords, \(bars.count) bars of \(t.barLength), " +
              "midi \(range.0)-\(range.1), \(Int(tune.lengthEighths * tune.secondsPerEighth))s" + (bad.isEmpty ? "" : "  ODD: " + bad.joined(separator: ", ")))
    }
    exit(0)
}
if args.count == 3, args[1] == "--check-file" {
    // Parse one .abc file with the app's parser: bar lengths vs meter, range, first notes.
    let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    let t = ABCParser.parse(try String(contentsOfFile: args[2], encoding: .utf8))
    let bars = zip([0] + t.barTimes, t.barTimes).map { $1 - $0 }.filter { $0 > 0.001 }
    let odd = bars.enumerated().filter { abs($0.element - t.barLength) > 0.01 }.map { "bar \($0.offset + 1)=\($0.element / 2) beats(quarters)" }
    print("title: \(t.title)  meter: \(t.meter.num)/\(t.meter.den)  key tonic pc: \(t.tonic) minor: \(t.minor)")
    print("notes: \(t.notes.count)  bars: \(bars.count) (expected \(t.barLength / 2) quarters each)")
    print("bars not matching meter (first/last may be pickup): " + (odd.isEmpty ? "none" : odd.joined(separator: ", ")))
    print("notes (name+octave:eighths): " + t.notes.map { "\(names[$0.midi % 12])\($0.midi / 12 - 1):\($0.duration)" }.joined(separator: " "))
    exit(0)
}
if args.count == 3, args[1] == "--notes" {
    let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    let t = ABCParser.parse(Carols.library.first { $0.name == args[2] }!.abc)
    print(t.notes.prefix(14).map { "\(names[$0.midi % 12])\($0.midi / 12 - 1):\($0.duration)" }.joined(separator: " "))
    exit(0)
}
if args.count == 2, args[1] == "--list" {
    Tune.allNames.forEach { print($0) }
    exit(0)
}
let sampleRate = 48_000.0
let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!

/// Renders the synth through the app's reverb into an .m4a (or .wav) file.
/// `--slowed` matches the app's "Slowed" playback style: 0.8 rate plus a bigger, wetter room.
let slowed = args.contains("--slowed")
let rate = slowed ? 0.8 : 1.0

func render(_ music: MusicSynth, seconds: Double, to url: URL) throws {
    let engine = AVAudioEngine()
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
    let musicNode = AVAudioSourceNode(format: format) { _, _, n, abl in
        let b = UnsafeMutableAudioBufferListPointer(abl)
        music.render(left: b[0].mData!.assumingMemoryBound(to: Float.self), right: b[1].mData!.assumingMemoryBound(to: Float.self), frames: Int(n))
        return noErr
    }
    let reverb = AVAudioUnitReverb()
    reverb.loadFactoryPreset(slowed ? .cathedral : .largeHall2)
    reverb.wetDryMix = slowed ? 62 : 42
    engine.attach(musicNode)
    engine.attach(reverb)
    engine.connect(musicNode, to: reverb, format: format)
    engine.connect(reverb, to: engine.mainMixerNode, format: format)
    try engine.start()

    let settings: [String: Any] = url.pathExtension == "wav"
        ? format.settings
        : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: engine.manualRenderingMaximumFrameCount)!
    let total = AVAudioFramePosition(seconds * sampleRate)
    while engine.manualRenderingSampleTime < total {
        let n = min(AVAudioFrameCount(total - engine.manualRenderingSampleTime), buffer.frameCapacity)
        guard try engine.renderOffline(n, to: buffer) == .success else { break }
        try file.write(from: buffer)
    }
    file.close()
    engine.stop()
}

if args.count >= 3, args[1] == "--all" {
    // One file per carol: a single pass plus a few seconds for the reverb to ring out.
    let dir = URL(fileURLWithPath: args[2], isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for carol in Carols.library {
        let tune = carol.tune
        let seconds = tune.lengthEighths * tune.secondsPerEighth / rate + 4
        let slug = String(carol.title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
            .split(separator: "-").joined(separator: "-")
        let url = dir.appendingPathComponent("\(slug).m4a")
        try render(MusicSynth(tunes: [tune], sampleRate: sampleRate, shuffle: false, loops: false, rate: rate), seconds: seconds, to: url)
        print("wrote \(url.lastPathComponent) (\(Int(seconds))s)")
    }
    exit(0)
}

guard args.count >= 4, let seconds = Double(args[2]) else {
    print("usage: render_soundtrack <tune[,tune...]|christmas> <seconds> <out.m4a|.wav> [--shuffle] [--slowed]")
    print("       render_soundtrack --all <dir> [--slowed]   one .m4a per carol")
    print("       render_soundtrack --list | --check | --notes <tune> | --check-file <file.abc>")
    exit(1)
}
let music = MusicSynth(tunes: Tune.playlist(args[1].split(separator: ",").map(String.init)), sampleRate: sampleRate,
                       shuffle: args.contains("--shuffle"), rate: rate)
let url = URL(fileURLWithPath: args[3])
try render(music, seconds: seconds, to: url)
print("wrote \(url.path) (\(Int(seconds))s)")
