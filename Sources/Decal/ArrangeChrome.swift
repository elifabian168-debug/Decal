import AppKit

/// One of the grab points on a selected widget.
enum Handle: Equatable {
    /// `sx`, `sy` are -1, 0 or 1. A corner has both and scales in proportion; a side has one and stretches.
    case resize(sx: Int, sy: Int)
    case rotate
}

/// Where a selected widget's handles sit. Used both to draw them and to work out which one was grabbed,
/// so the two can never disagree. Everything is in the same coordinates as the box it is given.
struct HandleLayout {
    static let rotateDistance: CGFloat = 30 // from the box's edge to the rotate handle's centre
    static let minSideForPill: CGFloat = 56 // shorter sides get no pill, so handles never crowd each other

    let box: OrientedBox
    /// The rotate handle hangs below the box, or above it when there is no room below on screen.
    let rotateBelow: Bool

    init(box: OrientedBox, visible: CGRect) {
        self.box = box
        let below = box.point(0, -(box.size.height / 2 + Self.rotateDistance))
        rotateBelow = visible.insetBy(dx: 14, dy: 14).contains(below)
    }

    /// Corners first, so a corner wins where it meets a side.
    var resizeHandles: [Handle] {
        var list: [Handle] = [.resize(sx: -1, sy: -1), .resize(sx: 1, sy: -1), .resize(sx: 1, sy: 1), .resize(sx: -1, sy: 1)]
        if box.size.height >= Self.minSideForPill { list += [.resize(sx: -1, sy: 0), .resize(sx: 1, sy: 0)] }
        if box.size.width >= Self.minSideForPill { list += [.resize(sx: 0, sy: -1), .resize(sx: 0, sy: 1)] }
        return list
    }

    func position(of handle: Handle) -> CGPoint {
        switch handle {
        case .rotate:
            let reach = box.size.height / 2 + Self.rotateDistance
            return box.point(0, rotateBelow ? -reach : reach)
        case .resize(let sx, let sy):
            return box.point(CGFloat(sx) * box.size.width / 2, CGFloat(sy) * box.size.height / 2)
        }
    }

    func handle(at point: CGPoint) -> Handle? {
        let rotate = position(of: .rotate)
        if hypot(point.x - rotate.x, point.y - rotate.y) <= 15 { return .rotate }
        let local = box.local(point)
        for handle in resizeHandles {
            guard case .resize(let sx, let sy) = handle else { continue }
            let hx = CGFloat(sx) * box.size.width / 2, hy = CGFloat(sy) * box.size.height / 2
            let hit: Bool
            if sx != 0 && sy != 0 {
                hit = hypot(local.x - hx, local.y - hy) <= 13
            } else if sx != 0 {
                hit = abs(local.x - hx) <= 9 && abs(local.y) <= 18
            } else {
                hit = abs(local.y - hy) <= 9 && abs(local.x) <= 18
            }
            if hit { return handle }
        }
        return nil
    }
}

/// A rounded label: a distance in points, or the size / angle readout.
private final class PillLayer: CALayer {
    private let text = CATextLayer()

    override init() {
        super.init()
        text.alignmentMode = .center
        text.foregroundColor = NSColor.white.cgColor
        addSublayer(text)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ string: String, centeredAt point: CGPoint, fill: NSColor, size: CGFloat, within limits: CGRect, scale: CGFloat) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        let textSize = (string as NSString).size(withAttributes: [.font: font])
        var frame = CGRect(x: point.x - textSize.width / 2 - 6, y: point.y - textSize.height / 2 - 2,
                           width: ceil(textSize.width) + 12, height: ceil(textSize.height) + 4)
        frame.origin.x = min(max(frame.minX, limits.minX + 4), limits.maxX - frame.width - 4) // keep it on screen
        frame.origin.y = min(max(frame.minY, limits.minY + 4), limits.maxY - frame.height - 4)
        self.frame = frame
        backgroundColor = fill.cgColor
        cornerRadius = frame.height / 2
        text.font = font
        text.fontSize = size
        text.string = string
        text.contentsScale = scale
        text.frame = CGRect(x: 6, y: 2, width: frame.width - 12, height: frame.height - 4)
        isHidden = false
    }
}

/// Draws everything that sits on top of the widgets while arranging: outlines, the selected widget's
/// handles, the box around several selected widgets, the selection rectangle being dragged out,
/// alignment guides, distance labels and the size / angle readout. It never takes clicks.
/// Built from shape layers rather than a `draw` method, so dragging only moves a few small shapes
/// instead of repainting a screen-sized picture on every mouse event.
final class ChromeView: NSView {
    struct Outline {
        var box: OrientedBox
        var selected: Bool
        var hovered: Bool
    }

    static let guideColor = NSColor(srgbRed: 1.0, green: 0.18, blue: 0.72, alpha: 1)

    private let faintGuides = CAShapeLayer() // distances that match nothing
    private let strongGuides = CAShapeLayer() // alignment lines and matched distances
    private let restOutlines = CAShapeLayer()
    private let hoverOutline = CAShapeLayer()
    private let selectedOutline = CAShapeLayer()
    private let groupOutline = CAShapeLayer() // around everything selected, when that is more than one widget
    private let marqueeShape = CAShapeLayer() // the selection rectangle being dragged out
    private let handleShapes = CAShapeLayer()
    private let rotateGlyph = CALayer()
    private let labelHost = CALayer()
    private var pills: [PillLayer] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for shape in [faintGuides, strongGuides, restOutlines, hoverOutline, selectedOutline, groupOutline, marqueeShape] {
            shape.fillColor = nil
            shape.lineWidth = 1
        }
        selectedOutline.lineWidth = 1.5
        groupOutline.lineDashPattern = [5, 4]
        handleShapes.fillColor = NSColor.white.cgColor
        handleShapes.strokeColor = NSColor.black.withAlphaComponent(0.18).cgColor
        handleShapes.lineWidth = 0.5
        handleShapes.shadowColor = NSColor.black.cgColor
        handleShapes.shadowOpacity = 0.3
        handleShapes.shadowRadius = 2
        handleShapes.shadowOffset = CGSize(width: 0, height: -1)
        rotateGlyph.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        rotateGlyph.contents = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.controlAccentColor]))
            guard let glyph = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return false }
            let size = glyph.size
            glyph.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            return true
        }
        for sublayer in [faintGuides, strongGuides, restOutlines, hoverOutline, selectedOutline, groupOutline, marqueeShape,
                         handleShapes, rotateGlyph, labelHost] {
            layer?.addSublayer(sublayer)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func outlinePath(_ boxes: [OrientedBox]) -> CGPath {
        let path = CGMutablePath()
        for box in boxes {
            path.addLines(between: box.corners)
            path.closeSubpath()
        }
        return path
    }

    /// Shows the given state. All coordinates are this view's own.
    func show(outlines: [Outline], handles: HandleLayout?, group: CGRect? = nil, marquee: CGRect? = nil,
              guides: [SnapGuide], tooltip: (text: String, at: CGPoint)?) {
        let scale = window?.backingScaleFactor ?? 2
        let accent = NSColor.controlAccentColor
        CATransaction.begin()
        CATransaction.setDisableActions(true) // follow the pointer exactly; no easing

        restOutlines.strokeColor = accent.withAlphaComponent(0.4).cgColor
        restOutlines.path = outlinePath(outlines.filter { !$0.selected && !$0.hovered }.map { $0.box })
        hoverOutline.strokeColor = accent.withAlphaComponent(0.9).cgColor
        hoverOutline.path = outlinePath(outlines.filter { !$0.selected && $0.hovered }.map { $0.box })
        selectedOutline.strokeColor = accent.cgColor
        selectedOutline.path = outlinePath(outlines.filter { $0.selected }.map { $0.box })
        groupOutline.strokeColor = accent.withAlphaComponent(0.85).cgColor
        groupOutline.path = group.map { CGPath(rect: $0, transform: nil) }
        marqueeShape.strokeColor = accent.cgColor
        marqueeShape.fillColor = accent.withAlphaComponent(0.12).cgColor
        marqueeShape.path = marquee.map { CGPath(rect: $0, transform: nil) }

        // Handles
        let shapes = CGMutablePath()
        if let layout = handles {
            let box = layout.box
            let boxAngle = atan2(box.right.dy, box.right.dx)
            for handle in layout.resizeHandles {
                guard case .resize(let sx, let sy) = handle else { continue }
                let p = layout.position(of: handle)
                if sx != 0 && sy != 0 {
                    shapes.addEllipse(in: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
                } else {
                    // A pill lying along its side of the box.
                    let turn = CGAffineTransform(translationX: p.x, y: p.y).rotated(by: boxAngle + (sx != 0 ? .pi / 2 : 0))
                    shapes.addRoundedRect(in: CGRect(x: -10, y: -3.5, width: 20, height: 7),
                                          cornerWidth: 3.5, cornerHeight: 3.5, transform: turn)
                }
            }
            let rotate = layout.position(of: .rotate)
            shapes.addEllipse(in: CGRect(x: rotate.x - 12, y: rotate.y - 12, width: 24, height: 24))
            rotateGlyph.position = rotate
            rotateGlyph.contentsScale = scale
            rotateGlyph.isHidden = false
        } else {
            rotateGlyph.isHidden = true
        }
        handleShapes.path = shapes

        // Guides: lines, then distance marks with their numbers
        let strong = CGMutablePath(), faint = CGMutablePath()
        var labels: [(text: String, at: CGPoint, fill: NSColor, size: CGFloat)] = []
        for guide in guides {
            let path = guide.kind == .line || guide.matched ? strong : faint
            path.move(to: guide.from)
            path.addLine(to: guide.to)
            guard guide.kind == .distance else { continue }
            let dx = guide.to.x - guide.from.x, dy = guide.to.y - guide.from.y
            let length = hypot(dx, dy)
            guard length > 0 else { continue }
            let across = CGVector(dx: -dy / length, dy: dx / length) // at right angles to the line
            for end in [guide.from, guide.to] { // small end ticks
                path.move(to: CGPoint(x: end.x - across.dx * 4, y: end.y - across.dy * 4))
                path.addLine(to: CGPoint(x: end.x + across.dx * 4, y: end.y + across.dy * 4))
            }
            var center = CGPoint(x: (guide.from.x + guide.to.x) / 2, y: (guide.from.y + guide.to.y) / 2)
            if length < 34 { // too short to hold the number: put the label beside the line
                center = CGPoint(x: center.x + abs(across.dx) * 20, y: center.y + abs(across.dy) * 14)
            }
            labels.append(("\(Int(guide.value.rounded()))", center,
                           guide.matched ? Self.guideColor : NSColor.black.withAlphaComponent(0.72), 10.5))
        }
        strongGuides.strokeColor = Self.guideColor.cgColor
        strongGuides.path = strong
        faintGuides.strokeColor = Self.guideColor.withAlphaComponent(0.55).cgColor
        faintGuides.path = faint
        if let tooltip = tooltip {
            labels.append((tooltip.text, tooltip.at, NSColor.black.withAlphaComponent(0.8), 11.5))
        }

        while pills.count < labels.count {
            let pill = PillLayer()
            labelHost.addSublayer(pill)
            pills.append(pill)
        }
        for (index, pill) in pills.enumerated() {
            if index < labels.count {
                let label = labels[index]
                pill.show(label.text, centeredAt: label.at, fill: label.fill, size: label.size, within: bounds, scale: scale)
            } else {
                pill.isHidden = true
            }
        }
        CATransaction.commit()
    }
}
