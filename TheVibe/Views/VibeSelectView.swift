import SpriteKit
import SwiftUI

/// Boot screen: a horizontal gallery of vibes. The selected (focused / hovered / centered)
/// card plays its cover scene live and previews its soundscape quietly. The row opens with an
/// "All Scenes" card; each vibe after it gets a random cover scene every time the gallery appears.
struct VibeSelectView: View {
    @Environment(Catalog.self) private var catalog
    @Environment(AudioDirector.self) private var audio
    let onOpen: (Vibe) -> Void

    @State private var selectedID: Vibe.ID?
    @State private var showSettings = false
    /// The one card that animates: set once focus has settled on it, so swiping across the row
    /// doesn't build and tear down a live scene for every card passed.
    @State private var liveID: Vibe.ID?
    /// Width of the card row's scroll view, so the cards can be centered when they fit.
    @State private var rowWidth: CGFloat = 0
    @FocusState private var focusedID: Vibe.ID?
    /// The cards in this visit's order: All Scenes, then the shuffled vibes.
    @State private var deck: [Vibe] = []

    /// Focus/selection value for the Settings card at the end of the row.
    private static let settingsID = "__settings"
    /// The All Scenes card.
    private static let allID = "__all"
    private var settingsSelected: Bool { selectedID == Self.settingsID }
    /// The selected vibe; nil while the Settings card is selected.
    private var selected: Vibe? {
        settingsSelected ? nil : deck.first { $0.id == selectedID } ?? deck.first
    }
    /// The last vibe selected, so the backdrop stays put while the Settings card is focused.
    @State private var backdropID: Vibe.ID?
    private var backdropVibe: Vibe? { deck.first { $0.id == backdropID } ?? selected }

    var body: some View {
        // Title top left, settings top right, cards across the middle. Content stays inside the
        // safe area (Mac title bar, TV overscan); only the backdrop runs edge to edge.
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                header
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.margin)
            .padding(.top, Metrics.bottomPadding * 0.6)

            Spacer(minLength: Metrics.headerSpacing)
            gallery
            Spacer(minLength: Metrics.headerSpacing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Backdrop(vibe: backdropVibe).ignoresSafeArea() }
        #if os(tvOS)
        // Full screen on tvOS; Menu closes it.
        .fullScreenCover(isPresented: $showSettings) {
            SettingsView(onClose: { showSettings = false })
                .background(Color.black.ignoresSafeArea())
        }
        #else
        .sheet(isPresented: $showSettings) {
            SettingsView(onClose: { showSettings = false })
        }
        #endif
        .onAppear {
            if deck.isEmpty { deck = makeDeck() }
            if selectedID == nil { selectedID = deck.first?.id }
            focusedID = selectedID
        }
        .task(id: selectedID) {
            // Debounce so scrolling past cards doesn't thrash the live preview or the audio.
            liveID = nil
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            liveID = selectedID
            // The Settings card keeps whatever is already playing and showing.
            guard let selected else { return }
            backdropID = selected.id
            if let scene = selected.scenes.first {
                audio.play(scene.manifest.audio, volume: 0.45, title: selected.title)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppInfo.name.lowercased())
                .font(.system(size: Metrics.brandSize, weight: .light, design: .serif))
                .italic()
                .foregroundStyle(.white.opacity(0.6))
            Text(settingsSelected ? "Settings" : selected?.title ?? "")
                .font(.system(size: Metrics.titleSize, weight: .semibold, design: .serif))
            Text(settingsSelected ? "Music, playback and song sources" : selected?.tagline ?? "")
                .font(.system(size: Metrics.taglineSize))
                .foregroundStyle(.white.opacity(0.75))
        }
        .foregroundStyle(.white)
        .animation(.easeInOut(duration: 0.3), value: selectedID)
    }

    /// Phone / iPad: one scrolling row. TV / Mac: a grid that fits on screen, so nothing scrolls
    /// (and nothing jumps) as focus moves.
    private var gallery: some View {
        #if os(iOS)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Metrics.cardSpacing) { cards }
                .padding(.horizontal, Metrics.margin)
                .padding(.vertical, 30)
                // Centered while they fit; scrolls from the leading edge once they don't.
                .frame(minWidth: rowWidth)
                .scrollTargetLayout()
        }
        .scrollClipDisabled()
        // Only as tall as the cards (a horizontal ScrollView is otherwise greedy vertically).
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        // On touch, the card scrolled to the center is the selection.
        .scrollPosition(id: $selectedID, anchor: .center)
        #else
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Metrics.cardWidth), spacing: Metrics.cardSpacing),
                                 count: Metrics.gridColumns),
                  spacing: Metrics.cardSpacing) { cards }
            .padding(.horizontal, Metrics.margin)
            .frame(maxWidth: .infinity)
            .onChange(of: focusedID) { _, id in if let id { selectedID = id } }
            #if os(macOS)
            .onMoveCommand { direction in
                let ids = deck.map(\.id) + [Self.settingsID]
                guard let i = ids.firstIndex(where: { $0 == selectedID }) else { return }
                let step = switch direction {
                case .left: -1
                case .right: 1
                case .up: -Metrics.gridColumns
                case .down: Metrics.gridColumns
                @unknown default: 0
                }
                selectedID = ids[min(max(i + step, 0), ids.count - 1)]
                focusedID = selectedID
            }
            .onKeyPress(.return) {
                if settingsSelected { showSettings = true } else if let selected { open(selected) }
                return .handled
            }
            #endif
        #endif
    }

    @ViewBuilder private var cards: some View {
        ForEach(deck) { vibe in
            Button {
                #if os(iOS)
                // Touch: first tap selects (previews), second opens.
                if selectedID == vibe.id { open(vibe) } else { selectedID = vibe.id }
                #else
                // Focus (tvOS) or hover (Mac) already selected it: a click opens.
                selectedID = vibe.id
                open(vibe)
                #endif
            } label: {
                if vibe.id == Self.allID {
                    AllScenesCard(vibe: vibe, covers: deck.dropFirst().compactMap(\.scenes.first),
                                  isSelected: vibe.id == selectedID)
                } else {
                    VibeCard(vibe: vibe, isSelected: vibe.id == selectedID,
                             isLive: vibe.id == liveID, isPaused: showSettings)
                }
            }
            #if os(tvOS)
            .buttonStyle(.card)
            #else
            .buttonStyle(.plain)
            .onHover { if $0 { selectedID = vibe.id } }
            #endif
            .focused($focusedID, equals: vibe.id)
            .id(vibe.id)
        }
        Button { showSettings = true } label: {
            SettingsCard(isSelected: settingsSelected)
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        .onHover { if $0 { selectedID = Self.settingsID } }
        #endif
        .focused($focusedID, equals: Self.settingsID)
        .id(Self.settingsID)
    }

    private func open(_ vibe: Vibe) {
        guard vibe.isAvailable else { return }
        if vibe.id == Self.allID {
            // A fresh order (so a random first scene) every time it's opened.
            onOpen(Vibe(id: vibe.id, title: vibe.title, tagline: vibe.tagline, symbol: vibe.symbol, tint: vibe.tint,
                        scenes: vibe.scenes.shuffled()))
        } else {
            onOpen(vibe)
        }
    }

    /// All Scenes first, then the vibes in catalog order, each starting from a random scene (its
    /// card's cover; the rest follow in their usual order).
    private func makeDeck() -> [Vibe] {
        let vibes = catalog.vibes.filter(\.isAvailable).map { v in
            let k = Int.random(in: 0..<v.scenes.count)
            return Vibe(id: v.id, title: v.title, tagline: v.tagline, symbol: v.symbol, tint: v.tint,
                        scenes: Array(v.scenes[k...] + v.scenes[..<k]))
        }
        let all = Vibe(id: Self.allID, title: "All Scenes", tagline: "Every scene, one after another",
                       symbol: "arrow.triangle.2.circlepath", tint: [0.55, 0.45, 0.35],
                       scenes: catalog.vibes.flatMap(\.scenes).shuffled())
        return [all] + vibes
    }
}

private struct Backdrop: View {
    let vibe: Vibe?

    var body: some View {
        ZStack {
            Color.black
            if let scene = vibe?.scenes.first {
                // Fill and clip to whatever size we're given; never grow the layout (a bare
                // aspect-fill image is wider than the window and pushed the gallery off-screen).
                Color.clear
                    .overlay {
                        ThumbnailImage(url: scene.url(scene.manifest.thumbnail))
                            .blur(radius: 40)
                    }
                    .clipped()
                    .opacity(0.55)
                    .id(scene.id)
                    .transition(.opacity)
            } else if let vibe {
                RadialGradient(colors: [vibe.color.opacity(0.35), .black], center: .center, startRadius: 0, endRadius: 900)
                    .transition(.opacity)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
        }
        .animation(.easeInOut(duration: 0.8), value: vibe?.id)
    }
}

struct VibeCard: View {
    let vibe: Vibe
    /// Focused / hovered: highlighted.
    let isSelected: Bool
    /// Showing its live animated scene (only ever one card, after focus settles).
    let isLive: Bool
    /// Freeze the live scene, e.g. while Settings covers the gallery.
    var isPaused = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let scene = vibe.scenes.first {
                ThumbnailImage(url: scene.url(scene.manifest.thumbnail))
                if isLive {
                    LiveScenePreview(scene: scene, isPaused: isPaused)
                        .transition(.opacity.animation(.easeIn(duration: 0.6)))
                }
            } else {
                LinearGradient(colors: [vibe.color.opacity(0.55), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: vibe.symbol)
                    .font(.system(size: Metrics.cardHeight * 0.28))
                    .foregroundStyle(.white.opacity(0.35))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 2) {
                Text(vibe.title).font(.system(size: Metrics.cardTitleSize, weight: .semibold))
                if !vibe.isAvailable {
                    Text("Coming soon").font(.system(size: Metrics.cardTitleSize * 0.7)).opacity(0.6)
                } else {
                    Text("\(vibe.scenes.count) scenes").font(.system(size: Metrics.cardTitleSize * 0.7)).opacity(0.6)
                }
            }
            .foregroundStyle(.white)
            .padding(Metrics.cardTitleSize * 0.8)
        }
        .frame(width: Metrics.cardWidth, height: Metrics.cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous))
        #if !os(tvOS)
        .overlay(RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
            .strokeBorder(.white.opacity(isSelected ? 0.8 : 0), lineWidth: 2))
        .scaleEffect(isSelected ? 1.06 : 1)
        .shadow(color: .black.opacity(isSelected ? 0.6 : 0.3), radius: isSelected ? 24 : 8, y: 10)
        .animation(.spring(duration: 0.35), value: isSelected)
        #endif
    }
}

/// First card in the row: every scene in turn. Still thumbnails of four vibes, tiled 2×2, under
/// a cycle symbol; never animated.
private struct AllScenesCard: View {
    let vibe: Vibe
    let covers: [VibeScene]
    let isSelected: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            let tiles = Array(covers.prefix(4))
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<2, id: \.self) { col in
                            let i = row * 2 + col
                            Color.clear
                                .overlay {
                                    if let scene = tiles[safe: i] { ThumbnailImage(url: scene.url(scene.manifest.thumbnail)) }
                                }
                                .clipped()
                        }
                    }
                }
            }
            Color.black.opacity(0.25)
            Image(systemName: vibe.symbol)
                .font(.system(size: Metrics.cardHeight * 0.26, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .shadow(color: .black.opacity(0.6), radius: 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 2) {
                Text(vibe.title).font(.system(size: Metrics.cardTitleSize, weight: .semibold))
                Text("\(vibe.scenes.count) scenes").font(.system(size: Metrics.cardTitleSize * 0.7)).opacity(0.6)
            }
            .foregroundStyle(.white)
            .padding(Metrics.cardTitleSize * 0.8)
        }
        .frame(width: Metrics.cardWidth, height: Metrics.cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous))
        #if !os(tvOS)
        .overlay(RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
            .strokeBorder(.white.opacity(isSelected ? 0.8 : 0), lineWidth: 2))
        .scaleEffect(isSelected ? 1.06 : 1)
        .shadow(color: .black.opacity(isSelected ? 0.6 : 0.3), radius: isSelected ? 24 : 8, y: 10)
        .animation(.spring(duration: 0.35), value: isSelected)
        #endif
    }
}

/// Last card in the row: opens Settings.
private struct SettingsCard: View {
    let isSelected: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(white: 0.22), Color(white: 0.06)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "gearshape.fill")
                .font(.system(size: Metrics.cardHeight * 0.3))
                .foregroundStyle(.white.opacity(0.35))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings").font(.system(size: Metrics.cardTitleSize, weight: .semibold))
                Text("Music & sources").font(.system(size: Metrics.cardTitleSize * 0.7)).opacity(0.6)
            }
            .foregroundStyle(.white)
            .padding(Metrics.cardTitleSize * 0.8)
        }
        .frame(width: Metrics.cardWidth, height: Metrics.cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous))
        #if !os(tvOS)
        .overlay(RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
            .strokeBorder(.white.opacity(isSelected ? 0.8 : 0), lineWidth: 2))
        .scaleEffect(isSelected ? 1.06 : 1)
        .shadow(color: .black.opacity(isSelected ? 0.6 : 0.3), radius: isSelected ? 24 : 8, y: 10)
        .animation(.spring(duration: 0.35), value: isSelected)
        #endif
    }
}

/// Live, low-cost render of a scene inside a card.
private struct LiveScenePreview: View {
    @State private var ambient: AmbientScene
    let isPaused: Bool

    init(scene: VibeScene, isPaused: Bool) {
        _ambient = State(initialValue: AmbientScene(scene: scene, size: CGSize(width: Metrics.cardWidth, height: Metrics.cardHeight)))
        self.isPaused = isPaused
    }

    var body: some View {
        AmbientSceneView(scene: ambient, transition: nil, preferredFramesPerSecond: 30, isPaused: isPaused)
    }
}

/// Cached, decoded thumbnail.
struct ThumbnailImage: View {
    let url: URL
    @MainActor private static var cache: [URL: CGImage] = [:]

    var body: some View {
        if let image = Self.load(url) {
            Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
        } else {
            Color.black
        }
    }

    @MainActor private static func load(_ url: URL) -> CGImage? {
        if let cached = cache[url] { return cached }
        let image = Textures.image(at: url)
        cache[url] = image
        return image
    }
}

extension Vibe {
    var color: Color { Color(red: tint[safe: 0] ?? 0.5, green: tint[safe: 1] ?? 0.5, blue: tint[safe: 2] ?? 0.5) }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
