import CoreGraphics
import Foundation

/// A line or measurement drawn while dragging.
struct SnapGuide: Equatable {
    enum Kind: Equatable { case line, distance }
    var kind: Kind
    var from: CGPoint
    var to: CGPoint
    /// Points between the two ends (distance guides only).
    var value: CGFloat = 0
    /// True when this distance equals another gap on screen, or marks a matched size.
    var matched = false
}

/// Works out what a dragged widget should line up with. Pure geometry in screen coordinates,
/// so the self-test can check it without any windows.
struct SnapEngine {
    /// Everything the dragged widget can line up with: the other widgets and Apple's widgets.
    var targets: [CGRect] = []
    var screen: CGRect
    var visible: CGRect
    /// How close (in points) something must be before it pulls the widget into line.
    var threshold: CGFloat = 6
    /// The distance to a screen edge is shown only when the widget is this close to it.
    var edgeRange: CGFloat = 240

    private enum Axis { case x, y }
    private struct Candidate { var delta: CGFloat; var rank: Int }

    private func lo(_ r: CGRect, _ a: Axis) -> CGFloat { a == .x ? r.minX : r.minY }
    private func hi(_ r: CGRect, _ a: Axis) -> CGFloat { a == .x ? r.maxX : r.maxY }
    private func mid(_ r: CGRect, _ a: Axis) -> CGFloat { a == .x ? r.midX : r.midY }
    private func other(_ a: Axis) -> Axis { a == .x ? .y : .x }

    /// How much two rects overlap on the other axis. Objects side by side overlap there.
    private func crossOverlap(_ r: CGRect, _ t: CGRect, _ a: Axis) -> CGFloat {
        let b = other(a)
        return min(hi(r, b), hi(t, b)) - max(lo(r, b), lo(t, b))
    }

    /// The nearest target in line with the rect, entirely before or after it along the axis.
    private func neighbor(of r: CGRect, _ a: Axis, after: Bool) -> CGRect? {
        let inLine = targets.filter { crossOverlap(r, $0, a) > 1 }
        if after {
            return inLine.filter { lo($0, a) >= hi(r, a) - threshold }.min { lo($0, a) < lo($1, a) }
        }
        return inLine.filter { hi($0, a) <= lo(r, a) + threshold }.max { hi($0, a) < hi($1, a) }
    }

    /// Gaps that already exist between objects in line with each other, such as the space between
    /// two of Apple's widgets. Matching them keeps a layout evenly spaced.
    private func knownGaps(_ a: Axis) -> [CGFloat] {
        var gaps: [CGFloat] = []
        for (index, first) in targets.enumerated() {
            for second in targets[(index + 1)...] where crossOverlap(first, second, a) > 1 {
                let gap = max(lo(first, a), lo(second, a)) - min(hi(first, a), hi(second, a))
                if gap > 0.5, gap <= 240, !gaps.contains(where: { abs($0 - gap) < 0.5 }) { gaps.append(gap) }
            }
        }
        return gaps
    }

    private func best(_ candidates: [Candidate]) -> CGFloat? {
        candidates.filter { abs($0.delta) <= threshold }
            .min { abs($0.delta) != abs($1.delta) ? abs($0.delta) < abs($1.delta) : $0.rank < $1.rank }?
            .delta
    }

    // MARK: Moving

    struct MoveResult: Equatable {
        var offset: CGVector
        var guides: [SnapGuide]
    }

    /// The nudge that brings `rect` into line with something nearby, and the guides to show there.
    func move(_ rect: CGRect) -> MoveResult {
        let offset = CGVector(dx: moveOffset(rect, .x), dy: moveOffset(rect, .y))
        return MoveResult(offset: offset, guides: guides(for: rect.offsetBy(dx: offset.dx, dy: offset.dy)))
    }

    private func moveOffset(_ r: CGRect, _ a: Axis) -> CGFloat {
        var candidates = [Candidate(delta: mid(screen, a) - mid(r, a), rank: 0),
                          Candidate(delta: lo(visible, a) - lo(r, a), rank: 1),
                          Candidate(delta: hi(visible, a) - hi(r, a), rank: 1)]
        for t in targets {
            candidates += [Candidate(delta: lo(t, a) - lo(r, a), rank: 1), // same edges
                           Candidate(delta: hi(t, a) - hi(r, a), rank: 1),
                           Candidate(delta: mid(t, a) - mid(r, a), rank: 1), // centres
                           Candidate(delta: hi(t, a) - lo(r, a), rank: 2), // touching
                           Candidate(delta: lo(t, a) - hi(r, a), rank: 2)]
        }
        let before = neighbor(of: r, a, after: false), after = neighbor(of: r, a, after: true)
        let gaps = knownGaps(a)
        if let b = before { candidates += gaps.map { Candidate(delta: hi(b, a) + $0 - lo(r, a), rank: 2) } }
        if let n = after { candidates += gaps.map { Candidate(delta: lo(n, a) - $0 - hi(r, a), rank: 2) } }
        if let b = before, let n = after { // halfway between two neighbours
            candidates.append(Candidate(delta: (hi(b, a) + lo(n, a)) / 2 - mid(r, a), rank: 2))
        }
        return best(candidates) ?? 0
    }

    // MARK: Resizing

    struct ResizeResult: Equatable {
        var rect: CGRect
        var guides: [SnapGuide]
    }

    /// Snaps the edges being dragged (`sx`, `sy`: -1, 0 or 1) to nearby lines and to other objects'
    /// sizes. When `aspect` (width / height) is given the shape is kept, so only the closer edge snaps.
    func resize(_ rect: CGRect, sx: Int, sy: Int, aspect: CGFloat?) -> ResizeResult {
        let dx = sx == 0 ? nil : edgeOffset(rect, .x, positive: sx > 0)
        let dy = sy == 0 ? nil : edgeOffset(rect, .y, positive: sy > 0)
        var r = rect
        if let aspect = aspect, aspect > 0, sx != 0, sy != 0 {
            if let dx = dx, dy == nil || abs(dx) <= abs(dy ?? 0) {
                r = sized(r, .x, positive: sx > 0, to: rect.width + (sx > 0 ? dx : -dx))
                r = sized(r, .y, positive: sy > 0, to: r.width / aspect)
            } else if let dy = dy {
                r = sized(r, .y, positive: sy > 0, to: rect.height + (sy > 0 ? dy : -dy))
                r = sized(r, .x, positive: sx > 0, to: r.height * aspect)
            }
        } else {
            if let dx = dx { r = sized(r, .x, positive: sx > 0, to: rect.width + (sx > 0 ? dx : -dx)) }
            if let dy = dy { r = sized(r, .y, positive: sy > 0, to: rect.height + (sy > 0 ? dy : -dy)) }
        }
        return ResizeResult(rect: r, guides: guides(for: r) + sizeMatches(r, sx: sx, sy: sy))
    }

    /// How far the dragged edge is from the best line to snap to, if any is close enough.
    private func edgeOffset(_ r: CGRect, _ a: Axis, positive: Bool) -> CGFloat? {
        let edge = positive ? hi(r, a) : lo(r, a)
        let anchor = positive ? lo(r, a) : hi(r, a)
        var candidates = [Candidate(delta: (positive ? hi(visible, a) : lo(visible, a)) - edge, rank: 1)]
        for t in targets {
            let size = hi(t, a) - lo(t, a)
            candidates += [Candidate(delta: lo(t, a) - edge, rank: 1),
                           Candidate(delta: hi(t, a) - edge, rank: 1),
                           Candidate(delta: (positive ? anchor + size : anchor - size) - edge, rank: 0)] // same size
        }
        return best(candidates)
    }

    /// Sets the rect's size along one axis, keeping the edge that isn't being dragged where it is.
    private func sized(_ r: CGRect, _ a: Axis, positive: Bool, to size: CGFloat) -> CGRect {
        var out = r
        if a == .x {
            if !positive { out.origin.x = r.maxX - size }
            out.size.width = size
        } else {
            if !positive { out.origin.y = r.maxY - size }
            out.size.height = size
        }
        return out
    }

    /// Dimension marks on the rect and on one object whose width or height it now equals.
    private func sizeMatches(_ r: CGRect, sx: Int, sy: Int) -> [SnapGuide] {
        var out: [SnapGuide] = []
        if sx != 0, let t = targets.first(where: { abs($0.width - r.width) < 0.5 }) {
            for rect in [r, t] {
                out.append(SnapGuide(kind: .distance, from: CGPoint(x: rect.minX, y: rect.maxY + 12),
                                     to: CGPoint(x: rect.maxX, y: rect.maxY + 12), value: rect.width, matched: true))
            }
        }
        if sy != 0, let t = targets.first(where: { abs($0.height - r.height) < 0.5 }) {
            for rect in [r, t] {
                out.append(SnapGuide(kind: .distance, from: CGPoint(x: rect.maxX + 12, y: rect.minY),
                                     to: CGPoint(x: rect.maxX + 12, y: rect.maxY), value: rect.height, matched: true))
            }
        }
        return out
    }

    // MARK: Guides

    /// The alignment lines and distances that hold for a rect where it now sits.
    func guides(for r: CGRect) -> [SnapGuide] {
        alignmentLines(r, .x) + alignmentLines(r, .y) + distances(r)
    }

    private func alignmentLines(_ r: CGRect, _ a: Axis) -> [SnapGuide] {
        let b = other(a)
        var spans: [(at: CGFloat, from: CGFloat, to: CGFloat)] = []
        func add(_ at: CGFloat, _ from: CGFloat, _ to: CGFloat) {
            if let index = spans.firstIndex(where: { abs($0.at - at) < 0.5 }) {
                spans[index].from = min(spans[index].from, from)
                spans[index].to = max(spans[index].to, to)
            } else {
                spans.append((at, from, to))
            }
        }
        if abs(mid(screen, a) - mid(r, a)) < 0.5 { add(mid(screen, a), lo(visible, b), hi(visible, b)) }
        if abs(lo(visible, a) - lo(r, a)) < 0.5 { add(lo(visible, a), lo(r, b) - 24, hi(r, b) + 24) }
        if abs(hi(visible, a) - hi(r, a)) < 0.5 { add(hi(visible, a), lo(r, b) - 24, hi(r, b) + 24) }
        for t in targets {
            let pairs = [(lo(t, a), lo(r, a)), (hi(t, a), hi(r, a)), (mid(t, a), mid(r, a)),
                         (hi(t, a), lo(r, a)), (lo(t, a), hi(r, a))]
            for (line, anchor) in pairs where abs(line - anchor) < 0.5 {
                add(line, min(lo(t, b), lo(r, b)), max(hi(t, b), hi(r, b)))
            }
        }
        return spans.map { span in
            a == .x
                ? SnapGuide(kind: .line, from: CGPoint(x: span.at, y: span.from), to: CGPoint(x: span.at, y: span.to))
                : SnapGuide(kind: .line, from: CGPoint(x: span.from, y: span.at), to: CGPoint(x: span.to, y: span.at))
        }
    }

    /// The gap to the nearest object on each side, or to the screen edge when that is close and nothing is nearer.
    private func distances(_ r: CGRect) -> [SnapGuide] {
        var out: [SnapGuide] = []
        for a in [Axis.x, Axis.y] {
            let b = other(a)
            let gaps = knownGaps(a)
            var pair: [SnapGuide] = []
            for after in [false, true] {
                var near: CGFloat, far: CGFloat, cross: CGFloat
                if let n = neighbor(of: r, a, after: after) {
                    near = after ? hi(r, a) : hi(n, a)
                    far = after ? lo(n, a) : lo(r, a)
                    cross = (max(lo(r, b), lo(n, b)) + min(hi(r, b), hi(n, b))) / 2
                } else {
                    near = after ? hi(r, a) : lo(visible, a)
                    far = after ? hi(visible, a) : lo(r, a)
                    cross = mid(r, b)
                    if far - near > edgeRange { continue }
                }
                let value = far - near
                guard value >= 0.5 else { continue }
                let from = a == .x ? CGPoint(x: near, y: cross) : CGPoint(x: cross, y: near)
                let to = a == .x ? CGPoint(x: far, y: cross) : CGPoint(x: cross, y: far)
                pair.append(SnapGuide(kind: .distance, from: from, to: to, value: value,
                                      matched: gaps.contains { abs($0 - value) < 0.5 }))
            }
            if pair.count == 2, abs(pair[0].value - pair[1].value) < 0.5 { // evenly spaced on both sides
                pair[0].matched = true
                pair[1].matched = true
            }
            out += pair
        }
        return out
    }
}
