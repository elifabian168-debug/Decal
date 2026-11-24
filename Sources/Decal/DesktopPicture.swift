import AppKit
import ImageIO

/// How Apple's own widgets look on this Mac: System Settings › Appearance › Icon & widget style.
enum SystemWidgetStyle: Equatable {
    case standard, dark
    case clear(dark: Bool)
    case tinted(dark: Bool)

    /// Reads the setting. `darkMode` decides the "Automatic" variants.
    static func current(darkMode: Bool) -> SystemWidgetStyle {
        let theme = UserDefaults.standard.string(forKey: "AppleIconAppearanceTheme") ?? ""
        let dark = theme.hasSuffix("Dark") || (!theme.hasSuffix("Light") && darkMode)
        if theme.hasPrefix("Clear") { return .clear(dark: dark) }
        if theme.hasPrefix("Tinted") { return .tinted(dark: dark) }
        if theme.hasSuffix("Dark") { return .dark }
        return .standard
    }

    var title: String {
        switch self {
        case .standard: return "Default"
        case .dark: return "Dark"
        case .clear(let dark): return dark ? "Clear (dark)" : "Clear (light)"
        case .tinted(let dark): return dark ? "Tinted (dark)" : "Tinted (light)"
        }
    }

    /// The color chosen for Tinted widgets.
    static var tintColor: NSColor {
        switch UserDefaults.standard.string(forKey: "AppleIconAppearanceTintColor")?.lowercased() ?? "" {
        case "graphite": return .systemGray
        case "red": return .systemRed
        case "orange": return .systemOrange
        case "yellow": return .systemYellow
        case "green": return .systemGreen
        case "blue": return .systemBlue
        case "purple": return .systemPurple
        case "pink": return .systemPink
        default: return .controlAccentColor
        }
    }
}

/// The glass a tile is made of, worked out from the widget's style and the Mac's widget style.
struct GlassLook: Equatable {
    /// Clear glass shows the wallpaper through it; regular glass is milkier.
    var clear: Bool
    var tint: NSColor?
    /// How bright the thin edge catching the light is (0 to 1).
    var rim: CGFloat
    /// Text on it reads best in white.
    var lightText: Bool

    /// Liquid Glass copies the look of Apple's widgets as set on this Mac; Clear Glass is always clear.
    static func make(for style: WidgetStyle, system: SystemWidgetStyle, darkMode: Bool) -> GlassLook {
        if style == .clearGlass { return GlassLook(clear: true, tint: nil, rim: 0.7, lightText: true) }
        switch system {
        case .clear(let dark):
            return dark
                ? GlassLook(clear: true, tint: NSColor.black.withAlphaComponent(0.25), rim: 0.6, lightText: true)
                : GlassLook(clear: true, tint: NSColor.white.withAlphaComponent(0.16), rim: 0.8, lightText: true)
        case .tinted(let dark):
            return GlassLook(clear: true, tint: SystemWidgetStyle.tintColor.withAlphaComponent(dark ? 0.35 : 0.28), rim: 0.6, lightText: true)
        case .dark:
            return GlassLook(clear: false, tint: NSColor.black.withAlphaComponent(0.35), rim: 0.4, lightText: true)
        case .standard:
            return GlassLook(clear: false, tint: nil, rim: 0.5, lightText: darkMode)
        }
    }
}

/// The wallpaper of each screen, drawn the way macOS draws it. A glass tile puts the slice of it that is
/// behind the tile inside its own window, so the glass can bend and blur the real wallpaper the way
/// Apple's widgets do. (Glass in a desktop-level window otherwise only gets a flat, washed-out backdrop.)
final class DesktopPicture {
    static let shared = DesktopPicture()
    static let didChange = Notification.Name("DecalDesktopPictureDidChange")

    struct Backdrop {
        let image: CGImage
        /// The screen the image covers, in screen coordinates.
        let screenFrame: CGRect

        /// The part of the image behind `rect` (screen coordinates), in the image's unit space, which
        /// counts up from the bottom like the screen.
        func unitRect(for rect: CGRect) -> CGRect {
            CGRect(x: (rect.minX - screenFrame.minX) / screenFrame.width, y: (rect.minY - screenFrame.minY) / screenFrame.height,
                   width: rect.width / screenFrame.width, height: rect.height / screenFrame.height)
        }
    }

    struct Screen {
        var frame: CGRect
        var scale: CGFloat
        var url: URL?
        var options: [NSWorkspace.DesktopImageOptionKey: Any]
    }

    /// The screens and what each shows. Replaceable, so the self-test can use a picture of its own.
    var screens: () -> [Screen] = {
        NSScreen.screens.map { screen in
            Screen(frame: screen.frame, scale: screen.backingScaleFactor,
                   url: NSWorkspace.shared.desktopImageURL(for: screen),
                   options: NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:])
        }
    }

    private(set) var backdrops: [Backdrop] = []
    private(set) var systemStyle = SystemWidgetStyle.standard
    private var signature = ""
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    private init() {}

    /// The backdrop of the screen showing most of `rect`, if its wallpaper is a still picture.
    func backdrop(for rect: CGRect) -> Backdrop? {
        func shared(_ backdrop: Backdrop) -> CGFloat {
            let overlap = backdrop.screenFrame.intersection(rect)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        return backdrops.filter { shared($0) > 0 }.max { shared($0) < shared($1) }
    }

    /// While on, checks every few seconds whether the wallpaper or the widget style changed (macOS
    /// announces neither), and also right after the Mac wakes or switches desktops.
    func setWatching(_ on: Bool) {
        guard on != (timer != nil) else { return }
        if on {
            refresh()
            let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
            timer.tolerance = 1
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            let workspace = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
                observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
            }
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        } else {
            timer?.invalidate()
            timer = nil
            observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
            observers = []
        }
    }

    /// Reads the wallpapers and the widget style again, redraws whatever changed, and tells the widgets.
    func refresh() {
        let darkMode = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let style = SystemWidgetStyle.current(darkMode: darkMode)
        let list = screens()
        // For a solid color (or a moving wallpaper) macOS only names a stand-in file; look up the real choice.
        let choice = list.contains { $0.url.map(SystemWallpaper.isStandIn) ?? false } ? SystemWallpaper.read() : nil
        let marks = list.map { screen -> String in
            let modified = (screen.url.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]) }?.contentModificationDate)
                .map { "\($0.timeIntervalSince1970)" } ?? ""
            let options = screen.options.map { "\($0.key.rawValue)=\($0.value)" }.sorted().joined(separator: ",")
            return "\(screen.frame)|\(screen.scale)|\(screen.url?.path ?? "")|\(modified)|\(options)|\(choice?.signature ?? "")"
        }
        let newSignature = marks.joined(separator: ";") + "|\(style)"
        guard newSignature != signature else { return }
        signature = newSignature
        systemStyle = style
        backdrops = list.compactMap { screen in
            guard var url = screen.url else { return nil }
            if SystemWallpaper.isStandIn(url) {
                guard let choice = choice, choice.isColor else { return nil } // a moving wallpaper: nothing to copy
                if let name = choice.colorName, let picture = SystemWallpaper.picture(forColor: name) {
                    url = picture
                } else if let rgb = choice.colorComponents, let image = Self.solid(rgb) {
                    return Backdrop(image: image, screenFrame: screen.frame)
                } else {
                    return nil
                }
            }
            guard let image = Self.render(url, options: screen.options, size: screen.frame.size, scale: screen.scale) else { return nil }
            return Backdrop(image: image, screenFrame: screen.frame)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// A small image of one color; any slice of it is that color.
    private static func solid(_ rgb: [Double]) -> CGImage? {
        guard rgb.count >= 3,
              let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return context.makeImage()
    }

    /// The wallpaper as macOS lays it on a screen of `size` points. Nil for anything that isn't a single
    /// still picture (a dynamic or aerial wallpaper keeps changing, so a copy would soon be out of step).
    static func render(_ url: URL, options: [NSWorkspace.DesktopImageOptionKey: Any], size: CGSize, scale: CGFloat) -> CGImage? {
        guard size.width > 0, size.height > 0,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var imageWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              var imageHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              imageWidth > 0, imageHeight > 0 else { return nil }
        if (5...8).contains((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) {
            swap(&imageWidth, &imageHeight) // taken on its side
        }
        // At most 4096 pixels across: plenty for a blurred backdrop, and kind to memory.
        let pixelScale = min(scale, 4096 / max(size.width, size.height))
        let width = Int((size.width * pixelScale).rounded()), height = Int((size.height * pixelScale).rounded())
        let scaling = (options[.imageScaling] as? NSNumber)?.intValue ?? Int(NSImageScaling.scaleProportionallyUpOrDown.rawValue)
        let clips = (options[.allowClipping] as? NSNumber)?.boolValue ?? true
        var drawn: CGRect
        switch scaling {
        case Int(NSImageScaling.scaleAxesIndependently.rawValue):
            drawn = CGRect(x: 0, y: 0, width: width, height: height)
        case Int(NSImageScaling.scaleProportionallyUpOrDown.rawValue), Int(NSImageScaling.scaleProportionallyDown.rawValue):
            let sx = Double(width) / imageWidth, sy = Double(height) / imageHeight
            let s = clips ? max(sx, sy) : min(sx, sy)
            let w = imageWidth * s, h = imageHeight * s
            drawn = CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h)
        default:
            return nil // centered or tiled at the picture's own size: rare, and not worth guessing at
        }
        let decodeSize = Int(max(drawn.width, drawn.height).rounded(.up))
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, decodeSize),
        ]
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let fill = (options[.fillColor] as? NSColor)?.usingColorSpace(.sRGB) ?? .black
        context.setFillColor(fill.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(picture, in: drawn)
        return context.makeImage()
    }
}
