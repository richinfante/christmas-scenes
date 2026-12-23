import SpriteKit

/// Renders one `VibeScene`: the over-generated plate plus masked animated layers, all
/// parented to `world` so the slow Ken Burns drift moves masks and effects together.
final class AmbientScene: SKScene {
    let vibeScene: VibeScene
    private let world = SKNode()
    private var plateSize = CGSize(width: 1920, height: 1080)
    private var kenBurns: KenBurns
    private var animators: [(TimeInterval) -> Void] = []
    /// Layers that drift a little extra with the Ken Burns pan, so near things feel closer.
    private var parallaxNodes: [(node: SKNode, factor: CGFloat)] = []
    /// Off for stills (icons): the plate then exactly fills the view.
    var kenBurnsEnabled = true
    private var lastTime: TimeInterval?
    private var elapsed: TimeInterval = 0
    /// Slows the whole scene, for recording video faster than frames can be captured live. Set
    /// it once, before presenting. Animators, Ken Burns and the fire shader follow the scene clock
    /// and actions follow `speed`, but emitters always simulate in real time, so their own rates
    /// are scaled instead and they're re-warmed at the new pace.
    var timeScale: Double = 1 {
        didSet {
            let k = CGFloat(timeScale / oldValue)
            speed = CGFloat(timeScale)
            world.enumerateChildNodes(withName: "//*") { node, _ in
                guard let e = node as? SKEmitterNode else { return }
                e.particleBirthRate *= k
                e.particleLifetime /= k
                e.particleLifetimeRange /= k
                e.particleSpeed *= k
                e.particleSpeedRange *= k
                e.xAcceleration *= k * k
                e.yAcceleration *= k * k
                e.particleAlphaSpeed *= k
                e.particleScaleSpeed *= k
                e.particleRotationSpeed *= k
                e.resetSimulation()
                e.advanceSimulationTime(25 / self.timeScale)
            }
        }
    }

    init(scene: VibeScene, size: CGSize = CGSize(width: 1920, height: 1080)) {
        self.vibeScene = scene
        self.kenBurns = KenBurns(overscan: CGFloat(vibeScene.manifest.overscan))
        super.init(size: size)
        scaleMode = .resizeFill
        anchorPoint = CGPoint(x: 0.5, y: 0.5)
        backgroundColor = .black
        addChild(world)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Building

    /// Normalized plate coordinate (top-left origin) -> world point.
    private func point(_ nx: Double, _ ny: Double) -> CGPoint {
        CGPoint(x: (nx - 0.5) * plateSize.width, y: (0.5 - ny) * plateSize.height)
    }

    private func build() {
        let plateTexture = Textures.texture(at: vibeScene.url(vibeScene.manifest.plate))
        plateSize = plateTexture.size()
        let plate = SKSpriteNode(texture: plateTexture, size: plateSize)
        plate.name = "plate"
        plate.zPosition = 0
        world.addChild(plate)

        for layer in vibeScene.manifest.layers {
            switch layer.kind {
            case .lightFlicker: addLightFlicker(layer)
            case .fire: addFire(layer)
            case .snow: addSnow(layer)
            case .candles: addCandles(layer)
            case .twinkle: addTwinkle(layer)
            }
        }
    }

    private func cropped(by mask: String?, z: CGFloat) -> SKNode {
        guard let mask else {
            let node = SKNode()
            node.zPosition = z
            world.addChild(node)
            return node
        }
        let crop = SKCropNode()
        crop.maskNode = SKSpriteNode(texture: Textures.texture(at: vibeScene.url(mask)), size: plateSize)
        crop.zPosition = z
        world.addChild(crop)
        return crop
    }

    private func color(_ c: [Double]?, default d: SKColor) -> SKColor {
        guard let c, c.count >= 3 else { return d }
        return SKColor(red: c[0], green: c[1], blue: c[2], alpha: 1)
    }

    private func addLightFlicker(_ layer: SceneManifest.Layer) {
        guard let map = layer.map else { return }
        let light = SKSpriteNode(texture: Textures.texture(at: vibeScene.url(map)), size: plateSize)
        light.color = color(layer.color, default: .orange)
        light.colorBlendFactor = 1
        light.blendMode = .add
        light.zPosition = 1
        world.addChild(light)
        let strength = CGFloat(layer.intensity ?? 0.25)
        let flicker = Flicker()
        animators.append { t in light.alpha = strength * flicker.value(t) }
    }

    private func addFire(_ layer: SceneManifest.Layer) {
        guard let r = layer.rect, r.count == 4 else { return }
        let front = layer.style == "front"
        let container = cropped(by: layer.mask, z: front ? 3.5 : 3)
        container.name = "fire"
        let intensity = CGFloat(layer.intensity ?? 1)
        let width = CGFloat(layer.flameWidth ?? r[2]) * plateSize.width
        let base = point(r[0] + r[2] / 2, layer.baseY ?? (r[1] + r[3] * 0.85))

        if front {
            // A thin band of glow where the fire meets the log's top edge.
            let edge = SKSpriteNode(texture: Textures.radial, size: CGSize(width: width * 0.62, height: width * 0.07))
            edge.position = base
            edge.color = SKColor(red: 1, green: 0.5, blue: 0.12, alpha: 1)
            edge.colorBlendFactor = 1
            edge.blendMode = .add
            container.addChild(edge)

            // A sheet of shader fire from partway down the log's face to well above its top edge.
            let bottom = layer.midY.map { point(0, $0).y } ?? (base.y - width * 0.05)
            let height = (base.y - bottom) + width * 0.32
            let sheet = SKSpriteNode(color: .white, size: CGSize(width: width * 0.98, height: height))
            sheet.anchorPoint = CGPoint(x: 0.5, y: 0)
            sheet.position = CGPoint(x: base.x, y: bottom)
            sheet.blendMode = .add
            let shader = FireShader.make(intensity: Float(min(intensity, 1.4)) * 0.85, seed: Float.random(in: 0...100))
            sheet.shader = shader
            container.addChild(sheet)
            let clock = shader.uniformNamed("u_clock")
            animators.append { t in clock?.floatValue = Float(t.truncatingRemainder(dividingBy: 10_000)) }

            let flicker = Flicker()
            animators.append { t in edge.alpha = 0.35 + 0.3 * flicker.value(t) }
            return
        }

        let glow = SKSpriteNode(texture: Textures.radial, size: CGSize(width: width * 1.5, height: width * 1.1))
        glow.position = CGPoint(x: base.x, y: base.y + width * 0.12)
        glow.color = SKColor(red: 1, green: 0.45, blue: 0.12, alpha: 1)
        glow.colorBlendFactor = 1
        glow.blendMode = .add
        container.addChild(glow)

        let flames = Particles.flames(width: width, intensity: intensity)
        let core = Particles.flameCore(width: width, intensity: intensity)
        let sparks = Particles.sparks(width: width, intensity: intensity)
        for e in [flames, core, sparks] {
            e.position = base
            e.advanceSimulationTime(3)
            container.addChild(e)
        }

        let flicker = Flicker()
        animators.append { t in
            let f = flicker.value(t)
            glow.alpha = 0.25 + 0.25 * f
            let sway = CGFloat(sin(t * 0.9) * 0.6 + sin(t * 2.3 + 1) * 0.4)
            flames.xAcceleration = sway * width * 0.08
            core.xAcceleration = sway * width * 0.05
            flames.particleBirthRate = (55 + 30 * f) * intensity
        }
    }

    private func addSnow(_ layer: SceneManifest.Layer) {
        let container = cropped(by: layer.mask, z: 2)
        let density = CGFloat(layer.density ?? 1)
        let wind = CGFloat(layer.wind ?? 0.2)
        let top = CGFloat(layer.top ?? 0.1), bottom = CGFloat(layer.bottom ?? 0.7)
        if let parallax = layer.parallax { parallaxNodes.append((container, CGFloat(parallax))) }
        var emitters: [(SKEmitterNode, CGFloat)] = []
        for depth in (layer.depths ?? [0.0, 0.5, 1.0]).map({ CGFloat($0) }) {
            let e = Particles.snow(plateSize: plateSize, depth: depth, density: density, wind: wind, top: top, bottom: bottom,
                                   scale: CGFloat(layer.scale ?? 1))
            e.position = point(0.5, Double(top))
            e.advanceSimulationTime(25)
            container.addChild(e)
            emitters.append((e, depth))
        }
        let phase = Double.random(in: 0...100)
        animators.append { t in
            // Slow gusts: wind swells and drops over tens of seconds.
            let g = CGFloat(0.55 + 0.45 * sin((t + phase) * 0.13) * sin((t + phase) * 0.051 + 2))
            for (e, depth) in emitters {
                e.xAcceleration = wind * g * (25 + 60 * depth)
            }
        }
    }

    private func addCandles(_ layer: SceneManifest.Layer) {
        let container = cropped(by: nil, z: 4)
        let h = plateSize.height
        // Real plates already have painted flames, so they get a lower intensity: just a live shimmer.
        let strength = CGFloat(layer.intensity ?? 1)
        for p in layer.points ?? [] where p.count >= 2 {
            let pos = point(p[0], p[1])
            let halo = SKSpriteNode(texture: Textures.radial, size: CGSize(width: h * 0.11, height: h * 0.11))
            halo.position = pos
            halo.color = SKColor(red: 1, green: 0.6, blue: 0.25, alpha: 1)
            halo.colorBlendFactor = 1
            halo.blendMode = .add
            container.addChild(halo)

            let flame = SKSpriteNode(texture: Textures.flame, size: CGSize(width: h * 0.011, height: h * 0.026))
            flame.anchorPoint = CGPoint(x: 0.5, y: 0.2)
            flame.position = CGPoint(x: pos.x, y: pos.y - h * 0.006)
            flame.color = SKColor(red: 1, green: 0.82, blue: 0.5, alpha: 1)
            flame.colorBlendFactor = 1
            flame.blendMode = .add
            container.addChild(flame)

            let flicker = Flicker()
            animators.append { t in
                let f = CGFloat(flicker.value(t))
                flame.yScale = 0.85 + 0.3 * f
                flame.xScale = 1.05 - 0.15 * f
                flame.zRotation = CGFloat(sin(t * 1.7 + Double(pos.x))) * 0.06
                flame.alpha = (0.8 + 0.2 * f) * strength
                halo.alpha = (0.22 + 0.12 * f) * strength
            }
        }
    }

    private func addTwinkle(_ layer: SceneManifest.Layer) {
        if layer.style == "stars" { return addStars(layer) }
        let container = cropped(by: nil, z: 5)
        let size = plateSize.height * 0.022
        let strength = CGFloat(layer.intensity ?? 1)
        for p in layer.points ?? [] where p.count >= 5 {
            let bulb = SKSpriteNode(texture: Textures.radial, size: CGSize(width: size, height: size))
            bulb.position = point(p[0], p[1])
            bulb.color = SKColor(red: p[2], green: p[3], blue: p[4], alpha: 1)
            bulb.colorBlendFactor = 1
            bulb.blendMode = .add
            container.addChild(bulb)
            // Slow breathing rather than blinking.
            let speed = Double.random(in: 0.25...0.6), phase = Double.random(in: 0...(2 * .pi))
            animators.append { t in bulb.alpha = (0.35 + 0.45 * CGFloat(0.5 + 0.5 * sin(t * speed + phase))) * strength }
        }
    }

    /// Night-sky stars: small points that scintillate quickly and irregularly, unlike the slow
    /// breathing of fairy lights. Points carry a size (1-2 for detected stars, larger for a
    /// painted "hero" star, which gets a slow glow instead).
    private func addStars(_ layer: SceneManifest.Layer) {
        let container = cropped(by: nil, z: 5)
        let base = plateSize.height * 0.0042
        let strength = CGFloat(layer.intensity ?? 1)
        for p in layer.points ?? [] where p.count >= 6 {
            let scale = CGFloat(p[5])
            let star = SKSpriteNode(texture: Textures.radial, size: CGSize(width: base * scale, height: base * scale))
            star.position = point(p[0], p[1])
            star.color = SKColor(red: p[2], green: p[3], blue: p[4], alpha: 1)
            star.colorBlendFactor = 1
            star.blendMode = .add
            container.addChild(star)
            let phase = Double.random(in: 0...(2 * .pi))
            if scale > 4 {
                // The star of Bethlehem: a slow, steady swell.
                animators.append { t in
                    let s = CGFloat(0.5 + 0.5 * sin(t * 0.5 + phase))
                    star.alpha = (0.45 + 0.35 * s) * strength
                    star.setScale(0.9 + 0.15 * s)
                }
            } else {
                // Two incommensurate waves, sharpened, so each star flickers on its own rhythm.
                let a = Double.random(in: 1.2...3.0), b = Double.random(in: 0.3...0.9)
                animators.append { t in
                    let w = 0.5 + 0.25 * sin(t * a + phase) + 0.25 * sin(t * b * 2.7 + phase * 1.3)
                    star.alpha = CGFloat(pow(w, 2.2)) * strength
                }
            }
        }
    }

    override func didMove(to view: SKView) {
        #if DEBUG
        NSLog("AmbientScene presented: %@", vibeScene.id)
        #endif
    }

    /// For rendering icon layers: show only the fire (`true`), everything but the fire
    /// (`false`), or everything (`nil`).
    func isolateFire(_ fireOnly: Bool?) {
        for node in world.children {
            let isFire = node.name == "fire"
            node.isHidden = fireOnly.map { $0 ? !isFire : isFire } ?? false
        }
    }

    // MARK: Frame loop

    override func update(_ currentTime: TimeInterval) {
        // Accumulate clamped deltas so clock jumps (resume from background, renderer resets) can't
        // send animations backwards or skip ahead.
        let dt = lastTime.map { min(max(currentTime - $0, 0), 0.1) } ?? 0
        lastTime = currentTime
        elapsed += dt * timeScale
        let t = elapsed
        for animate in animators { animate(t) }
        applyKenBurns(t)
    }

    private func applyKenBurns(_ t: TimeInterval) {
        guard size.width > 0, size.height > 0 else { return }
        let frame = kenBurnsEnabled ? kenBurns.frame(at: t) : KenBurns.Frame(zoom: 1, pan: .zero)
        // Scale at which the whole plate exactly covers the view, then zoom in from there.
        let fill = max(size.width / plateSize.width, size.height / plateSize.height)
        let scale = fill * frame.zoom
        let slackX = max(plateSize.width * scale - size.width, 0) / 2
        let slackY = max(plateSize.height * scale - size.height, 0) / 2
        world.setScale(scale)
        world.position = CGPoint(x: frame.pan.x * slackX, y: frame.pan.y * slackY)
        for (node, factor) in parallaxNodes {
            node.position = CGPoint(x: frame.pan.x * slackX * factor / scale, y: frame.pan.y * slackY * factor / scale)
        }
    }
}

/// Slow, randomized pan/zoom between keyframes. The plate is over-generated by `overscan`,
/// so zooming between ~0.93x and 1x of that keeps every pixel moving without ever showing an edge.
/// This is the burn-in protection: nothing on screen stays put.
struct KenBurns {
    struct Frame { var zoom: CGFloat; var pan: CGPoint }

    private let zoomRange: ClosedRange<CGFloat>
    private var from: Frame
    private var to: Frame
    private var start: TimeInterval = 0
    private var duration: TimeInterval

    init(overscan: CGFloat) {
        let o = max(overscan, 1.02)
        zoomRange = (o * 0.93)...o
        from = Frame(zoom: o, pan: .zero)
        to = from
        duration = 0
        from = random()
        to = random()
        duration = .random(in: 40...70)
    }

    private func random() -> Frame {
        Frame(zoom: .random(in: zoomRange), pan: CGPoint(x: .random(in: -0.85...0.85), y: .random(in: -0.6...0.6)))
    }

    mutating func frame(at t: TimeInterval) -> Frame {
        if t - start >= duration {
            from = to
            to = random()
            start = t
            duration = .random(in: 40...70)
        }
        let u = CGFloat((t - start) / duration)
        let e = u * u * (3 - 2 * u)
        return Frame(zoom: from.zoom + (to.zoom - from.zoom) * e,
                     pan: CGPoint(x: from.pan.x + (to.pan.x - from.pan.x) * e,
                                  y: from.pan.y + (to.pan.y - from.pan.y) * e))
    }
}

/// Organic 0...1 flicker from a few incommensurate sines.
struct Flicker {
    private let p = (0..<4).map { _ in Double.random(in: 0...(2 * .pi)) }
    private let rate = Double.random(in: 0.85...1.15)

    func value(_ t: TimeInterval) -> CGFloat {
        let t = t * rate
        let v = 0.5
            + 0.22 * sin(t * 7.3 + p[0]) * sin(t * 2.1 + p[1])
            + 0.16 * sin(t * 13.9 + p[2])
            + 0.12 * sin(t * 0.63 + p[3])
        return CGFloat(min(max(v, 0), 1))
    }
}
