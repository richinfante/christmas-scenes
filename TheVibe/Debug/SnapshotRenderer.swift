#if DEBUG && os(macOS)
import AppKit
import SwiftUI
import ImageIO
import SpriteKit
import UniformTypeIdentifiers

/// Offscreen renders of every scene, for checking effects without screen-recording access:
///   THEVIBE_SNAPSHOT=/some/dir "Christmas Scenes.app/Contents/MacOS/Christmas Scenes"
/// Presents each scene in a real SKView (so particles simulate exactly as in the app) inside an
/// off-screen window, writes <scene>-<seconds>s.png at a few timestamps, then quits.
@MainActor
enum SnapshotRenderer {
    static func runIfRequested(catalog: Catalog) async {
        guard let dir = ProcessInfo.processInfo.environment["THEVIBE_SNAPSHOT"] else { return }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let size = CGSize(width: 1920, height: 1080)
        let window = NSWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = SKView(frame: CGRect(origin: .zero, size: size))
        window.contentView = view
        window.orderFrontRegardless()
        // Keep the app out of the way while it renders: hide its normal window.
        for other in NSApp.windows where other !== window { other.orderOut(nil) }

        for scene in catalog.vibes.flatMap(\.scenes) {
            let ambient = AmbientScene(scene: scene, size: size)
            view.presentScene(ambient)
            var elapsed = 0
            for t in [2, 6] {
                try? await Task.sleep(for: .seconds(t - elapsed))
                elapsed = t
                if let image = view.texture(from: ambient)?.cgImage() {
                    write(image, to: out.appendingPathComponent("\(scene.id)-\(t)s.png"))
                }
            }
        }
        print("snapshots written to \(out.path)")
        exit(0)
    }

    /// Frames of one scene for video: THEVIBE_RECORD=/some/dir [THEVIBE_RECORD_SCENE=cabin-greatroom]
    /// [THEVIBE_RECORD_SECONDS=10] [THEVIBE_RECORD_SPEED=0.25]. Writes frame-NNNNN.png at 1920x1080
    /// plus frames.txt, an ffmpeg concat list giving each frame's duration in scene time. Capturing
    /// a live SKView can't keep up with 30 fps, so the scene runs slowed (see AmbientScene.timeScale)
    /// while frames are taken. (SKRenderer would allow exact stepping, but doesn't draw emitters.)
    static func recordIfRequested(catalog: Catalog) async {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["THEVIBE_RECORD"] else { return }
        let id = env["THEVIBE_RECORD_SCENE"] ?? "cabin-greatroom"
        let seconds = env["THEVIBE_RECORD_SECONDS"].flatMap(Double.init) ?? 10
        let slow = env["THEVIBE_RECORD_SPEED"].flatMap(Double.init) ?? 0.25
        guard let scene = catalog.vibes.flatMap(\.scenes).first(where: { $0.id == id }) else { return }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let size = CGSize(width: 960, height: 540)  // 2x backing = 1920x1080 pixels
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = SKView(frame: CGRect(origin: .zero, size: size))
        window.contentView = view
        window.orderFrontRegardless()
        for other in NSApp.windows where other !== window { other.orderOut(nil) }

        let ambient = AmbientScene(scene: scene, size: size)
        ambient.timeScale = slow
        view.presentScene(ambient)
        try? await Task.sleep(for: .seconds(3 / slow))  // warm up: ~3 s of scene time

        let writer = DispatchQueue(label: "record", attributes: .concurrent)
        let group = DispatchGroup()
        let start = ContinuousClock.now
        var stamps: [Double] = []
        while true {
            let t = (ContinuousClock.now - start) / .seconds(1) * slow
            if t >= seconds { break }
            if let image = view.texture(from: ambient)?.cgImage() {
                let url = out.appendingPathComponent(String(format: "frame-%05d.png", stamps.count))
                stamps.append(t)
                group.enter()
                writer.async { write(image, to: url); group.leave() }
            }
            // Next frame 1/30 s of scene time on. Always yield a little: the scene only advances
            // between captures.
            let next = start + .seconds(Double(stamps.count) / 30 / slow)
            try? await Task.sleep(until: max(next, .now + .milliseconds(4)), clock: .continuous)
        }
        await withCheckedContinuation { c in group.notify(queue: .main) { c.resume() } }
        var list = ""
        for (i, t) in stamps.enumerated() {
            let end = i + 1 < stamps.count ? stamps[i + 1] : seconds
            list += String(format: "file 'frame-%05d.png'\nduration %.4f\n", i, end - t)
        }
        list += String(format: "file 'frame-%05d.png'\n", stamps.count - 1)  // concat needs the last one twice
        try? list.write(to: out.appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
        print("recorded \(stamps.count) frames to \(out.path)")
        exit(0)
    }

    /// Stills of one scene for the app icons: THEVIBE_ICON=/some/dir [THEVIBE_ICON_SCENE=yule-hearth].
    /// No pan/zoom, so the plate maps 1:1 onto the frame. At each moment writes the full composite,
    /// the fire alone on black, and the scene without the fire.
    static func renderIconFramesIfRequested(catalog: Catalog) async {
        guard let dir = ProcessInfo.processInfo.environment["THEVIBE_ICON"] else { return }
        let id = ProcessInfo.processInfo.environment["THEVIBE_ICON_SCENE"] ?? "yule-hearth"
        guard let scene = catalog.vibes.flatMap(\.scenes).first(where: { $0.id == id }) else { return }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let probe = AmbientScene(scene: scene)
        let plate = probe.children.first?.children.first { $0.name == "plate" } as? SKSpriteNode
        let plateSize = plate?.size ?? CGSize(width: 4416, height: 2475)
        let size = CGSize(width: plateSize.width / 2, height: plateSize.height / 2)  // 2x backing = 1:1 pixels
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = SKView(frame: CGRect(origin: .zero, size: size))
        window.contentView = view
        window.orderFrontRegardless()
        for other in NSApp.windows where other !== window { other.orderOut(nil) }

        let ambient = AmbientScene(scene: scene, size: size)
        ambient.kenBurnsEnabled = false
        view.presentScene(ambient)
        var elapsed = 0.0
        for (i, t) in [3.0, 3.8, 4.6, 5.4, 6.2, 7.0].enumerated() {
            try? await Task.sleep(for: .seconds(t - elapsed))
            elapsed = t
            ambient.isPaused = true
            for (suffix, mode) in [("full", nil), ("fire", true), ("plate", false)] as [(String, Bool?)] {
                ambient.isolateFire(mode)
                ambient.backgroundColor = .black
                if let image = view.texture(from: ambient)?.cgImage() {
                    write(image, to: out.appendingPathComponent("\(id)-\(i)-\(suffix).png"))
                }
            }
            ambient.isolateFire(nil)
            ambient.isPaused = false
        }
        print("icon frames written to \(out.path)")
        exit(0)
    }

    /// Renders the gallery at a given window size in a real (offscreen) window, to check layout
    /// without a screen: THEVIBE_LAYOUT=/path/out.png [THEVIBE_LAYOUT_SIZE=1600x900].
    /// THEVIBE_LAYOUT_ZOOM=1.2 lays out at that size but draws it scaled up (e.g. 1600x900 at 1.2
    /// fills a 1920x1080 window, 3840x2160 pixels: the Mac layout at TV proportions, for store art).
    /// Live SpriteKit previews may come out blank; everything else draws as in the app.
    static func renderLayoutIfRequested(catalog: Catalog, audio: AudioDirector, appleMusic: AppleMusic) async {
        guard let path = ProcessInfo.processInfo.environment["THEVIBE_LAYOUT"] else { return }
        let dims = (ProcessInfo.processInfo.environment["THEVIBE_LAYOUT_SIZE"] ?? "1600x900")
            .split(separator: "x").compactMap { Double($0) }
        let size = CGSize(width: dims.first ?? 1600, height: dims.last ?? 900)
        // THEVIBE_LAYOUT_VIEW=settings renders the Settings screen instead of the gallery.
        let showSettings = ProcessInfo.processInfo.environment["THEVIBE_LAYOUT_VIEW"] == "settings"
        let root = Group {
            if showSettings { SettingsView() } else { VibeSelectView { _ in } }
        }
            .environment(catalog)
            .environment(audio)
            .environment(appleMusic)
            .preferredColorScheme(.dark)
        let zoom = ProcessInfo.processInfo.environment["THEVIBE_LAYOUT_ZOOM"].flatMap(Double.init) ?? 1
        let host = NSHostingView(rootView: root
            .frame(width: size.width, height: size.height)
            .scaleEffect(zoom)
            .frame(width: size.width * zoom, height: size.height * zoom))
        host.frame = CGRect(origin: .zero, size: CGSize(width: size.width * zoom, height: size.height * zoom))
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: host.frame.size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        for other in NSApp.windows where other !== window { other.orderOut(nil) }
        try? await Task.sleep(for: .seconds(1.5))  // layout, thumbnails, focus
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            if let image = rep.cgImage {
                write(image, to: URL(fileURLWithPath: path))
                print("layout written to \(path)")
            }
        }
        exit(0)
    }

    private static func write(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}
#endif
