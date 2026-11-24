import AppKit
import CoreText

/// Draws a widget's words, over its picture or on their own. It never takes clicks; the widget does.
final class TextOverlayView: NSView {
    var spec = WidgetText() {
        didSet { if spec != oldValue { needsDisplay = true } }
    }
    /// The text to draw, with its live words ("{time}") already filled in.
    var string = "" {
        didSet { if string != oldValue { needsDisplay = true } }
    }
    /// On a tile the automatic color follows the Mac's light or dark appearance; on a picture it is white.
    var onTile = false {
        didSet { if onTile != oldValue { needsDisplay = true } }
    }
    /// On clear or tinted glass, text is white, as on Apple's widgets in those styles.
    var lightText = false {
        didSet { if lightText != oldValue { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true // the automatic color on a tile is dark in light mode and light in dark mode
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let layout = Self.layout(string, spec: spec, in: bounds, onTile: onTile && !lightText) else { return }
        layout.text.draw(with: layout.rect, options: Self.drawing)
    }

    // MARK: Layout (static and pure, so the self-test can check it)

    struct Layout {
        var text: NSAttributedString
        /// Where the text is drawn, in a top-left-origin box the size of `bounds`.
        var rect: CGRect
        /// The size of the full-size lines. Lines marked "^" are drawn at `smallLineScale` of it.
        var fontSize: CGFloat
        /// The room the text itself takes up.
        var used: CGSize
    }

    static let smallLineScale: CGFloat = 0.42
    private static let drawing: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func layout(_ string: String, spec: WidgetText, in bounds: CGRect, onTile: Bool) -> Layout? {
        guard bounds.width >= 4, bounds.height >= 4,
              !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        var fontSize = CGFloat(spec.size)
        let fits = spec.size == 0
        if fits {
            // Text grows almost exactly in step with its font size, so a few rounds of "measure, then
            // scale by what's left over" land on the largest size whose lines all fit, unwrapped.
            fontSize = 100
            for _ in 0..<4 {
                let natural = measure(attributed(string, spec, fontSize, onTile, alignment: .left, wraps: false),
                                      width: .greatestFiniteMagnitude)
                guard natural.width > 0, natural.height > 0 else { return nil }
                let scale = min(bounds.width / natural.width, bounds.height / natural.height)
                fontSize = min(max(fontSize * scale, 4), 1200)
                if abs(scale - 1) < 0.01 { break }
            }
            fontSize = max(4, (fontSize * 0.985 * 2).rounded(.down) / 2) // a hair of slack, on a half point
        }

        let alignment: NSTextAlignment = spec.alignment == .leading ? .left : spec.alignment == .trailing ? .right : .center
        let text = attributed(string, spec, fontSize, onTile, alignment: alignment, wraps: !fits)
        let used = fits
            ? measure(attributed(string, spec, fontSize, onTile, alignment: .left, wraps: false), width: .greatestFiniteMagnitude)
            : measure(text, width: bounds.width)
        let height = min(used.height, bounds.height)
        let y: CGFloat
        switch spec.position {
        case .top: y = bounds.minY
        case .middle: y = bounds.midY - height / 2
        case .bottom: y = bounds.maxY - height
        }
        return Layout(text: text, rect: CGRect(x: bounds.minX, y: y, width: bounds.width, height: height),
                      fontSize: fontSize, used: used)
    }

    private static func measure(_ text: NSAttributedString, width: CGFloat) -> CGSize {
        let rect = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: drawing)
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }

    private static func attributed(_ string: String, _ spec: WidgetText, _ size: CGFloat, _ onTile: Bool,
                                   alignment: NSTextAlignment, wraps: Bool) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = wraps ? .byWordWrapping : .byClipping
        let colors = self.colors(spec, onTile: onTile)
        let result = NSMutableAttributedString()
        let lines = string.components(separatedBy: "\n")
        for (index, raw) in lines.enumerated() {
            var line = raw
            var lineSize = size
            var color = colors.main
            if line.hasPrefix("^") { // a caption line
                line.removeFirst()
                lineSize = size * smallLineScale
                color = colors.small
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(spec, size: max(1, lineSize)),
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ]
            if spec.shadow {
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
                shadow.shadowBlurRadius = max(1.5, lineSize * 0.06)
                shadow.shadowOffset = NSSize(width: 0, height: -max(0.5, lineSize * 0.02))
                attributes[.shadow] = shadow
            }
            result.append(NSAttributedString(string: index < lines.count - 1 ? line + "\n" : line, attributes: attributes))
        }
        return result
    }

    static func font(_ spec: WidgetText, size: CGFloat) -> NSFont {
        let weight: NSFont.Weight
        switch spec.weight {
        case .light: weight = .light
        case .regular: weight = .regular
        case .semibold: weight = .semibold
        case .bold: weight = .bold
        case .heavy: weight = .heavy
        }
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        var descriptor = base.fontDescriptor
        let design: NSFontDescriptor.SystemDesign?
        switch spec.face {
        case .system: design = nil
        case .rounded: design = .rounded
        case .serif: design = .serif
        case .mono: design = .monospaced
        }
        if let design = design, let designed = descriptor.withDesign(design) { descriptor = designed }
        // Digits of equal width, so a clock doesn't shuffle sideways as the time changes.
        descriptor = descriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]]])
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    /// The color for full-size lines and the quieter one for caption lines.
    private static func colors(_ spec: WidgetText, onTile: Bool) -> (main: NSColor, small: NSColor) {
        if let custom = spec.color.flatMap(color(hex:)) {
            return (custom, custom.withAlphaComponent(custom.alphaComponent * 0.8))
        }
        if onTile { return (.labelColor, .secondaryLabelColor) }
        return (.white, NSColor.white.withAlphaComponent(0.85))
    }

    /// "#RRGGBB" or "#RRGGBBAA" → a color; nil if the text isn't one of those.
    static func color(hex: String) -> NSColor? {
        var digits = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6 || digits.count == 8, let value = UInt64(digits, radix: 16) else { return nil }
        let rgba = digits.count == 6 ? (value << 8) | 0xFF : value
        return NSColor(srgbRed: CGFloat((rgba >> 24) & 0xFF) / 255, green: CGFloat((rgba >> 16) & 0xFF) / 255,
                       blue: CGFloat((rgba >> 8) & 0xFF) / 255, alpha: CGFloat(rgba & 0xFF) / 255)
    }

    /// A color → "#RRGGBB", or "#RRGGBBAA" when it is see-through.
    static func hex(_ color: NSColor) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "#FFFFFF" }
        func byte(_ component: CGFloat) -> Int { Int((min(max(component, 0), 1) * 255).rounded()) }
        let rgb = String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
        return byte(c.alphaComponent) == 255 ? rgb : rgb + String(format: "%02X", byte(c.alphaComponent))
    }
}
