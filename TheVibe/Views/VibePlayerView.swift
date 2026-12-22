import SpriteKit
import SwiftUI

/// Full-screen vibe. Left/right (Siri Remote swipe, arrow keys, or a drag) changes scene;
/// Menu / Esc goes back; Play/Pause / space toggles generated music (ambience stays).
struct VibePlayerView: View {
    let vibe: Vibe
    let onClose: () -> Void

    @Environment(AudioDirector.self) private var audio
    @State private var index = 0
    @State private var ambient: AmbientScene
    @State private var chromeVisible = true
    @State private var chromeToken = 0
    /// Brief feedback shown with the chrome, e.g. after skipping a song.
    @State private var notice: String?
    @FocusState private var focused: Bool

    init(vibe: Vibe, onClose: @escaping () -> Void) {
        self.vibe = vibe
        self.onClose = onClose
        _ambient = State(initialValue: AmbientScene(scene: vibe.scenes[0]))
    }

    private var current: VibeScene { vibe.scenes[index] }

    var body: some View {
        AmbientSceneView(scene: ambient)
            .ignoresSafeArea()
            .overlay(alignment: .bottomLeading) { chrome }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            #if os(tvOS)
            .onMoveCommand { direction in
                switch direction {
                case .left: step(-1)
                case .right: step(1)
                case .down: nextSong()
                default: revealChrome()
                }
            }
            .onPlayPauseCommand { toggleMusic() }
            #endif
            #if os(tvOS) || os(macOS)
            .onExitCommand(perform: onClose)
            #endif
            #if os(macOS)
            .onKeyPress(.space) { toggleMusic(); return .handled }
            .onKeyPress(.downArrow) { nextSong(); return .handled }
            .onKeyPress(.leftArrow) { step(-1); return .handled }
            .onKeyPress(.rightArrow) { step(1); return .handled }
            #endif
            #if !os(tvOS)
            .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                if value.translation.width < -60 { step(1) } else if value.translation.width > 60 { step(-1) }
            })
            .onTapGesture { revealChrome() }
            #endif
            .onAppear {
                focused = true
                audio.play(current.manifest.audio, title: "\(vibe.title) · \(current.manifest.title)")
                revealChrome()
                IdleGuard.keepAwake(true)
            }
            .task(id: index) {
                // Ambient mode: move on to the next scene after a while. Restarts whenever the
                // scene changes, so a manual swipe gets a full interval too.
                try? await Task.sleep(for: .seconds(Self.autoAdvanceInterval))
                guard !Task.isCancelled else { return }
                step(1, keepMusic: true)
            }
            .onDisappear { IdleGuard.keepAwake(false) }
    }

    private var chrome: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(vibe.title.uppercased())
                    .font(.system(size: Metrics.taglineSize * 0.7, weight: .semibold))
                    .tracking(3)
                    .opacity(0.6)
                Text(current.manifest.title)
                    .font(.system(size: Metrics.titleSize * 0.8, weight: .semibold, design: .serif))
                Text(current.manifest.subtitle)
                    .font(.system(size: Metrics.taglineSize))
                    .opacity(0.75)
                HStack(spacing: 8) {
                    ForEach(vibe.scenes.indices, id: \.self) { i in
                        Capsule().frame(width: i == index ? 22 : 8, height: 8).opacity(i == index ? 0.9 : 0.35)
                    }
                }
                .padding(.top, 6)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 12) {
                if let notice {
                    Label(notice, systemImage: "forward.fill").font(.system(size: Metrics.taglineSize * 0.7))
                }
                if !audio.musicEnabled {
                    Label("Music off", systemImage: "speaker.slash").font(.system(size: Metrics.taglineSize * 0.7))
                }
                #if os(iOS)
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.title2).padding(12).background(.ultraThinMaterial, in: Circle())
                }
                Button(action: toggleMusic) {
                    Image(systemName: audio.musicEnabled ? "music.note" : "speaker.slash")
                        .font(.title2).padding(12).background(.ultraThinMaterial, in: Circle())
                }
                // Speaker picker (AirPlay / HomePod / Bluetooth).
                RoutePicker()
                    .frame(width: 50, height: 50)
                    .background(.ultraThinMaterial, in: Circle())
                #endif
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.6), radius: 12)
        .padding(Metrics.margin)
        .padding(.bottom, Metrics.bottomPadding * 0.5)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom).frame(height: 360)
        }
        .opacity(chromeVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.8), value: chromeVisible)
        .allowsHitTesting(chromeVisible)
    }

    /// Seconds before automatically moving to the next scene (10 min). Debug builds accept
    /// THEVIBE_AUTOSTEP=<seconds> to test it quickly.
    private static var autoAdvanceInterval: Double {
        #if DEBUG
        if let s = ProcessInfo.processInfo.environment["THEVIBE_AUTOSTEP"].flatMap(Double.init) { return s }
        #endif
        return 600
    }

    /// `keepMusic`: used by the auto-advance, which changes only the picture. The current song
    /// carries on even if the next scene would normally pick different music.
    private func step(_ delta: Int, keepMusic: Bool = false) {
        guard vibe.scenes.count > 1 else { revealChrome(); return }
        index = (index + delta + vibe.scenes.count) % vibe.scenes.count
        ambient = AmbientScene(scene: current, size: ambient.size)
        notice = nil
        let title = "\(vibe.title) · \(current.manifest.title)"
        if keepMusic {
            audio.setNowPlayingTitle(title)
        } else {
            audio.play(current.manifest.audio, title: title)
        }
        revealChrome()
    }

    private func nextSong() {
        audio.nextSong()
        notice = "Next song"
        revealChrome()
    }

    private func toggleMusic() {
        audio.toggleMusic()
        revealChrome()
    }

    /// Show titles briefly, then get out of the way. No UI stays on screen (burn-in).
    private func revealChrome() {
        chromeVisible = true
        chromeToken += 1
        let token = chromeToken
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if token == chromeToken {
                chromeVisible = false
                try? await Task.sleep(for: .seconds(1))  // after the fade
                if token == chromeToken { notice = nil }
            }
        }
    }
}

enum IdleGuard {
    #if os(macOS)
    private static var activity: NSObjectProtocol?
    #endif

    static func keepAwake(_ on: Bool) {
        #if os(macOS)
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Ambient scene playing")
        } else if !on, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
        #else
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }
}

#if os(iOS)
import AVKit

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .systemBlue
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif
