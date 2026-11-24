import Foundation
import CoreGraphics

/// What happens when a widget is clicked.
enum ActionKind: String, Codable, CaseIterable, Identifiable {
    case none, app, url, file, shortcut, shell

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "Nothing"
        case .app: return "Open an App"
        case .url: return "Open a Website"
        case .file: return "Open a File or Folder"
        case .shortcut: return "Run a Shortcut"
        case .shell: return "Run a Shell Command"
        }
    }

    var symbol: String {
        switch self {
        case .none: return "nosign"
        case .app: return "app.badge"
        case .url: return "globe"
        case .file: return "folder"
        case .shortcut: return "square.stack.3d.up"
        case .shell: return "terminal"
        }
    }
}

struct WidgetAction: Codable, Equatable {
    var kind: ActionKind = .none
    /// App path, URL, file path, shortcut name, or shell command, depending on `kind`.
    var target: String = ""

    /// What a click does, in a few words ("Opens Notes"). Read out by VoiceOver.
    var summary: String {
        let target = self.target.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .none:
            return "No action yet"
        case .app:
            let name = ((target as NSString).lastPathComponent as NSString).deletingPathExtension
            return name.isEmpty ? "Opens an app" : "Opens \(name)"
        case .url:
            return target.isEmpty ? "Opens a website" : "Opens \(target)"
        case .file:
            return target.isEmpty ? "Opens a file" : "Opens \((target as NSString).lastPathComponent)"
        case .shortcut:
            return target.isEmpty ? "Runs a shortcut" : "Runs the shortcut \(target)"
        case .shell:
            return "Runs a shell command"
        }
    }
}

/// Where the widget window lives in the window stack.
enum WidgetLayer: String, Codable, CaseIterable, Identifiable {
    case desktop, floating
    var id: String { rawValue }
    var title: String { self == .desktop ? "On the Desktop" : "Always on Top" }
}

enum ImageFit: String, Codable, CaseIterable, Identifiable {
    case fit, fill
    var id: String { rawValue }
    var title: String { self == .fit ? "Fit" : "Fill" }
}

/// What sits behind the picture.
enum WidgetStyle: String, Codable, CaseIterable, Identifiable {
    case plain, glass, clearGlass, frosted

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plain: return "Picture Only"
        case .glass: return "Liquid Glass"
        case .clearGlass: return "Clear Glass"
        case .frosted: return "Frosted"
        }
    }

    /// Tile styles draw an upright rounded tile and put the picture on it.
    var isTile: Bool { self != .plain }
}

enum TextFace: String, Codable, CaseIterable, Identifiable {
    case system, rounded, serif, mono
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "Standard"
        case .rounded: return "Rounded"
        case .serif: return "Serif"
        case .mono: return "Mono"
        }
    }
}

enum TextWeight: String, Codable, CaseIterable, Identifiable {
    case light, regular, semibold, bold, heavy
    var id: String { rawValue }
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

enum TextAlign: String, Codable, CaseIterable, Identifiable {
    case leading, center, trailing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .leading: return "Left"
        case .center: return "Center"
        case .trailing: return "Right"
        }
    }
    var symbol: String {
        switch self {
        case .leading: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .trailing: return "text.alignright"
        }
    }
}

enum TextPosition: String, Codable, CaseIterable, Identifiable {
    case top, middle, bottom
    var id: String { rawValue }
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// Words on a widget. They can stand alone (a clock, a label) or sit over the picture (a caption).
struct WidgetText: Codable, Equatable {
    static let sizeRange: ClosedRange<Double> = 6...600

    /// What to show. Words in braces are filled in live: "{time}", "{weekday}", "{battery}".
    /// A line that starts with "^" is drawn smaller, as a caption for the lines around it.
    var content = ""
    var face: TextFace = .rounded
    var weight: TextWeight = .bold
    /// Point size. Zero means "as large as fits the widget".
    var size: Double = 0
    /// "#RRGGBB" or "#RRGGBBAA". Nil picks a color that suits the widget: the system's label color
    /// on a tile (dark or light with the Mac's appearance), white on a bare picture.
    var color: String?
    var alignment: TextAlign = .center
    var position: TextPosition = .middle
    var shadow = true

    var isEmpty: Bool { content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    init() {}

    init(_ content: String) { self.content = content }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WidgetText()
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? d.content
        face = try c.decodeIfPresent(TextFace.self, forKey: .face) ?? d.face
        weight = try c.decodeIfPresent(TextWeight.self, forKey: .weight) ?? d.weight
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size
        color = try c.decodeIfPresent(String.self, forKey: .color)
        alignment = try c.decodeIfPresent(TextAlign.self, forKey: .alignment) ?? d.alignment
        position = try c.decodeIfPresent(TextPosition.self, forKey: .position) ?? d.position
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? d.shadow
    }
}

/// What a widget is: a picture and words (the usual kind), or the Spotify player.
enum WidgetKind: String, Codable {
    case standard, nowPlaying
}

/// What Remove Background did to a widget's picture, so the background can be put back, or the cut
/// redone, at any time.
struct Cutout: Codable, Equatable {
    /// The photo the subject was cut from (a file in Decal's Images folder).
    var original: String
    /// Where the subject sits in that photo, as fractions of its width and height (y up).
    var crop: CGRect
    /// How many subjects the photo has.
    var subjects = 1
    /// True when only the largest of several subjects was kept.
    var mainOnly = false
}

struct Widget: Codable, Identifiable, Equatable {
    static let minSide: Double = 32
    static let maxSide: Double = 2400

    var id = UUID()
    var name = "New Widget"
    /// File name inside the app's Images folder. Nil means "use the target app's icon or a placeholder".
    var imageFile: String?
    var x: Double = 200
    var y: Double = 200
    var width: Double = 160
    var height: Double = 160
    var cornerRadius: Double = 18
    var opacity: Double = 1
    var shadow = true
    var fit: ImageFit = .fit
    var layer: WidgetLayer = .desktop
    var action = WidgetAction()
    var style: WidgetStyle = .plain
    /// Space between a tile's edge and its picture. Tile styles only.
    var padding: Double = 14
    /// Degrees, clockwise.
    var rotation: Double = 0
    /// Shows the picture as in a mirror (left and right swapped).
    var mirrored = false
    var text = WidgetText()
    /// Set while the picture is a cut-out made by Remove Background.
    var cutout: Cutout?
    var kind: WidgetKind = .standard
    /// Set while the widget's display is gone (unplugged, or the lid closed): its own place, kept so it can
    /// go back when the display returns. Meanwhile it waits on another screen.
    var away: Away?

    /// Apple's own widget metrics on macOS 26 (small and medium read from the system log; large follows the grid).
    static let appleCornerRadius: Double = 28
    static let appleSizes: [(name: String, width: Double, height: Double)] = [
        ("Small", 164, 164), ("Medium", 344, 164), ("Large", 344, 344),
    ]

    /// A widget made of words alone: no picture of its own, so none is borrowed and no placeholder is shown.
    var isTextOnly: Bool { kind == .standard && imageFile == nil && !text.isEmpty }

    /// True when the widget's window is exactly its saved frame: tiles stay upright, and so does a
    /// picture that isn't turned (or is turned upside down).
    var windowMatchesFrame: Bool {
        style.isTile || rotation.truncatingRemainder(dividingBy: 180) == 0
    }

    /// The window that shows this widget. A turned picture needs the bounding box of its rotated
    /// rectangle, centered on the same point; everything else uses the saved frame as is.
    var windowFrame: CGRect {
        guard !windowMatchesFrame else { return frame }
        let radians = rotation * .pi / 180
        let c = abs(cos(radians)), s = abs(sin(radians))
        // The small tolerance stops 132.00000000000003 from rounding up to 133.
        let w = (width * c + height * s - 0.001).rounded(.up)
        let h = (width * s + height * c - 0.001).rounded(.up)
        return CGRect(x: (x + width / 2 - w / 2).rounded(), y: (y + height / 2 - h / 2).rounded(), width: w, height: h)
    }

    var frame: CGRect {
        get { CGRect(x: x, y: y, width: width, height: height) }
        set {
            x = Double(newValue.origin.x)
            y = Double(newValue.origin.y)
            width = Double(newValue.size.width)
            height = Double(newValue.size.height)
        }
    }

    init() {}

    /// Whole-point frame and in-range values. macOS snaps window frames to whole points,
    /// so the saved frame must be whole too or the window and the model drift apart.
    func normalized() -> Widget {
        var w = self
        w.width = min(max(w.width.rounded(), Widget.minSide), Widget.maxSide)
        w.height = min(max(w.height.rounded(), Widget.minSide), Widget.maxSide)
        w.x = w.x.rounded()
        w.y = w.y.rounded()
        w.opacity = min(max(w.opacity, 0.1), 1)
        w.cornerRadius = max(0, w.cornerRadius)
        w.padding = min(max(w.padding, 0), 80)
        // Whole degrees, kept within a half turn either way.
        var degrees = w.rotation.truncatingRemainder(dividingBy: 360).rounded()
        if degrees > 180 { degrees -= 360 } else if degrees < -180 { degrees += 360 }
        w.rotation = degrees.isFinite ? degrees : 0
        if w.text.size != 0 {
            w.text.size = min(max(w.text.size.rounded(), WidgetText.sizeRange.lowerBound), WidgetText.sizeRange.upperBound)
        }
        return w
    }

    // Decode tolerantly so files written by older versions keep loading as fields are added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Widget()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? d.id
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        imageFile = try c.decodeIfPresent(String.self, forKey: .imageFile)
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? d.x
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? d.y
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? d.width
        height = try c.decodeIfPresent(Double.self, forKey: .height) ?? d.height
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? d.cornerRadius
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? d.shadow
        fit = try c.decodeIfPresent(ImageFit.self, forKey: .fit) ?? d.fit
        layer = try c.decodeIfPresent(WidgetLayer.self, forKey: .layer) ?? d.layer
        action = try c.decodeIfPresent(WidgetAction.self, forKey: .action) ?? d.action
        style = try c.decodeIfPresent(WidgetStyle.self, forKey: .style) ?? d.style
        padding = try c.decodeIfPresent(Double.self, forKey: .padding) ?? d.padding
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? d.rotation
        mirrored = try c.decodeIfPresent(Bool.self, forKey: .mirrored) ?? d.mirrored
        text = try c.decodeIfPresent(WidgetText.self, forKey: .text) ?? d.text
        cutout = try? c.decodeIfPresent(Cutout.self, forKey: .cutout)
        kind = (try? c.decodeIfPresent(WidgetKind.self, forKey: .kind)) ?? .standard
        away = try? c.decodeIfPresent(Away.self, forKey: .away)
    }

    /// Every picture file this widget needs kept: the one it shows, and the photo a cut-out came from.
    var files: [String] { [imageFile, cutout?.original].compactMap { $0 } }
}

/// Where a widget belongs while its display is gone.
struct Away: Codable, Equatable {
    /// Its own place, on the display that went away.
    var x: Double
    var y: Double
    /// Where it waits meanwhile. Moved from there by hand, it has a new home and stays put.
    var parkedX: Double
    var parkedY: Double
}

/// A display's frame and usable area, remembered so a widget can be put back once its display returns.
struct KnownScreen: Codable, Equatable {
    var frame: CGRect
    var visible: CGRect
}

/// A desktop picture that goes with a layout.
struct Wallpaper: Codable, Equatable {
    /// A copy Decal keeps in its Images folder. Used when present.
    var file: String?
    /// Where the picture came from, or (with no copy) a picture left where it is, such as one of Apple's.
    var path: String?
    /// What to call it, when the file name says nothing useful ("Black").
    var label: String?
    /// One of Apple's moving or dynamic wallpapers, which apps can't switch to: switching to the layout
    /// leaves the wallpaper as it is.
    var systemOnly = false

    init(file: String? = nil, path: String? = nil, label: String? = nil, systemOnly: Bool = false) {
        self.file = file
        self.path = path
        self.label = label
        self.systemOnly = systemOnly
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        file = try c.decodeIfPresent(String.self, forKey: .file)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        systemOnly = try c.decodeIfPresent(Bool.self, forKey: .systemOnly) ?? false
    }
}

/// A desktop (Space), by the ID macOS keeps for it in the Dock's list (com.apple.spaces).
struct DesktopID: Codable, Hashable {
    /// The display the desktop belongs to: "Main", or the display's own ID when it has desktops of its own.
    var display: String
    /// The desktop's uuid in that list. The first desktop's is often empty.
    var uuid: String
}

/// Where a layout shows.
enum ShowOn: Codable, Equatable {
    case allDesktops
    /// One desktop. Nil while Decal can't tell desktops apart; it then asks once per desktop after a restart.
    case oneDesktop(DesktopID?)

    var isOneDesktop: Bool {
        if case .oneDesktop = self { return true }
        return false
    }

    private enum CodingKeys: String, CodingKey { case kind, desktop }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if try c.decodeIfPresent(String.self, forKey: .kind) == "oneDesktop" {
            self = .oneDesktop(try c.decodeIfPresent(DesktopID.self, forKey: .desktop))
        } else {
            self = .allDesktops
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .allDesktops:
            try c.encode("allDesktops", forKey: .kind)
        case .oneDesktop(let desktop):
            try c.encode("oneDesktop", forKey: .kind)
            try c.encodeIfPresent(desktop, forKey: .desktop)
        }
    }
}

/// A set of widgets shown together, with the wallpaper that goes with them.
struct Layout: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = "Layout"
    var widgets: [Widget] = []
    /// Nil leaves the wallpaper as it is when switching to this layout.
    var wallpaper: Wallpaper?
    var showOn = ShowOn.allDesktops

    init(name: String = "Layout", widgets: [Widget] = [], wallpaper: Wallpaper? = nil) {
        self.name = name
        self.widgets = widgets
        self.wallpaper = wallpaper
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Layout"
        widgets = try c.decodeIfPresent([Widget].self, forKey: .widgets) ?? []
        wallpaper = try? c.decodeIfPresent(Wallpaper.self, forKey: .wallpaper)
        showOn = (try? c.decodeIfPresent(ShowOn.self, forKey: .showOn)) ?? .allDesktops
    }
}
