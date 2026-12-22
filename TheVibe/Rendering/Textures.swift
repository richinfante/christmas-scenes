import CoreGraphics
import CoreImage
import ImageIO
import SpriteKit

/// Image loading and procedurally drawn particle textures, shared across scenes.
enum Textures {
    private static var cache: [URL: SKTexture] = [:]

    static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func texture(at url: URL) -> SKTexture {
        if let cached = cache[url] { return cached }
        guard let image = image(at: url) else {
            print("Textures: failed to load \(url.lastPathComponent)")
            return SKTexture()
        }
        let texture = SKTexture(cgImage: image)
        texture.filteringMode = .linear
        cache[url] = texture
        return texture
    }

    /// Soft round falloff, white. Glows, halos, snowflakes.
    static let radial = draw(width: 128, height: 128) { ctx, w, h in
        gradient(ctx, center: CGPoint(x: w / 2, y: h / 2), radius: w / 2, stops: [(0, 1), (0.25, 0.75), (0.6, 0.2), (1, 0)])
    }

    /// Tighter core for snowflakes so they read as flakes rather than fog.
    static let flake = draw(width: 32, height: 32) { ctx, w, h in
        gradient(ctx, center: CGPoint(x: w / 2, y: h / 2), radius: w / 2, stops: [(0, 1), (0.35, 0.9), (0.7, 0.25), (1, 0)])
    }

    /// Flame tongue: round, bright base tapering to a point, edges softened with a blur.
    static let flame = tongue(alphas: [1.0, 0.9, 0.45, 0.0], at: [0, 0.3, 0.7, 1])

    private static func tongue(alphas: [CGFloat], at locations: [CGFloat]) -> SKTexture {
        let w = 64, h = 160, pad = 12
        let ctx = CGContext(data: nil, width: w + pad * 2, height: h + pad * 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: CGFloat(pad), y: CGFloat(pad))
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 32, y: 156))                                   // tip
        path.addCurve(to: CGPoint(x: 11, y: 34), control1: CGPoint(x: 27, y: 118), control2: CGPoint(x: 6, y: 74))
        path.addCurve(to: CGPoint(x: 32, y: 6), control1: CGPoint(x: 13, y: 15), control2: CGPoint(x: 22, y: 6))
        path.addCurve(to: CGPoint(x: 53, y: 34), control1: CGPoint(x: 42, y: 6), control2: CGPoint(x: 51, y: 15))
        path.addCurve(to: CGPoint(x: 32, y: 156), control1: CGPoint(x: 58, y: 74), control2: CGPoint(x: 37, y: 118))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.clip()
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let colors = alphas.map { CGColor(colorSpace: space, components: [1, 1, 1, $0])! } as CFArray
        let g = CGGradient(colorsSpace: space, colors: colors, locations: locations)!
        ctx.drawLinearGradient(g, start: CGPoint(x: 32, y: 6), end: CGPoint(x: 32, y: 156), options: [])
        let crisp = CIImage(cgImage: ctx.makeImage()!)
        let soft = crisp.clampedToExtent().applyingGaussianBlur(sigma: 3.5).cropped(to: crisp.extent)
        let image = CIContext().createCGImage(soft, from: crisp.extent)!
        return SKTexture(cgImage: image)
    }

    private static func draw(width: Int, height: Int, _ body: (CGContext, CGFloat, CGFloat) -> Void) -> SKTexture {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        body(ctx, CGFloat(width), CGFloat(height))
        return SKTexture(cgImage: ctx.makeImage()!)
    }

    private static func gradient(_ ctx: CGContext, center: CGPoint, radius: CGFloat, stops: [(CGFloat, CGFloat)]) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let colors = stops.map { CGColor(colorSpace: space, components: [1, 1, 1, $0.1])! } as CFArray
        let locations = stops.map(\.0)
        let g = CGGradient(colorsSpace: space, colors: colors, locations: locations)!
        ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
}
