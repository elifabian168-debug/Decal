import AppKit
import CoreImage

/// The main colors of a picture, for tinting the full Now Playing view behind its album art.
struct ArtPalette: Equatable {
    var primary: NSColor
    var secondary: NSColor

    static let fallback = ArtPalette(primary: NSColor(srgbRed: 0.24, green: 0.24, blue: 0.29, alpha: 1),
                                     secondary: NSColor(srgbRed: 0.1, green: 0.1, blue: 0.13, alpha: 1))

    /// The main colors, darkened enough for white text to read on them.
    var backgroundTop: NSColor { Self.darkened(primary, to: 0.46) }
    var backgroundBottom: NSColor { Self.darkened(secondary, to: 0.24) }

    static func from(_ image: NSImage?) -> ArtPalette {
        guard let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .fallback }
        return from(picture)
    }

    /// Groups the colors of a small copy of the picture into four (k-means) and takes the two biggest
    /// groups that look different from each other.
    static func from(_ image: CGImage) -> ArtPalette {
        let side = 32
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let raw = context.data else { return .fallback }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = raw.assumingMemoryBound(to: UInt8.self)
        var pixels: [SIMD3<Double>] = []
        for index in 0..<(side * side) {
            let alpha = Double(bytes[index * 4 + 3]) / 255
            guard alpha > 0.5 else { continue }
            pixels.append(SIMD3(Double(bytes[index * 4]), Double(bytes[index * 4 + 1]), Double(bytes[index * 4 + 2])) / (255 * alpha))
        }
        guard pixels.count >= 8 else { return .fallback }

        func brightness(_ p: SIMD3<Double>) -> Double { 0.299 * p.x + 0.587 * p.y + 0.114 * p.z }
        func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
            let d = a - b
            return (d * d).sum().squareRoot()
        }
        let byBrightness = pixels.sorted { brightness($0) < brightness($1) }
        let groups = 4
        var centers = (0..<groups).map { byBrightness[min(byBrightness.count - 1, (2 * $0 + 1) * byBrightness.count / (2 * groups))] }
        var counts = [Int](repeating: 0, count: groups)
        for _ in 0..<10 {
            var sums = [SIMD3<Double>](repeating: .zero, count: groups)
            counts = [Int](repeating: 0, count: groups)
            for pixel in pixels {
                var nearest = 0
                for k in 1..<groups where distance(pixel, centers[k]) < distance(pixel, centers[nearest]) { nearest = k }
                sums[nearest] += pixel
                counts[nearest] += 1
            }
            for k in 0..<groups where counts[k] > 0 { centers[k] = sums[k] / Double(counts[k]) }
        }
        let order = (0..<groups).filter { counts[$0] > 0 }.sorted { counts[$0] > counts[$1] }
        guard let main = order.first else { return .fallback }
        let primary = centers[main]
        let secondary = order.dropFirst().map { centers[$0] }.first { distance($0, primary) > 0.18 } ?? primary * 0.6
        return ArtPalette(primary: color(primary), secondary: color(secondary))
    }

    /// A soft wash of the picture's colors with no edges, already blurred (once per picture), for the full
    /// view's background and the glow behind the art: a tiny copy of the picture, scaled up and blurred.
    /// Showing it needs no blur while drawing, which would cost power on every frame.
    static func wash(_ image: NSImage?, side: Int = 64) -> NSImage? {
        let tiny = 16
        guard let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: tiny, height: tiny, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(x: 0, y: 0, width: tiny, height: tiny))
        guard let small = context.makeImage() else { return nil }
        let scale = CGFloat(side) / CGFloat(tiny)
        let area = CGRect(x: 0, y: 0, width: side, height: side)
        let soft = CIImage(cgImage: small)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(side) / 9)
            .cropped(to: area)
        guard let result = washContext.createCGImage(soft, from: area) else {
            return NSImage(cgImage: small, size: NSSize(width: tiny, height: tiny))
        }
        return NSImage(cgImage: result, size: NSSize(width: side, height: side))
    }

    /// Small pictures: drawn on the CPU, so it also works inside the screen saver's sandbox.
    private static let washContext = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])

    private static func color(_ p: SIMD3<Double>) -> NSColor {
        NSColor(srgbRed: CGFloat(min(max(p.x, 0), 1)), green: CGFloat(min(max(p.y, 0), 1)), blue: CGFloat(min(max(p.z, 0), 1)), alpha: 1)
    }

    static func darkened(_ color: NSColor, to brightness: CGFloat) -> NSColor {
        guard let c = color.usingColorSpace(.sRGB) else { return color }
        var hue: CGFloat = 0, saturation: CGFloat = 0, value: CGFloat = 0, alpha: CGFloat = 0
        c.getHue(&hue, saturation: &saturation, brightness: &value, alpha: &alpha)
        return NSColor(hue: hue, saturation: min(saturation, 0.85), brightness: min(value, brightness), alpha: 1)
    }
}
