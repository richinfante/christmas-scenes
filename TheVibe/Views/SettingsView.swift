import MusicKit
import SwiftUI
import VibeAudio

/// Music options, where every song comes from, and credits. Opened from the gear on the gallery
/// (all platforms) and as the app's Settings window on the Mac (⌘,).
///
/// Choices are plain rows with a checkmark rather than Pickers: on tvOS a Picker in a Form pushes
/// a separate page, which came up blank inside the sheet.
struct SettingsView: View {
    @Environment(AudioDirector.self) private var audio
    @Environment(AppleMusic.self) private var appleMusic
    /// Set when shown as a sheet, to give it a Done button (tvOS uses the Menu button instead).
    var onClose: (() -> Void)?
    /// The carol playing now, polled so the speaker marker follows the shuffle.
    @State private var playingSong: String?

    var body: some View {
        @Bindable var audio = audio
        NavigationStack {
            Form {
                Section {
                    ChoiceRow(title: "\(AppInfo.name) music", detail: "Public-domain carols, played live",
                              isSelected: audio.musicSource == .generated) { audio.musicSource = .generated }
                    ChoiceRow(title: "Apple Music", detail: "A playlist from Apple Music or your library",
                              isSelected: audio.musicSource == .appleMusic) { audio.musicSource = .appleMusic }
                    Toggle("Play music", isOn: $audio.musicEnabled)
                } header: {
                    Text("Music")
                } footer: {
                    Text("Songs play in random order. Press down on the remote (or ↓) to skip.")
                }

                if audio.musicSource == .generated {
                    Section("Playback") {
                        ForEach(PlaybackStyle.allCases) { style in
                            ChoiceRow(title: style.title, detail: style.detail,
                                      isSelected: audio.playbackStyle == style) { audio.playbackStyle = style }
                        }
                    }
                } else {
                    AppleMusicSection()
                }

                Section {
                    // One row per song (a wrapper view around the ForEach would make them a single row).
                    ForEach(Carols.credits) { credit in
                        CreditRow(credit: credit, isPlaying: credit.tuneName == playingSong) {
                            audio.playSong(named: credit.tuneName)
                            playingSong = credit.tuneName
                        }
                    }
                } header: {
                    Text("Song sources")
                } footer: {
                    Text("Select a song to play it now. Every melody was transcribed for this app, note by note, from a hymnal, carol book or songbook printed before 1926. The melodies and our transcriptions are in the public domain.")
                }

                Section {
                    #if os(tvOS)
                    // tvOS scrolls by focus: rows that can't take focus are never scrolled to.
                    Button {} label: { RowText(title: "Version", detail: Self.version) }
                    Button {} label: { RowText(title: "Credits", detail: Self.credits) }
                    Button {} label: { VerseText() }
                    #else
                    LabeledContent("Version", value: Self.version)
                    Text(Self.credits).foregroundStyle(.secondary)
                    #endif
                } header: {
                    Text("About")
                } footer: {
                    #if !os(tvOS)
                    VerseText()
                        .padding(.top, 12)
                    #endif
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Settings")
            .task {
                while !Task.isCancelled {
                    playingSong = audio.playingSongName
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            #if os(tvOS)
            .onExitCommand { onClose?() }
            #else
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: onClose)
                    }
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 640)
        #endif
    }

    private static let credits = "Scenes created with Midjourney. Music is synthesized live on this device."

    private static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short) (\(build))"
    }
}

/// Access, subscription state, and the playlist list when Apple Music is the source.
private struct AppleMusicSection: View {
    @Environment(AppleMusic.self) private var appleMusic

    var body: some View {
        Section {
            switch appleMusic.authorization {
            case .authorized:
                if appleMusic.isLoading && appleMusic.featured.isEmpty && appleMusic.library.isEmpty {
                    HStack { ProgressView(); Text("Loading playlists…").foregroundStyle(.secondary) }
                }
                if let error = appleMusic.errorMessage {
                    Text(error).foregroundStyle(.secondary)
                }
                if !appleMusic.canPlayCatalog && !appleMusic.isLoading {
                    Text("Apple Music's playlists need an Apple Music subscription. Playlists of your own purchased music still work.")
                        .foregroundStyle(.secondary)
                }
            case .denied, .restricted:
                Text("Apple Music access is off. Turn it on in Settings → Privacy → Media & Apple Music.")
                    .foregroundStyle(.secondary)
            default:
                Button("Allow Apple Music access") {
                    Task { await appleMusic.requestAccess() }
                }
            }
        } header: {
            Text("Apple Music")
        }
        .task {
            if appleMusic.isAuthorized && appleMusic.featured.isEmpty && appleMusic.library.isEmpty {
                await appleMusic.refresh()
            }
        }

        if !appleMusic.featured.isEmpty {
            Section("Christmas playlists") {
                ForEach(appleMusic.featured) { playlistRow($0) }
            }
        }
        if !appleMusic.library.isEmpty {
            Section("Your playlists") {
                ForEach(appleMusic.library) { playlistRow($0) }
            }
        }
    }

    private func playlistRow(_ choice: AppleMusic.Choice) -> some View {
        ChoiceRow(title: choice.name, detail: choice.curator, isSelected: appleMusic.selected?.id == choice.id) {
            appleMusic.selected = choice
        }
    }
}

/// Luke 2:11 (King James Version, public domain).
private struct VerseText: View {
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        VStack(spacing: 6) {
            Text("“For unto you is born this day in the city of David a Saviour, which is Christ the Lord.”")
                .font(.system(.body, design: .serif))
                .italic()
            Text("Luke 2:11")
                .font(.caption)
                .opacity(0.7)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        #if os(tvOS)
        .foregroundStyle(isFocused ? Color.black : Color.secondary)
        .padding(.vertical, 8)
        #else
        .foregroundStyle(.secondary)
        #endif
    }
}

/// A selectable row with a checkmark; works the same on every platform, including tvOS focus.
private struct ChoiceRow: View {
    let title: String
    var detail: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RowText(title: title, detail: detail, isSelected: isSelected)
                .contentShape(Rectangle())
        }
        #if !os(tvOS)
        .buttonStyle(.plain)
        #endif
    }
}

/// Title, optional detail line, optional checkmark. On tvOS a focused row gets a white platter,
/// so the text switches to dark while focused (it has explicit colors, which the system won't
/// invert for us).
private struct RowText: View {
    let title: String
    var detail: String?
    var isSelected = false
    /// Shown instead of the checkmark, e.g. a speaker for the song playing now.
    var symbol: String?
    @Environment(\.isFocused) private var isFocused

    private var onPlatter: Bool {
        #if os(tvOS)
        isFocused
        #else
        false
        #endif
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(onPlatter ? Color.black : Color.primary)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(onPlatter ? Color.black.opacity(0.65) : Color.secondary)
                }
            }
            Spacer()
            if isSelected || symbol != nil {
                Image(systemName: symbol ?? "checkmark")
                    .foregroundStyle(onPlatter ? Color.black : Color.accentColor)
            }
        }
    }
}

private struct CreditRow: View {
    let credit: SongCredit
    let isPlaying: Bool
    let play: () -> Void

    var body: some View {
        #if os(tvOS)
        Button(action: play) { label }
        #else
        VStack(alignment: .leading, spacing: 4) {
            Button(action: play) { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
            if let url = URL(string: credit.scanURL), !credit.scanURL.isEmpty {
                Link("View the page scan", destination: url)
                    .font(.caption)
            }
        }
        .padding(.vertical, 2)
        #endif
    }

    private var label: some View {
        RowText(title: credit.title, detail: credit.source, symbol: isPlaying ? "speaker.wave.2.fill" : nil)
    }
}
