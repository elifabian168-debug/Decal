import AppKit

/// What System Settings set as the desktop picture, read (never written) from macOS's own wallpaper
/// settings. Needed because for a solid color, or one of Apple's moving or dynamic wallpapers, the usual
/// answer to "which picture is on the desktop?" is only a stand-in: the file of Apple's default wallpaper.
/// Putting that stand-in back on would replace, say, black with Apple's default landscape.
enum SystemWallpaper {
    struct Choice: Equatable {
        /// "com.apple.wallpaper.choice.color", "….aerials", "….image" and so on.
        var provider: String
        /// One of Apple's named colors ("black", "spaceGray").
        var colorName: String?
        /// A color picked with the color picker: red, green and blue, 0 to 1.
        var colorComponents: [Double]?
        var lastSet: Date?
        /// Changes whenever a different wallpaper is chosen.
        var signature: String

        var isColor: Bool { provider.hasSuffix(".color") }

        /// "Black", "Space Gray", or what kind of Apple wallpaper it is.
        var title: String {
            if let name = colorName { return SystemWallpaper.displayName(name) }
            if isColor { return "a color of your own" }
            let kind = provider.lowercased()
            if kind.contains("aerial") { return "one of Apple's moving (Aerial) wallpapers" }
            if kind.contains("dynamic") { return "one of Apple's dynamic wallpapers" }
            if kind.contains("photo") || kind.contains("shuffle") { return "a Photos wallpaper" }
            return "one of Apple's wallpapers"
        }
    }

    /// What macOS reports as the wallpaper when it isn't a picture file.
    static let standInPath = "/System/Library/CoreServices/DefaultDesktop.heic"

    static func isStandIn(_ url: URL) -> Bool {
        url.path == standInPath || url.resolvingSymlinksInPath().path.hasPrefix("/System/Library/Wallpapers/.default/")
    }

    static var storeURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    }

    /// Reads the choice. Replaceable, so the self-test can pretend.
    static var read: () -> Choice? = { latest(in: storeURL) }

    /// The desktop choice set most recently anywhere in the store: for all desktops, one display, or one
    /// desktop (Space). Nil if the store can't be read.
    static func latest(in url: URL) -> Choice? {
        guard let data = try? Data(contentsOf: url),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return nil }
        var best: Choice?
        func visit(_ node: Any) {
            if let dictionary = node as? [String: Any] {
                if let desktop = dictionary["Desktop"] as? [String: Any], let choice = parse(desktop),
                   (choice.lastSet ?? .distantPast) >= (best?.lastSet ?? .distantPast) || best == nil {
                    best = choice
                }
                dictionary.values.forEach(visit)
            } else if let array = node as? [Any] {
                array.forEach(visit)
            }
        }
        visit(root)
        return best
    }

    private static func parse(_ desktop: [String: Any]) -> Choice? {
        guard let content = desktop["Content"] as? [String: Any],
              let choices = content["Choices"] as? [[String: Any]], let first = choices.first,
              let provider = first["Provider"] as? String else { return nil }
        let lastSet = desktop["LastSet"] as? Date
        let raw = first["Configuration"] as? Data
        let configuration = raw.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) }
        var name: String?
        var components: [Double]?
        if provider.hasSuffix(".color"), let settings = configuration as? [String: Any] {
            name = (settings["systemColor"] as? [String: Any])?.keys.sorted().first
            components = findComponents(in: settings)
        }
        let files = (first["Files"] as? [Any]).map { "\($0)" } ?? ""
        let signature = [provider, raw?.base64EncodedString() ?? "", files, lastSet.map { "\($0.timeIntervalSince1970)" } ?? ""]
            .joined(separator: "|")
        return Choice(provider: provider, colorName: name, colorComponents: components, lastSet: lastSet, signature: signature)
    }

    /// The first list of three or four numbers called "components", wherever it is.
    private static func findComponents(in node: Any) -> [Double]? {
        if let dictionary = node as? [String: Any] {
            if let numbers = dictionary["components"] as? [NSNumber], (3...4).contains(numbers.count) {
                return numbers.prefix(3).map { $0.doubleValue }
            }
            for value in dictionary.values { if let found = findComponents(in: value) { return found } }
        } else if let array = node as? [Any] {
            for value in array { if let found = findComponents(in: value) { return found } }
        }
        return nil
    }

    // MARK: Apple's colors

    static let solidColorsFolder = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Solid Colors", isDirectory: true)

    /// Apple's own picture of one of its named colors ("black" → Black.png).
    static func picture(forColor name: String) -> URL? {
        let wanted = simplified(name)
        return colors().first { simplified($0.name) == wanted }?.url
    }

    /// Apple's solid colors, by name, as shipped with macOS.
    static func colors() -> [(name: String, url: URL)] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: solidColorsFolder.path)) ?? []
        return files.filter { !$0.hasPrefix(".") }.sorted().map { file in
            ((file as NSString).deletingPathExtension, solidColorsFolder.appendingPathComponent(file))
        }
    }

    private static func simplified(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// "spaceGray" → "Space Gray".
    static func displayName(_ name: String) -> String {
        var words: [String] = []
        var current = ""
        for character in name {
            if (character.isUppercase && !current.isEmpty) || character == " " || character == "_" {
                if !current.isEmpty { words.append(current) }
                current = character == " " || character == "_" ? "" : String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// A small solid PNG of a color, for a color picked with the color picker.
    static func solidPNG(_ rgb: [Double]) -> Data? { solidImage(rgb, side: 16)?.pngData }

    /// A square of one color (red, green and blue from 0 to 1), `side` pixels across.
    static func solidImage(_ rgb: [Double], side: Int) -> CGImage? {
        guard rgb.count >= 3,
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }
}
