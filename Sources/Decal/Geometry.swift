import CoreGraphics
import Foundation

/// A rectangle turned about its centre: the shape of a widget's own box on screen.
struct OrientedBox: Equatable {
    var center: CGPoint
    var size: CGSize
    /// Clockwise degrees, as saved in the widget.
    var degrees: Double

    /// AppKit angles grow counter-clockwise, so the saved clockwise angle is negated.
    private var angle: CGFloat { CGFloat(-degrees * .pi / 180) }

    /// Unit vectors along the box's own "right" and "up", in screen space.
    var right: CGVector { CGVector(dx: cos(angle), dy: sin(angle)) }
    var up: CGVector { CGVector(dx: -sin(angle), dy: cos(angle)) }

    /// A point given in the box's own axes (origin at its centre) → screen space.
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: center.x + x * right.dx + y * up.dx, y: center.y + x * right.dy + y * up.dy)
    }

    /// A screen point → the box's own axes (origin at its centre).
    func local(_ p: CGPoint) -> CGPoint {
        let dx = p.x - center.x, dy = p.y - center.y
        return CGPoint(x: dx * right.dx + dy * right.dy, y: dx * up.dx + dy * up.dy)
    }

    /// Corners in order: bottom-left, bottom-right, top-right, top-left (in the box's own sense).
    var corners: [CGPoint] {
        let w = size.width / 2, h = size.height / 2
        return [point(-w, -h), point(w, -h), point(w, h), point(-w, h)]
    }

    /// The upright rectangle that just encloses the turned box.
    var bounds: CGRect {
        let c = abs(cos(angle)), s = abs(sin(angle))
        let w = size.width * c + size.height * s
        let h = size.width * s + size.height * c
        return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
    }

    func contains(_ p: CGPoint, outset: CGFloat = 0) -> Bool {
        let l = local(p)
        return abs(l.x) <= size.width / 2 + outset && abs(l.y) <= size.height / 2 + outset
    }

    func offset(by delta: CGVector) -> OrientedBox {
        var copy = self
        copy.center = CGPoint(x: center.x + delta.dx, y: center.y + delta.dy)
        return copy
    }
}

/// The arithmetic behind dragging a handle. Pure functions, so the self-test can check them directly.
enum ArrangeMath {
    /// Resizes `box` by dragging the handle on side `sx`/`sy` (-1, 0 or 1 each; a corner has both) by
    /// `delta` in screen space. The opposite side or corner stays where it is unless `fromCenter` is set.
    static func resize(_ box: OrientedBox, sx: Int, sy: Int, by delta: CGVector,
                       proportional: Bool, fromCenter: Bool,
                       minSide: CGFloat, maxSide: CGFloat) -> OrientedBox {
        let alongRight = delta.dx * box.right.dx + delta.dy * box.right.dy
        let alongUp = delta.dx * box.up.dx + delta.dy * box.up.dy
        let reach: CGFloat = fromCenter ? 2 : 1
        let w0 = box.size.width, h0 = box.size.height
        var w = w0, h = h0
        if sx != 0 { w += reach * CGFloat(sx) * alongRight }
        if sy != 0 { h += reach * CGFloat(sy) * alongUp }
        if sx != 0 && sy != 0 && proportional && w0 > 0 && h0 > 0 {
            var scale = max(w / w0, h / h0) // follow whichever direction is pulled further
            scale = max(scale, minSide / min(w0, h0))
            scale = min(scale, maxSide / max(w0, h0))
            w = w0 * scale
            h = h0 * scale
        } else {
            w = min(max(w, minSide), maxSide)
            h = min(max(h, minSide), maxSide)
        }
        var result = box
        result.size = CGSize(width: w, height: h)
        if !fromCenter {
            // Slide the centre half of the growth toward the dragged side, so the far side stays put.
            result.center = box.point(CGFloat(sx) * (w - w0) / 2, CGFloat(sy) * (h - h0) / 2)
        }
        return result
    }

    /// The clockwise angle after the pointer sweeps from `from` to `to` around `center`.
    static func rotation(start: Double, center: CGPoint, from: CGPoint, to: CGPoint) -> Double {
        let a0 = atan2(from.y - center.y, from.x - center.x)
        let a1 = atan2(to.y - center.y, to.x - center.x)
        return start - Double(a1 - a0) * 180 / .pi // screen angles grow counter-clockwise
    }

    /// Rotation snapping: with `steps` every 15°; otherwise a gentle pull toward each 45° within 3°.
    static func snappedAngle(_ degrees: Double, steps: Bool) -> Double {
        if steps { return (degrees / 15).rounded() * 15 }
        let nearest = (degrees / 45).rounded() * 45
        return abs(degrees - nearest) <= 3 ? nearest : degrees
    }
}

extension Widget {
    /// The widget's own box on screen. A tile stays upright (only its picture turns); a bare picture
    /// turns as a whole.
    var box: OrientedBox {
        get {
            OrientedBox(center: CGPoint(x: x + width / 2, y: y + height / 2),
                        size: CGSize(width: width, height: height),
                        degrees: style.isTile ? 0 : rotation)
        }
        set {
            width = Double(newValue.size.width)
            height = Double(newValue.size.height)
            x = Double(newValue.center.x) - width / 2
            y = Double(newValue.center.y) - height / 2
        }
    }

    /// The upright rectangle enclosing the widget as drawn, exact (not rounded to whole points).
    var boundingBox: CGRect { box.bounds }
}

extension CGRect {
    /// How much of this rectangle `other` covers, in square points (0 when they don't meet).
    func overlapArea(with other: CGRect) -> CGFloat {
        let overlap = intersection(other)
        return overlap.isNull ? 0 : overlap.width * overlap.height
    }
}

extension Sequence {
    /// The element whose frame covers the most of `rect` (the first such, on a tie). With none covering it at all,
    /// that's simply the first element.
    func mostOverlapping(_ rect: CGRect, frame: (Element) -> CGRect) -> Element? {
        self.max { frame($0).overlapArea(with: rect) < frame($1).overlapArea(with: rect) }
    }
}
