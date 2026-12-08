import Accelerate
import AppKit
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Decal's own copies of the pictures widgets use, and the scaled-down versions shown on screen.
/// A photo straight from a camera can be 48 megapixels; a widget showing it at 300 points needs a
/// fraction of that, so pictures are decoded only as large as they are shown.
final class ImageLibrary {
    struct Facts: Equatable {
        /// Pixel size as shown, after any rotation recorded by the camera.
        var size: CGSize
        /// True for a GIF with more than one frame.
        var animated: Bool
    }

    let folder: URL
    private let cache = NSCache<NSString, NSImage>()
    private var cacheKeys: [String: Set<String>] = [:]
    private var facts: [String: Facts] = [:]

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        cache.totalCostLimit = 384 * 1024 * 1024
    }

    func url(for file: String) -> URL { folder.appendingPathComponent(file) }

    // MARK: Adding and removing

    /// Copies a picture file in. Returns its new name, or nil if the file isn't a picture.
    func add(fileAt original: URL) -> String? {
        // Copy the picture itself, not a symbolic link to it: a copied link would point nowhere.
        let url = original.resolvingSymlinksInPath()
        guard let image = NSImage(contentsOf: url), image.isValid, image.size.width > 0 else { return nil }
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
        let name = UUID().uuidString + "." + ext
        do {
            try FileManager.default.copyItem(at: url, to: self.url(for: name))
            return name
        } catch {
            NSLog("Decal: could not import image: %@", "\(error)")
            return nil
        }
    }

    /// Saves picture data (from Photos, the clipboard, a drag from a browser). Returns its new name.
    func add(data: Data) -> String? {
        guard let image = NSImage(data: data), image.isValid, image.size.width > 0 else { return nil }
        // Name the file after what the data really is (a photo may arrive converted from its original format).
        var ext = "png"
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let type = CGImageSourceGetType(source) as String?,
           let known = UTType(type)?.preferredFilenameExtension {
            ext = known
        }
        let name = UUID().uuidString + "." + ext
        do {
            try data.write(to: url(for: name), options: .atomic)
            return name
        } catch {
            NSLog("Decal: could not save image: %@", "\(error)")
            return nil
        }
    }

    func remove(_ file: String) {
        forget(file)
        try? FileManager.default.removeItem(at: url(for: file))
    }

    private func forget(_ file: String) {
        facts[file] = nil
        for key in cacheKeys[file] ?? [] { cache.removeObject(forKey: key as NSString) }
        cacheKeys[file] = nil
    }

    /// Every picture file in the folder.
    func allFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    // MARK: Reading

    func facts(for file: String) -> Facts? {
        if let known = facts[file] { return known }
        let url = self.url(for: file)
        var result: Facts?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
           width > 0, height > 0 {
            // Orientations 5 to 8 are the camera held on its side: width and height swap when shown.
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let onItsSide = (5...8).contains(orientation)
            let isGIF = (CGImageSourceGetType(source) as String?) == UTType.gif.identifier
            result = Facts(size: onItsSide ? CGSize(width: height, height: width) : CGSize(width: width, height: height),
                           animated: isGIF && CGImageSourceGetCount(source) > 1)
        } else if let image = NSImage(contentsOf: url), image.isValid, image.size.width > 0, image.size.height > 0 {
            result = Facts(size: image.size, animated: false) // a vector picture, such as an SVG
        }
        if let result = result { facts[file] = result }
        return result
    }

    /// Sizes pictures are decoded at. Stepping keeps a resize from re-decoding at every point.
    private static let steps = [128, 256, 384, 512, 768, 1024, 1536, 2048, 3072, 4096, 6144, 8192]

    /// The decode size used for a picture that has to cover `pixels` along its longer side.
    static func bucket(for pixels: Int) -> Int {
        steps.first { $0 >= pixels } ?? steps[steps.count - 1]
    }

    /// A still picture, decoded no larger than `maxPixel` along its longer side (and never enlarged).
    /// Its `size` is always the full picture's, so layout doesn't change with the decode size.
    func picture(_ file: String, maxPixel: Int, mirrored: Bool = false) -> NSImage? {
        guard let facts = facts(for: file) else { return nil }
        let longSide = max(1, Int(max(facts.size.width, facts.size.height).rounded(.up)))
        let limit = min(Self.bucket(for: maxPixel), longSide)
        let key = "\(file)|\(limit)|\(mirrored ? "m" : "n")"
        if let hit = cache.object(forKey: key as NSString) { return hit }

        let url = self.url(for: file)
        var image: NSImage?
        var cost = 0
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, // apply the camera's rotation
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
            ]
            if var scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                if mirrored, let flipped = Self.mirrored(scaled) { scaled = flipped }
                image = NSImage(cgImage: scaled, size: facts.size)
                cost = scaled.bytesPerRow * scaled.height
            }
        }
        if image == nil { image = NSImage(contentsOf: url) } // vector pictures, which ImageIO can't scale
        guard let result = image else { return nil }
        cache.setObject(result, forKey: key as NSString, cost: cost)
        cacheKeys[file, default: []].insert(key)
        return result
    }

    /// A new copy of an animated picture. Each view needs its own to keep its own place in the animation.
    func animation(_ file: String) -> NSImage? {
        NSImage(contentsOf: url(for: file))
    }

    private static func mirrored(_ image: CGImage) -> CGImage? {
        var space = CGColorSpace(name: CGColorSpace.sRGB)!
        if let own = image.colorSpace, own.model == .rgb, own.supportsOutput { space = own }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: CGFloat(image.width), y: 0)
        context.scaleBy(x: -1, y: 1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}

/// Lifts the subject of a picture off its background, the way Photos does when you press and hold on
/// a person, pet or object. Runs entirely on this Mac.
enum SubjectCutout {
    enum Failure: Error {
        case unsupported, unreadable, noSubject

        var message: String {
            switch self {
            case .unsupported: return "Removing a background needs macOS 14 or later."
            case .unreadable: return "Decal couldn't read that picture."
            case .noSubject: return "Decal couldn't find a clear subject in this picture. It works best with one person, animal or object that stands out."
            }
        }
    }

    struct Result {
        /// The subject on a clear background, cropped tight around it.
        var png: Data
        /// Where that crop sits in the upright picture, as fractions of its width and height (y up).
        var crop: CGRect
        /// How many separate subjects were found (people, animals, objects).
        var subjects: Int
    }

    static var isSupported: Bool {
        if #available(macOS 14.0, *) { return true }
        return false
    }

    /// Cuts the subject (or, with `mainOnly`, just the largest of several) out of the picture at `url`.
    /// Takes about a second: call it off the main thread.
    static func cut(_ url: URL, mainOnly: Bool = false) throws -> Result {
        guard #available(macOS 14.0, *) else { throw Failure.unsupported }
        // Work on an upright copy of at most 3000 pixels: plenty for a widget, and quick.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 3000,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw Failure.unreadable }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        guard let found = request.results?.first, !found.allInstances.isEmpty else { throw Failure.noSubject }
        var keep = found.allInstances
        if mainOnly, keep.count > 1, let main = largestInstance(in: found) { keep = IndexSet(integer: main) }
        let mask = try found.generateScaledMaskForImage(forInstances: keep, from: handler)
        let width = image.width, height = image.height
        guard var alpha = readMask(mask, width: width, height: height) else { throw Failure.noSubject }
        tighten(&alpha, width: width, height: height)
        guard let box = opaqueBounds(alpha, width: width, height: height),
              let lifted = compose(image, alpha: alpha, box: box),
              let png = lifted.pngData else { throw Failure.noSubject }
        let crop = CGRect(x: CGFloat(box.minX) / CGFloat(width), y: CGFloat(height - box.maxY) / CGFloat(height),
                          width: CGFloat(box.width) / CGFloat(width), height: CGFloat(box.height) / CGFloat(height))
        return Result(png: png, crop: crop, subjects: found.allInstances.count)
    }

    /// The subject covering the most of the picture.
    @available(macOS 14.0, *)
    private static func largestInstance(in found: VNInstanceMaskObservation) -> Int? {
        let labels = found.instanceMask
        CVPixelBufferLockBaseAddress(labels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(labels),
              CVPixelBufferGetPixelFormatType(labels) == kCVPixelFormatType_OneComponent8 else { return nil }
        let w = CVPixelBufferGetWidth(labels), h = CVPixelBufferGetHeight(labels), row = CVPixelBufferGetBytesPerRow(labels)
        var counts = [Int](repeating: 0, count: 256)
        for y in 0..<h {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: UInt8.self)
            for x in 0..<w { counts[Int(line[x])] += 1 }
        }
        return found.allInstances.max { counts[$0] < counts[$1] }
    }

    /// The mask as one Float per pixel (0 = background, 1 = subject), top row first.
    private static func readMask(_ buffer: CVPixelBuffer, width: Int, height: Int) -> [Float]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height else { return nil }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        var out = [Float](repeating: 0, count: width * height)
        switch CVPixelBufferGetPixelFormatType(buffer) {
        case kCVPixelFormatType_OneComponent32Float:
            for y in 0..<height {
                let line = base.advanced(by: y * row).assumingMemoryBound(to: Float.self)
                for x in 0..<width { out[y * width + x] = line[x] }
            }
        case kCVPixelFormatType_OneComponent8:
            for y in 0..<height {
                let line = base.advanced(by: y * row).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width { out[y * width + x] = Float(line[x]) / 255 }
            }
        default:
            return nil
        }
        return out
    }

    /// Makes the edge crisp and pulls it in a hair, so no rim of the old background is left around the
    /// subject. The mask arrives soft (it is worked out at a lower resolution and scaled up), and its
    /// half-transparent fringe is where background colors leak in.
    static func tighten(_ alpha: inout [Float], width: Int, height: Int) {
        // About 2 pixels on a small picture, 4 on a 3000-pixel photo.
        let radius = max(2, Int((Double(max(width, height)) / 750).rounded()))
        alpha.withUnsafeMutableBufferPointer { pixels in
            var eroded = [Float](repeating: 0, count: pixels.count)
            eroded.withUnsafeMutableBufferPointer { out in
                var src = vImage_Buffer(data: pixels.baseAddress, height: vImagePixelCount(height),
                                        width: vImagePixelCount(width), rowBytes: width * MemoryLayout<Float>.size)
                var dst = vImage_Buffer(data: out.baseAddress, height: vImagePixelCount(height),
                                        width: vImagePixelCount(width), rowBytes: width * MemoryLayout<Float>.size)
                let side = vImagePixelCount(radius * 2 + 1)
                if vImageMin_PlanarF(&src, &dst, nil, 0, 0, side, side, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError {
                    pixels.baseAddress!.update(from: out.baseAddress!, count: out.count)
                }
            }
            // Steepen the soft edge: what was 45% to 85% covered now ramps from clear to solid.
            for index in 0..<pixels.count {
                let t = min(max((pixels[index] - 0.45) / 0.4, 0), 1)
                pixels[index] = t * t * (3 - 2 * t)
            }
        }
    }

    /// The smallest box (in pixels, top row first) holding everything that isn't clear.
    static func opaqueBounds(_ alpha: [Float], width: Int, height: Int) -> (minX: Int, minY: Int, maxX: Int, maxY: Int, width: Int, height: Int)? {
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width
            var first = -1, last = -1
            for x in 0..<width where alpha[row + x] > 0.02 {
                if first < 0 { first = x }
                last = x
            }
            guard first >= 0 else { continue }
            minX = min(minX, first)
            maxX = max(maxX, last)
            minY = min(minY, y)
            maxY = y
        }
        guard maxX >= minX, maxY >= minY, maxX - minX >= 7, maxY - minY >= 7 else { return nil }
        // maxX/maxY are exclusive from here on.
        return (minX, minY, maxX + 1, maxY + 1, maxX + 1 - minX, maxY + 1 - minY)
    }

    /// The part of `image` inside `box`, with every pixel's coverage taken from `alpha`.
    private static func compose(_ image: CGImage, alpha: [Float],
                                box: (minX: Int, minY: Int, maxX: Int, maxY: Int, width: Int, height: Int)) -> CGImage? {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: box.width, height: box.height, bitsPerComponent: 8,
                                      bytesPerRow: box.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        // Context rows run bottom to top; the box is measured from the top.
        context.draw(image, in: CGRect(x: -box.minX, y: -(image.height - box.maxY), width: image.width, height: image.height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let fullWidth = image.width
        for y in 0..<box.height {
            let line = pixels.advanced(by: y * box.width * 4)
            let maskRow = (box.minY + y) * fullWidth + box.minX
            for x in 0..<box.width {
                let a = alpha[maskRow + x]
                let p = line.advanced(by: x * 4)
                p[0] = UInt8((Float(p[0]) * a).rounded())
                p[1] = UInt8((Float(p[1]) * a).rounded())
                p[2] = UInt8((Float(p[2]) * a).rounded())
                p[3] = UInt8((Float(p[3]) * a).rounded())
            }
        }
        return context.makeImage()
    }

}

extension NSImage {
    /// The picture as JPEG data, at `quality` from 0 to 1.
    func jpegData(quality: Double) -> Data? {
        guard let picture = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: picture).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}

extension CGImage {
    /// The picture as PNG data.
    var pngData: Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, self, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

extension NSPasteboard {
    private static let pictureDataTypes: [NSPasteboard.PasteboardType] = [
        .png, .init("public.jpeg"), .init("public.heic"), .init("com.compuserve.gif"), .init("org.webmproject.webp"), .tiff,
    ]

    private var pictureFileURL: URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]
        return (readObjects(forClasses: [NSURL.self], options: options) as? [URL])?.first
    }

    /// True when the pasteboard holds a picture: a copied or dragged image file, or picture data
    /// (copied in a browser or Preview, or a screenshot).
    var hasPicture: Bool {
        pictureFileURL != nil || availableType(from: Self.pictureDataTypes) != nil
    }

    /// The picture on the pasteboard, as a file to copy or as data to save.
    func picture() -> (file: URL?, data: Data?)? {
        if let url = pictureFileURL { return (url, nil) }
        guard let type = availableType(from: Self.pictureDataTypes), let data = data(forType: type) else { return nil }
        if type == .tiff { // copied pictures usually arrive as bulky TIFF; keep them as PNG instead
            guard let rep = NSBitmapImageRep(data: data), let png = rep.representation(using: .png, properties: [:]) else { return nil }
            return (nil, png)
        }
        return (nil, data)
    }
}
