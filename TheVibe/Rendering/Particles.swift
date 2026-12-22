import SpriteKit

/// Emitters built in code (no .sks files) so they scale with the plate and stay tweakable.
/// All sizes are in plate pixels.
enum Particles {
    private static func sequence(_ colors: [(SKColor, CGFloat)]) -> SKKeyframeSequence {
        SKKeyframeSequence(keyframeValues: colors.map(\.0), times: colors.map { NSNumber(value: Double($0.1)) })
    }

    /// Main body of the fire: many slim, upright tongues that rise, shrink and redden. Kept
    /// individually faint so overlapping tongues build up the shape instead of one bright blob.
    static func flames(width: CGFloat, intensity: CGFloat) -> SKEmitterNode {
        let e = SKEmitterNode()
        e.particleTexture = Textures.flame
        e.particleBirthRate = 70 * intensity
        e.particleLifetime = 0.9
        e.particleLifetimeRange = 0.4
        e.particlePositionRange = CGVector(dx: width * 0.5, dy: width * 0.03)
        e.emissionAngle = .pi / 2
        e.emissionAngleRange = 0.25
        e.particleSpeed = width * 0.3 * intensity
        e.particleSpeedRange = width * 0.12
        e.yAcceleration = width * 0.15
        e.particleScale = width / 64 * 0.15
        e.particleScaleRange = width / 64 * 0.06
        e.particleScaleSpeed = -width / 64 * 0.09
        e.particleRotationRange = 0.14
        e.particleAlpha = 0.26
        e.particleAlphaRange = 0.08
        e.particleAlphaSpeed = -0.22
        e.particleColorBlendFactor = 1
        e.particleColorSequence = sequence([
            (SKColor(red: 1, green: 0.8, blue: 0.45, alpha: 1), 0),
            (SKColor(red: 1, green: 0.5, blue: 0.13, alpha: 1), 0.3),
            (SKColor(red: 0.8, green: 0.2, blue: 0.04, alpha: 1), 0.7),
            (SKColor(red: 0.2, green: 0.04, blue: 0.01, alpha: 1), 1),
        ])
        e.particleBlendMode = .add
        return e
    }

    /// Short, bright, yellow-white licks at the base where the fire is hottest.
    static func flameCore(width: CGFloat, intensity: CGFloat) -> SKEmitterNode {
        let e = SKEmitterNode()
        e.particleTexture = Textures.flame
        e.particleBirthRate = 45 * intensity
        e.particleLifetime = 0.45
        e.particleLifetimeRange = 0.15
        e.particlePositionRange = CGVector(dx: width * 0.42, dy: width * 0.02)
        e.emissionAngle = .pi / 2
        e.emissionAngleRange = 0.15
        e.particleSpeed = width * 0.16
        e.particleSpeedRange = width * 0.05
        e.particleScale = width / 64 * 0.075
        e.particleScaleRange = width / 64 * 0.025
        e.particleScaleSpeed = -width / 64 * 0.1
        e.particleRotationRange = 0.1
        e.particleAlpha = 0.32
        e.particleAlphaSpeed = -0.6
        e.particleColorBlendFactor = 1
        e.particleColorSequence = sequence([
            (SKColor(red: 1, green: 0.95, blue: 0.75, alpha: 1), 0),
            (SKColor(red: 1, green: 0.72, blue: 0.3, alpha: 1), 0.6),
            (SKColor(red: 1, green: 0.42, blue: 0.1, alpha: 1), 1),
        ])
        e.particleBlendMode = .add
        return e
    }

    /// Occasional embers drifting up out of the fire.
    static func sparks(width: CGFloat, intensity: CGFloat) -> SKEmitterNode {
        let e = SKEmitterNode()
        e.particleTexture = Textures.radial
        e.particleBirthRate = 7 * intensity
        e.particleLifetime = 1.8
        e.particleLifetimeRange = 1.0
        e.particlePositionRange = CGVector(dx: width * 0.5, dy: 0)
        e.emissionAngle = .pi / 2
        e.emissionAngleRange = 0.6
        e.particleSpeed = width * 0.45
        e.particleSpeedRange = width * 0.25
        e.xAcceleration = 0
        e.yAcceleration = -width * 0.05
        e.particleScale = width / 128 * 0.035
        e.particleScaleRange = width / 128 * 0.02
        e.particleAlpha = 1
        e.particleAlphaSpeed = -0.5
        e.particleColor = SKColor(red: 1, green: 0.6, blue: 0.2, alpha: 1)
        e.particleColorBlendFactor = 1
        e.particleBlendMode = .add
        return e
    }

    /// Falling snow spanning the plate. `depth` 0 = far (small, slow, faint), 1 = near.
    /// Near flakes (depth >= 0.85) render as large, soft, out-of-focus discs.
    /// Flakes spawn at `top` and live long enough to fall to `bottom` (both normalized, top-left origin).
    static func snow(plateSize: CGSize, depth: CGFloat, density: CGFloat, wind: CGFloat,
                     top: CGFloat = 0.1, bottom: CGFloat = 0.7, scale: CGFloat = 1) -> SKEmitterNode {
        let e = SKEmitterNode()
        let h = plateSize.height
        let bokeh = depth >= 0.85
        e.particleTexture = bokeh ? Textures.radial : Textures.flake
        let speed = h * (0.035 + 0.09 * depth)
        e.particleSpeed = speed
        e.particleSpeedRange = speed * 0.35
        e.emissionAngle = -.pi / 2 - wind * 0.25
        e.emissionAngleRange = 0.25
        e.particleLifetime = (h * (bottom - top)) / speed
        e.particleLifetimeRange = e.particleLifetime * 0.2
        e.particlePositionRange = CGVector(dx: plateSize.width * (1.2 + wind * 0.6), dy: 0)
        e.particleBirthRate = density * (150 - 110 * depth)
        if bokeh {
            e.particleScale = h * 0.016 / 128 * 2
            e.particleScaleRange = e.particleScale * 0.6
            e.particleAlpha = 0.36
            e.particleAlphaRange = 0.12
        } else {
            e.particleScale = (h * (0.0016 + 0.0042 * depth)) / 32 * 2
            e.particleScaleRange = e.particleScale * 0.5
            e.particleAlpha = 0.45 + 0.4 * depth
            e.particleAlphaRange = 0.2
        }
        e.particleColor = SKColor(red: 0.88, green: 0.92, blue: 1, alpha: 1)
        e.particleColorBlendFactor = 1
        e.particleBlendMode = .alpha
        e.particleRotationRange = .pi
        // Smaller flakes for snow seen far away; they also drift down more slowly.
        e.particleScale *= scale
        e.particleScaleRange *= scale
        e.particleSpeed *= 0.6 + 0.4 * scale
        e.particleSpeedRange *= 0.6 + 0.4 * scale
        e.particleLifetime /= 0.6 + 0.4 * scale
        return e
    }
}
