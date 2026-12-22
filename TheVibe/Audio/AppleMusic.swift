import Foundation
import MusicKit
import Observation

/// Optional Apple Music playback: the user picks one of Apple Music's Christmas playlists or a
/// playlist from their own library, and it plays (shuffled, repeating) instead of our generated
/// music. Requires the MusicKit service enabled for the bundle ID in the developer portal, and an
/// Apple Music subscription for catalog playlists.
@MainActor
@Observable
final class AppleMusic {
    struct Choice: Codable, Hashable, Identifiable {
        let id: String
        let name: String
        let curator: String?
        let isLibrary: Bool
    }

    var authorization: MusicAuthorization.Status = MusicAuthorization.currentStatus
    var canPlayCatalog = false
    var featured: [Choice] = []
    var library: [Choice] = []
    var isLoading = false
    var errorMessage: String?

    /// Saved between launches.
    var selected: Choice? = AppleMusic.loadSelection() {
        didSet {
            guard selected != oldValue else { return }
            if let data = try? JSONEncoder().encode(selected) { UserDefaults.standard.set(data, forKey: "appleMusicPlaylist") }
            onSelectionChange?()
        }
    }
    @ObservationIgnored var onSelectionChange: (() -> Void)?

    @ObservationIgnored private var loaded: [String: Playlist] = [:]
    @ObservationIgnored private var queuedID: String?
    private var player: ApplicationMusicPlayer { .shared }

    var isAuthorized: Bool { authorization == .authorized }

    private static func loadSelection() -> Choice? {
        guard let data = UserDefaults.standard.data(forKey: "appleMusicPlaylist") else { return nil }
        return try? JSONDecoder().decode(Choice.self, from: data)
    }

    // MARK: Access and playlists

    func requestAccess() async {
        authorization = await MusicAuthorization.request()
        if isAuthorized { await refresh() }
    }

    /// Loads Apple Music's Christmas playlists and the user's library playlists.
    func refresh() async {
        guard isAuthorized, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        for await subscription in MusicSubscription.subscriptionUpdates {
            canPlayCatalog = subscription.canPlayCatalogContent
            break
        }
        do {
            var search = MusicCatalogSearchRequest(term: "Christmas", types: [Playlist.self])
            search.limit = 25
            let found = try await search.response().playlists
            // Apple Music's own editorial playlists first, then the rest.
            let sorted = found.sorted { ($0.curatorName == "Apple Music" ? 0 : 1) < ($1.curatorName == "Apple Music" ? 0 : 1) }
            featured = sorted.map { remember($0, isLibrary: false) }
        } catch {
            errorMessage = "Couldn't load Apple Music playlists (\(error.localizedDescription))."
        }
        do {
            var request = MusicLibraryRequest<Playlist>()
            request.sort(by: \.name, ascending: true)
            library = try await request.response().items.map { remember($0, isLibrary: true) }
        } catch {
            library = []
        }
    }

    private func remember(_ playlist: Playlist, isLibrary: Bool) -> Choice {
        loaded[playlist.id.rawValue] = playlist
        return Choice(id: playlist.id.rawValue, name: playlist.name, curator: playlist.curatorName, isLibrary: isLibrary)
    }

    /// The selected playlist as a MusicKit item, fetching it if it was chosen in a previous launch.
    private func playlist(for choice: Choice) async throws -> Playlist? {
        if let p = loaded[choice.id] { return p }
        let id = MusicItemID(choice.id)
        if choice.isLibrary {
            var request = MusicLibraryRequest<Playlist>()
            request.filter(matching: \.id, equalTo: id)
            return try await request.response().items.first
        }
        return try await MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: id).response().items.first
    }

    // MARK: Playback

    /// Starts (or resumes) the selected playlist. Keeps going if it's already playing.
    func play() async {
        guard isAuthorized, let choice = selected else { return }
        do {
            if queuedID != choice.id {
                guard let playlist = try await playlist(for: choice) else {
                    errorMessage = "That playlist isn't available any more."
                    return
                }
                player.queue = [playlist]
                player.state.shuffleMode = .songs
                player.state.repeatMode = .all
                queuedID = choice.id
            } else if player.state.playbackStatus == .playing {
                return
            }
            try await player.play()
        } catch {
            errorMessage = "Couldn't play from Apple Music (\(error.localizedDescription))."
        }
    }

    func pause() {
        player.pause()
    }

    func skip() async {
        try? await player.skipToNextEntry()
    }
}
