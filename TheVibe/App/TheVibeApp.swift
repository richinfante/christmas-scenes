import SwiftUI

@main
struct TheVibeApp: App {
    @State private var catalog = Catalog.load()
    @State private var appleMusic: AppleMusic
    @State private var audio: AudioDirector

    init() {
        let appleMusic = AppleMusic()
        _appleMusic = State(initialValue: appleMusic)
        _audio = State(initialValue: AudioDirector(appleMusic: appleMusic))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(catalog)
                .environment(audio)
                .environment(appleMusic)
                .preferredColorScheme(.dark)
        }
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1600, height: 900)
        // Always open a window at launch, even if the last session ended with it closed.
        .restorationBehavior(.disabled)
        #endif

        #if os(macOS)
        Settings {
            SettingsView()
                .environment(audio)
                .environment(appleMusic)
        }
        #endif
    }
}

struct RootView: View {
    @Environment(Catalog.self) private var catalog
    #if DEBUG && os(macOS)
    @Environment(AudioDirector.self) private var audio
    @Environment(AppleMusic.self) private var appleMusic
    #endif
    @State private var playing: Vibe?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if SnapshotMode.isActive {
                // Offscreen rendering only: no gallery, no audio.
            } else if let vibe = playing {
                VibePlayerView(vibe: vibe) { playing = nil }
                    .transition(.opacity)
            } else {
                VibeSelectView { playing = $0 }
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.7), value: playing?.id)
        .task {
            #if DEBUG && os(macOS)
            await SnapshotRenderer.runIfRequested(catalog: catalog)
            await SnapshotRenderer.renderIconFramesIfRequested(catalog: catalog)
            await SnapshotRenderer.recordIfRequested(catalog: catalog)
            await SnapshotRenderer.renderLayoutIfRequested(catalog: catalog, audio: audio, appleMusic: appleMusic)
            #endif
            // Debug hook so the PoC can be driven/screenshotted without input: THEVIBE_OPEN=<vibe id>
            if let id = ProcessInfo.processInfo.environment["THEVIBE_OPEN"] {
                playing = catalog.vibes.first { $0.id == id }
            }
        }
    }
}

/// Per-platform sizing. tvOS renders at 1920x1080 points; desktop/phone scale down.
enum Metrics {
    #if os(tvOS)
    static let cardWidth: CGFloat = 400, cardHeight: CGFloat = 225  // a 3-across grid, two rows
    static let margin: CGFloat = 90, bottomPadding: CGFloat = 70, cardSpacing: CGFloat = 48
    static let brandSize: CGFloat = 34, titleSize: CGFloat = 76, taglineSize: CGFloat = 30, cardTitleSize: CGFloat = 26
    static let cornerRadius: CGFloat = 14, headerSpacing: CGFloat = 24
    #elseif os(macOS)
    static let cardWidth: CGFloat = 330, cardHeight: CGFloat = 186  // a 3-across grid, two rows
    static let margin: CGFloat = 64, bottomPadding: CGFloat = 48, cardSpacing: CGFloat = 32
    static let brandSize: CGFloat = 24, titleSize: CGFloat = 54, taglineSize: CGFloat = 20, cardTitleSize: CGFloat = 18
    static let cornerRadius: CGFloat = 16, headerSpacing: CGFloat = 16
    #else
    static let cardWidth: CGFloat = 280, cardHeight: CGFloat = 158
    static let margin: CGFloat = 24, bottomPadding: CGFloat = 32, cardSpacing: CGFloat = 18
    static let brandSize: CGFloat = 18, titleSize: CGFloat = 38, taglineSize: CGFloat = 16, cardTitleSize: CGFloat = 15
    static let cornerRadius: CGFloat = 14, headerSpacing: CGFloat = 12
    #endif
    /// Cards per row in the TV / Mac grid (the phone/iPad gallery is one scrolling row).
    static let gridColumns = 3
}

/// User-facing name, from the bundle (PRODUCT_NAME / CFBundleDisplayName in project.yml), so a
/// rebrand only touches the build settings. Internal names (TheVibe, THEVIBE_*) are code names.
enum AppInfo {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
        ?? "Christmas Scenes"
}

enum SnapshotMode {
    #if DEBUG && os(macOS)
    static let isActive = ProcessInfo.processInfo.environment["THEVIBE_SNAPSHOT"] != nil
        || ProcessInfo.processInfo.environment["THEVIBE_ICON"] != nil
        || ProcessInfo.processInfo.environment["THEVIBE_RECORD"] != nil
        || ProcessInfo.processInfo.environment["THEVIBE_LAYOUT"] != nil
    #else
    static let isActive = false
    #endif
}
