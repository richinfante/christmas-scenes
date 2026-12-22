import Foundation
import Observation

/// A scene's layer manifest (Resources/Scenes/<id>/scene.json). All coordinates are
/// normalized to the plate: 0...1, origin top-left. The format is platform-neutral so the
/// same scene packs can drive a web/Android/Roku renderer later.
struct SceneManifest: Codable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let plate: String
    let thumbnail: String
    /// How much larger the plate is than the composed frame; this is the Ken Burns travel room.
    let overscan: Double
    let layers: [Layer]
    let audio: AudioSpec

    struct Layer: Codable, Hashable {
        enum Kind: String, Codable { case lightFlicker, fire, snow, candles, twinkle }
        let kind: Kind
        var map: String?
        var mask: String?
        var color: [Double]?
        var intensity: Double?
        /// x, y, w, h
        var rect: [Double]?
        var baseY: Double?
        /// Fire: "front" = a sheet of shader fire over the front of the logs, drawn above the
        /// main (back) fire, without its glow or sparks.
        var style: String?
        /// Fire: how wide the fire itself is (normalized), when it's narrower than the opening,
        /// e.g. one log in a big firebox. Flame size and spread scale with this.
        var flameWidth: Double?
        /// Fire (front): how far down the logs' front face the front fire starts (normalized).
        var midY: Double?
        var density: Double?
        var wind: Double?
        /// Snow: depth planes to emit (0 = far, 1 = near; default [0, 0.5, 1]), the normalized
        /// spawn line and how far flakes fall, and extra drift during Ken Burns for near layers.
        var depths: [Double]?
        var top: Double?
        var bottom: Double?
        var parallax: Double?
        /// Snow: flake size multiplier (e.g. 0.5 when the snow is far beyond a window).
        var scale: Double?
        /// [x, y] or [x, y, r, g, b]
        var points: [[Double]]?
    }

    struct AudioSpec: Codable, Hashable {
        /// Playlist of tune names; "christmas" expands to every carol. A single string is accepted too.
        let music: [String]
        let ambience: [String]

        init(music: [String], ambience: [String] = []) {
            self.music = music
            self.ambience = ambience
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let one = try? c.decode(String.self, forKey: .music) {
                music = [one]
            } else {
                music = try c.decode([String].self, forKey: .music)
            }
            ambience = try c.decodeIfPresent([String].self, forKey: .ambience) ?? []
        }
    }
}

/// A manifest plus the bundle directory its assets live in.
struct VibeScene: Identifiable, Hashable {
    let manifest: SceneManifest
    let directory: URL
    var id: String { manifest.id }

    func url(_ name: String) -> URL { directory.appendingPathComponent(name) }
}

struct Vibe: Identifiable, Hashable {
    let id: String
    let title: String
    let tagline: String
    let symbol: String
    let tint: [Double]
    let scenes: [VibeScene]

    var isAvailable: Bool { !scenes.isEmpty }
}

@Observable
final class Catalog {
    let vibes: [Vibe]

    init(vibes: [Vibe]) { self.vibes = vibes }

    private struct VibeEntry: Decodable {
        let id, title, tagline, symbol: String
        let tint: [Double]
        let scenes: [String]
    }

    static func load(bundle: Bundle = .main) -> Catalog {
        guard let url = bundle.url(forResource: "vibes", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([VibeEntry].self, from: data) else {
            assertionFailure("vibes.json missing or invalid")
            return Catalog(vibes: [])
        }
        let vibes = entries.map { entry in
            Vibe(id: entry.id, title: entry.title, tagline: entry.tagline, symbol: entry.symbol, tint: entry.tint,
                 scenes: entry.scenes.compactMap { loadScene($0, bundle: bundle) })
        }
        return Catalog(vibes: vibes)
    }

    private static func loadScene(_ id: String, bundle: Bundle) -> VibeScene? {
        guard let url = bundle.url(forResource: "scene", withExtension: "json", subdirectory: "Scenes/\(id)") else {
            print("Catalog: no scene.json for \(id)")
            return nil
        }
        do {
            let manifest = try JSONDecoder().decode(SceneManifest.self, from: Data(contentsOf: url))
            return VibeScene(manifest: manifest, directory: url.deletingLastPathComponent())
        } catch {
            print("Catalog: bad scene.json for \(id): \(error)")
            return nil
        }
    }
}
