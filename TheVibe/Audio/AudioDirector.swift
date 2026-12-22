import AVFoundation
import MediaPlayer
import Observation
import VibeAudio

/// How the generated music is played back.
enum PlaybackStyle: String, CaseIterable, Identifiable {
    case normal
    /// Like the "slowed + reverb" edits: 80% speed (which also drops the pitch ~4 semitones),
    /// longer tails, a bigger and wetter room.
    case slowed

    var id: String { rawValue }
    var title: String { self == .normal ? "Normal" : "Slowed" }
    var detail: String { self == .normal ? "As written" : "Slower, deeper, more reverb" }
    var rate: Double { self == .normal ? 1.0 : 0.8 }
    var reverbPreset: AVAudioUnitReverbPreset { self == .normal ? .largeHall2 : .cathedral }
    var reverbMix: Float { self == .normal ? 42 : 62 }
}

/// Where the music comes from.
enum MusicSource: String, CaseIterable, Identifiable {
    /// Our own synthesized public-domain carols.
    case generated
    /// A playlist from Apple Music (catalog or the user's library), via MusicKit.
    case appleMusic

    var id: String { rawValue }
}

/// Owns the audio engine and crossfades between per-scene music, or hands playback to Apple Music.
///
/// Graph:  music source(s) -> musicBus -> reverb -> main mixer
///
/// Scene ambience (fire, wind, ...) will be separate recorded soundscapes on their own bus,
/// independent of the music; `SceneManifest.AudioSpec.ambience` is reserved for that.
///
/// Output changes (picking a HomePod / AirPlay speaker, plugging in headphones, Bluetooth) make
/// AVAudioEngine stop itself and post a configuration change; interruptions (Siri, another app)
/// stop it too. Both are handled by reconnecting and restarting in place, so the current song
/// carries on from where it was on the new output.
@MainActor
@Observable
final class AudioDirector {
    let appleMusic: AppleMusic

    /// Saved between launches.
    var musicSource: MusicSource = MusicSource(rawValue: UserDefaults.standard.string(forKey: "musicSource") ?? "") ?? .generated {
        didSet {
            guard musicSource != oldValue else { return }
            UserDefaults.standard.set(musicSource.rawValue, forKey: "musicSource")
            applySource()
        }
    }

    /// Saved between launches. Changing it crossfades to a new song in the new style.
    var playbackStyle: PlaybackStyle = PlaybackStyle(rawValue: UserDefaults.standard.string(forKey: "playbackStyle") ?? "") ?? .normal {
        didSet {
            guard playbackStyle != oldValue else { return }
            UserDefaults.standard.set(playbackStyle.rawValue, forKey: "playbackStyle")
            applyReverb()
            if let playlist = currentPlaylist {
                currentPlaylist = nil  // force a new track
                play(SceneManifest.AudioSpec(music: playlist), volume: targetVolume)
            }
        }
    }

    /// When false, generated music fades out. On iPhone/iPad the session mixes with other audio,
    /// so Spotify / Apple Music can play alongside.
    var musicEnabled = true {
        didSet {
            if musicSource == .appleMusic {
                if musicEnabled { Task { await appleMusic.play() } } else { appleMusic.pause() }
                return
            }
            current?.ramp(to: musicEnabled ? targetVolume : 0, over: 1.5)
            publishNowPlaying()
        }
    }

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let musicBus = AVAudioMixerNode()
    @ObservationIgnored private let reverb = AVAudioUnitReverb()
    @ObservationIgnored private var current: MusicTrack?
    @ObservationIgnored private var currentPlaylist: [String]?
    @ObservationIgnored private var targetVolume: Float = 1
    @ObservationIgnored nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    /// What the visible screen last asked for, so switching sources can resume it.
    @ObservationIgnored private var lastSpec: SceneManifest.AudioSpec?
    @ObservationIgnored private var nowPlayingTitle: String?
    @ObservationIgnored private var lastToggle = Date.distantPast

    init(appleMusic: AppleMusic) {
        self.appleMusic = appleMusic
        engine.attach(musicBus)
        engine.attach(reverb)
        applyReverb()
        engine.connect(musicBus, to: reverb, format: nil)
        engine.connect(reverb, to: engine.mainMixerNode, format: nil)

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recover(reason: "output configuration changed") }
        })
        #if os(iOS) || os(tvOS)
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw.flatMap(AVAudioSession.InterruptionType.init) == .ended {
                MainActor.assumeIsolated { self?.recover(reason: "interruption ended") }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recover(reason: "route changed") }
        })
        #endif
        registerRemoteCommands()
        appleMusic.onSelectionChange = { [weak self] in
            guard let self, self.musicSource == .appleMusic, self.lastSpec != nil, self.musicEnabled else { return }
            Task { await self.appleMusic.play() }
        }
    }

    /// Switch between our music and Apple Music, picking up whatever the screen is showing.
    private func applySource() {
        switch musicSource {
        case .appleMusic:
            current?.fadeOutAndDetach(over: 1.5)
            current = nil
            currentPlaylist = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil  // MusicKit's player publishes its own
            if lastSpec != nil, musicEnabled { Task { await appleMusic.play() } }
        case .generated:
            appleMusic.pause()
            if let lastSpec { play(lastSpec, volume: targetVolume) }
        }
    }

    private func applyReverb() {
        reverb.loadFactoryPreset(playbackStyle.reverbPreset)
        reverb.wetDryMix = playbackStyle.reverbMix
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// After the engine has stopped itself: rebuild the hardware-facing connection for the new
    /// output format and restart. Source nodes keep their synth state, so playback resumes mid-song.
    private func recover(reason: String) {
        guard current != nil, !engine.isRunning else { return }
        print("AudioDirector: restarting engine (\(reason))")
        engine.connect(reverb, to: engine.mainMixerNode, format: nil)
        engine.prepare()
        startEngineIfNeeded()
    }

    private var format: AVAudioFormat {
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        return AVAudioFormat(standardFormatWithSampleRate: rate > 0 ? rate : 48_000, channels: 2)!
    }

    private func startEngineIfNeeded() {
        guard !engine.isRunning else { return }
        #if os(tvOS)
        // Long-form audio: the system treats us like a music app, which is what AirPlay 2 /
        // HomePod routing expects. (Can't be combined with mixing, which tvOS doesn't need:
        // only the foreground app plays.)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try? session.setActive(true)
        #elseif os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        #endif
        do { try engine.start() } catch { print("AudioDirector: engine failed to start: \(error)") }
    }

    /// Crossfade to the music for `spec`. If that tune is already playing, only the volume changes.
    /// `title` is shown in Now Playing (Control Center / the TV's audio card).
    func play(_ spec: SceneManifest.AudioSpec, volume: Float = 1, title: String? = nil) {
        lastSpec = spec
        targetVolume = volume
        if let title { nowPlayingTitle = title }
        if musicSource == .appleMusic {
            if musicEnabled { Task { await appleMusic.play() } }
            return
        }
        startEngineIfNeeded()
        publishNowPlaying()
        let level = musicEnabled ? volume : 0
        if spec.music == currentPlaylist, let current {
            current.ramp(to: level, over: 1.5)
            return
        }
        #if DEBUG
        NSLog("AudioDirector: starting playlist %@", spec.music.joined(separator: ","))
        #endif
        current?.fadeOutAndDetach(over: 2.5)
        let next = MusicTrack(playlist: spec.music, rate: playbackStyle.rate, format: format, engine: engine, bus: musicBus)
        next.ramp(to: level, over: 3)
        current = next
        currentPlaylist = spec.music
    }

    /// Next song in the shuffle; the scene doesn't change.
    func nextSong() {
        if musicSource == .appleMusic {
            Task { await appleMusic.skip() }
        } else {
            current?.synth.skipToNext()
        }
        if !musicEnabled { musicEnabled = true }
    }

    /// Plays one of our carols right now, switching back from Apple Music if needed. The shuffle
    /// carries on from it afterwards.
    func playSong(named name: String) {
        if musicSource != .generated { musicSource = .generated }
        if !musicEnabled { musicEnabled = true }
        if current == nil { play(lastSpec ?? SceneManifest.AudioSpec(music: ["christmas"]), volume: targetVolume) }
        current?.synth.play(tuneNamed: name)
    }

    /// The carol playing now (nil while Apple Music is the source). Not observed: poll it.
    var playingSongName: String? {
        musicSource == .generated ? current?.synth.playingTuneName : nil
    }

    /// Updates the Now Playing title without touching playback.
    func setNowPlayingTitle(_ title: String) {
        nowPlayingTitle = title
        publishNowPlaying()
    }

    func stop() {
        current?.fadeOutAndDetach(over: 1.5)
        current = nil
        currentPlaylist = nil
        lastSpec = nil
        appleMusic.pause()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// Toggle generated music. The Siri Remote's Play/Pause can arrive both as a SwiftUI command
    /// and as a remote command, so a second toggle within half a second is ignored.
    func toggleMusic() {
        guard Date().timeIntervalSince(lastToggle) > 0.5 else { return }
        lastToggle = Date()
        musicEnabled.toggle()
    }

    // MARK: Now Playing

    /// Long-form audio apps are expected to publish Now Playing info: it's what puts the app on
    /// the Control Center audio card, where the user picks HomePod / AirPlay speakers for it.
    private func publishNowPlaying() {
        guard musicSource == .generated else { return }  // Apple Music's player publishes its own
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: nowPlayingTitle ?? AppInfo.name,
            MPMediaItemPropertyArtist: AppInfo.name,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: musicEnabled ? 1.0 : 0.0,
        ]
    }

    /// Play/pause from the remote, Control Center or headphones toggles the generated music.
    private func registerRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        // Remote commands arrive on the main thread.
        commands.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.musicEnabled = true }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.musicEnabled = false }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.toggleMusic() }
            return .success
        }
    }
}

/// One synth voice graph feeding the music bus, with a timed volume ramp.
private final class MusicTrack {
    private let node: AVAudioSourceNode
    let synth: MusicSynth
    private weak var engine: AVAudioEngine?
    private var timer: Timer?

    init(playlist: [String], rate: Double, format: AVAudioFormat, engine: AVAudioEngine, bus: AVAudioMixerNode) {
        self.engine = engine
        let synth = MusicSynth(tunes: Tune.playlist(playlist), sampleRate: format.sampleRate, rate: rate)
        self.synth = synth
        node = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard buffers.count >= 2,
                  let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            synth.render(left: l, right: r, frames: Int(frameCount))
            return noErr
        }
        node.volume = 0
        engine.attach(node)
        engine.connect(node, to: bus, fromBus: 0, toBus: bus.nextAvailableInputBus, format: format)
    }

    func ramp(to target: Float, over seconds: Double, completion: (() -> Void)? = nil) {
        timer?.invalidate()
        let start = node.volume
        let began = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [node] timer in
            let u = Float(min(Date().timeIntervalSince(began) / max(seconds, 0.01), 1))
            node.volume = start + (target - start) * u * u * (3 - 2 * u)
            if u >= 1 {
                timer.invalidate()
                completion?()
            }
        }
    }

    func fadeOutAndDetach(over seconds: Double) {
        ramp(to: 0, over: seconds) { [self] in
            engine?.detach(node)
        }
    }
}
