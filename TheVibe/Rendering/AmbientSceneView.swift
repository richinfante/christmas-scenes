import SpriteKit
import SwiftUI

/// Hosts an SKView directly. SwiftUI's SpriteView doesn't reliably re-present when its `scene`
/// argument changes, so scene switches go through `presentScene(_:transition:)` here.
struct AmbientSceneView {
    let scene: AmbientScene
    var transition: SKTransition? = .crossFade(withDuration: 1.6)
    var preferredFramesPerSecond = 60
    /// Stops rendering and simulation without tearing the scene down.
    var isPaused = false

    private func makeView() -> SKView {
        let view = PassiveSKView()
        view.preferredFramesPerSecond = preferredFramesPerSecond
        view.ignoresSiblingOrder = false
        view.presentScene(scene)
        return view
    }

    private func update(_ view: SKView) {
        if view.isPaused != isPaused { view.isPaused = isPaused }
        guard view.scene !== scene else { return }
        if let transition, view.scene != nil {
            view.presentScene(scene, transition: transition)
        } else {
            view.presentScene(scene)
        }
    }
}

extension AmbientSceneView {
    /// When the view goes away (e.g. focus leaves a gallery card), stop it rendering and release
    /// the scene right away rather than letting it run until deallocation.
    fileprivate static func teardown(_ view: SKView) {
        view.isPaused = true
        view.presentScene(nil)
    }
}

/// Never takes keyboard focus, so arrow keys / remote presses reach the SwiftUI handlers.
private final class PassiveSKView: SKView {
    #if os(macOS)
    override var acceptsFirstResponder: Bool { false }
    #else
    override var canBecomeFocused: Bool { false }
    #endif
}

#if os(macOS)
extension AmbientSceneView: NSViewRepresentable {
    func makeNSView(context: Context) -> SKView { makeView() }
    func updateNSView(_ view: SKView, context: Context) { update(view) }
    static func dismantleNSView(_ view: SKView, coordinator: ()) { teardown(view) }
}
#else
extension AmbientSceneView: UIViewRepresentable {
    func makeUIView(context: Context) -> SKView { makeView() }
    func updateUIView(_ view: SKView, context: Context) { update(view) }
    static func dismantleUIView(_ view: SKView, coordinator: ()) { teardown(view) }
}
#endif
