import AppKit
import SwiftUI

/// What the buttons over the selection do while arranging.
enum CanvasCommand: Equatable {
    case edit, rotate(Double), flip, removeBackground, restoreBackground, style(WidgetStyle), appleSize(Int), matchShape
    case front, back, duplicate, delete, align(AlignEdge), distribute(DistributeAxis)
}

/// Canva-style buttons that float over the selected widgets while arranging, so most edits can be
/// made right on the desktop.
struct CanvasToolbar: View {
    static let buttonSize = CGSize(width: 30, height: 28)
    static let spacing: CGFloat = 2
    static let padding: CGFloat = 5

    @ObservedObject var store: WidgetStore
    let ids: Set<UUID>
    let perform: (CanvasCommand) -> Void

    private var chosen: [Widget] { store.widgets.filter { ids.contains($0.id) } }

    var body: some View {
        HStack(spacing: Self.spacing) {
            if chosen.count == 1, let widget = chosen.first {
                single(widget)
            } else if chosen.count > 1 {
                several
            }
        }
        .padding(Self.padding)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
        .fixedSize()
    }

    private func button(_ symbol: String, _ help: String, _ command: CanvasCommand, enabled: Bool = true) -> some View {
        Button { perform(command) } label: {
            Image(systemName: symbol).frame(width: Self.buttonSize.width, height: Self.buttonSize.height).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(help)
    }

    private func menu<Content: View>(_ symbol: String, _ help: String, enabled: Bool = true, @ViewBuilder _ content: () -> Content) -> some View {
        Menu(content: content) {
            Image(systemName: symbol)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: Self.buttonSize.width, height: Self.buttonSize.height)
        .disabled(!enabled)
        .help(help)
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 18).padding(.horizontal, 3)
    }

    private var styleMenu: some View {
        let current = chosen.count == 1 ? chosen.first?.style : nil
        return menu("square.on.square", "Style: picture only, or on a glass tile") {
            ForEach(WidgetStyle.allCases) { style in
                Button { perform(.style(style)) } label: {
                    if style == current { Label(style.title, systemImage: "checkmark") } else { Text(style.title) }
                }
            }
        }
    }

    @ViewBuilder private func single(_ widget: Widget) -> some View {
        let animated = widget.imageFile.flatMap { store.images.facts(for: $0)?.animated } ?? false
        let removing = store.removingBackground.contains(widget.id)
        button("slider.horizontal.3", "Edit in the Studio (or double-click the widget)", .edit)
        divider
        styleMenu
        menu("aspectratio", "Size") {
            ForEach(Array(Widget.appleSizes.enumerated()), id: \.offset) { index, size in
                Button("\(size.name) (\(Int(size.width)) × \(Int(size.height)))") { perform(.appleSize(index)) }
            }
            Divider()
            Button("Match Picture Shape") { perform(.matchShape) }.disabled(widget.imageFile == nil)
        }
        divider
        button("rotate.left", "Rotate left", .rotate(-90))
        button("rotate.right", "Rotate right", .rotate(90))
        button("arrow.left.and.right.righttriangle.left.righttriangle.right", widget.mirrored ? "Unflip" : "Flip horizontally", .flip,
               enabled: widget.imageFile != nil && !animated)
        if removing {
            ProgressView().controlSize(.small).frame(width: Self.buttonSize.width, height: Self.buttonSize.height)
        } else if widget.cutout != nil {
            button("photo", "Restore background", .restoreBackground)
        } else {
            button("wand.and.stars", "Remove background", .removeBackground,
                   enabled: widget.imageFile != nil && !animated && SubjectCutout.isSupported)
        }
        divider
        button("square.3.layers.3d.top.filled", "Bring to front", .front)
        button("square.3.layers.3d.bottom.filled", "Send to back", .back)
        button("plus.square.on.square", "Duplicate", .duplicate)
        button("trash", "Delete", .delete)
    }

    @ViewBuilder private var several: some View {
        menu("align.horizontal.left", "Align") {
            ForEach(AlignEdge.allCases) { edge in
                Button { perform(.align(edge)) } label: { Label(edge.title, systemImage: edge.symbol) }
            }
        }
        menu("distribute.horizontal.center", "Space evenly", enabled: chosen.count >= 3) {
            ForEach(DistributeAxis.allCases) { axis in
                Button { perform(.distribute(axis)) } label: { Label(axis.title, systemImage: axis.symbol) }
            }
        }
        styleMenu
        divider
        button("rotate.left", "Rotate left", .rotate(-90))
        button("rotate.right", "Rotate right", .rotate(90))
        divider
        button("square.3.layers.3d.top.filled", "Bring to front", .front)
        button("square.3.layers.3d.bottom.filled", "Send to back", .back)
        button("plus.square.on.square", "Duplicate", .duplicate)
        button("trash", "Delete", .delete)
    }
}

private final class ToolbarHost: NSHostingView<CanvasToolbar> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Finds Apple's own desktop widgets so Decal's can line up with them.
enum SystemWidgets {
    /// Their frames in AppKit screen coordinates; empty if none are showing.
    /// Uses only the public window list (owner and bounds), which needs no permission.
    static func frames() -> [CGRect] {
        let level = Int(CGWindowLevelForKey(.desktopIconWindow)) + 2 // the layer Apple's widgets sit on
        guard let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var isNotificationCenter: [pid_t: Bool] = [:]
        return list.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == level,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                  w >= 80, h >= 80 else { return nil }
            if isNotificationCenter[pid] == nil {
                isNotificationCenter[pid] = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.notificationcenterui"
            }
            guard isNotificationCenter[pid] == true else { return nil }
            // The window list measures from the top-left of the main screen; each widget's window also
            // carries an 8-point margin around the widget itself.
            return CGRect(x: x, y: primary.frame.height - y - h, width: w, height: h).insetBy(dx: 8, dy: 8)
        }
    }
}

final class CanvasWindow: NSPanel {
    override var canBecomeKey: Bool { true } // so arrow keys and shortcuts work while arranging
    override var canBecomeMain: Bool { false }
}

/// The surface widgets live on while arranging, one per screen. It holds the real widget views, so
/// dragging only moves views inside one fixed window (no window is resized mid-drag), and it owns
/// every arrange gesture: select (click, Shift-click, or drag a rectangle), move, resize, rotate,
/// with snapping and guides, plus the keyboard.
final class ArrangeCanvasView: NSView {
    /// How much the screen is dimmed while arranging. Being drawn, the dim also makes the canvas take
    /// every click, so a drag across empty space can draw a selection rectangle.
    static let dimAlpha: CGFloat = 0.1

    let screenFrame: CGRect
    let visibleFrame: CGRect
    private let store: WidgetStore
    private weak var manager: WidgetWindowManager?
    private let wash = CAShapeLayer()
    private let elementHost = NSView()
    /// Widgets dragged over from another display's canvas, shown as they cross.
    private let ghostHost = NSView()
    private let chrome = ChromeView(frame: .zero)
    /// Pictures of the widgets being moved, for the other displays to show as they cross over.
    private var dragPictures: [UUID: NSImage] = [:]
    private var elements: [UUID: WidgetView] = [:]
    private var widgets: [Widget] = [] // the ones on this screen; later ones are in front
    private(set) var selection: Set<UUID> = []
    private var hoverID: UUID?

    private enum GestureKind { case move, resize(sx: Int, sy: Int), rotate, marquee }
    private struct Gesture {
        var kind: GestureKind
        /// The widgets being changed, as they were when the gesture began.
        var starts: [Widget]
        var startPoint: CGPoint
        var engine: SnapEngine?
        var moved = false
        /// A click (not a drag) on one of several selected widgets ends up selecting just that one.
        var collapseTo: UUID?
        /// A Shift-click (not a drag) on a selected widget takes it out of the selection.
        var deselectOnClick: UUID?
        /// For a selection rectangle: what stays selected whatever it covers (Shift adds to the selection).
        var baseSelection: Set<UUID> = []
        /// For a click on empty space: whether anything was selected when it landed.
        var hadSelection = false
    }
    private var gesture: Gesture?
    private var previews: [UUID: Widget] = [:] // widgets mid-drag; saved only when the mouse is released
    private(set) var guides: [SnapGuide] = [] // in screen coordinates
    private var tooltip: (text: String, at: CGPoint)?
    private(set) var marquee: CGRect? // the selection rectangle being dragged out, in screen coordinates
    private var toolbarHost: ToolbarHost?
    private var toolbarIDs: Set<UUID> = []
    /// Where the buttons over the selection are, in this view's coordinates (nil while hidden).
    var toolbarFrame: CGRect? { toolbarHost.flatMap { $0.isHidden ? nil : $0.frame } }
    /// The view holding those buttons (for the self-test).
    var toolbarView: NSView? { toolbarHost }

    /// Other things to line up with, in screen coordinates. A property so the self-test can supply its own.
    var systemWidgetFrames: () -> [CGRect] = SystemWidgets.frames
    /// Where the pointer is, in screen coordinates (a pasted picture lands there). Replaceable for the self-test.
    var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }

    init(screenFrame: CGRect, visibleFrame: CGRect, store: WidgetStore, manager: WidgetWindowManager) {
        self.screenFrame = screenFrame
        self.visibleFrame = visibleFrame
        self.store = store
        self.manager = manager
        super.init(frame: CGRect(origin: .zero, size: screenFrame.size))
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(Self.dimAlpha).cgColor
        layer?.addSublayer(wash)
        ghostHost.wantsLayer = true
        for view in [elementHost, ghostHost, chrome] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Coordinates (this view covers one screen, so it differs from screen space by that screen's origin)

    private func toCanvas(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - screenFrame.minX, y: p.y - screenFrame.minY) }
    private func toCanvas(_ r: CGRect) -> CGRect { r.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY) }
    private func toCanvas(_ b: OrientedBox) -> OrientedBox { b.offset(by: CGVector(dx: -screenFrame.minX, dy: -screenFrame.minY)) }
    private func toCanvas(_ g: SnapGuide) -> SnapGuide {
        var copy = g
        copy.from = toCanvas(g.from)
        copy.to = toCanvas(g.to)
        return copy
    }
    private func screenPoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x + screenFrame.minX, y: p.y + screenFrame.minY)
    }

    // MARK: Widgets on the canvas

    func holds(_ id: UUID) -> Bool { elements[id] != nil }

    func adopt(_ view: WidgetView, for widget: Widget) {
        elements[widget.id] = view
        elementHost.addSubview(view) // also takes it out of wherever it was
        place(view, widget)
    }

    @discardableResult
    func release(_ id: UUID) -> WidgetView? {
        let view = elements.removeValue(forKey: id)
        view?.removeFromSuperview()
        previews[id] = nil
        return view
    }

    /// Called whenever the saved widgets change (a drag ended, an undo, an edit in the Studio).
    func update(_ all: [Widget]) {
        widgets = all.filter { elements[$0.id] != nil }
        for widget in widgets where previews[widget.id] == nil {
            if let view = elements[widget.id] { place(view, widget) }
        }
        // Keep the same front-to-back order as the saved list.
        let wanted = widgets.map { $0.id }
        if elementHost.subviews.compactMap({ ($0 as? WidgetView)?.widget.id }) != wanted {
            wanted.compactMap { elements[$0] }.forEach { elementHost.addSubview($0) }
        }
        refresh()
    }

    func select(_ ids: Set<UUID>) {
        guard ids != selection else { return }
        selection = ids
        refresh()
    }

    /// Selects these widgets here and in the store (and so in the Studio and on the other screens).
    private func choose(_ ids: Set<UUID>) {
        select(ids)
        if store.selection != ids { store.selection = ids }
    }

    private func place(_ view: WidgetView, _ widget: Widget) {
        view.frame = toCanvas(widget.boundingBox)
        view.alphaValue = CGFloat(widget.opacity)
        view.apply(widget)
    }

    /// The widgets as currently shown: the saved ones, with any being dragged in their live state.
    private var shown: [Widget] { previews.isEmpty ? widgets : widgets.map { previews[$0.id] ?? $0 } }
    /// The selected widget, when exactly one is selected and it is on this screen. Only it gets handles.
    private var single: Widget? { selection.count == 1 ? shown.first { selection.contains($0.id) } : nil }
    private func widget(at point: CGPoint) -> Widget? { shown.last { $0.box.contains(point, outset: 2) } }
    private func handles(for widget: Widget) -> HandleLayout { HandleLayout(box: widget.box, visible: visibleFrame) }

    /// Where a handle of the selected widget is, in this view's coordinates (used by the self-test).
    func position(of handle: Handle) -> CGPoint? {
        single.map { toCanvas(handles(for: $0).position(of: handle)) }
    }

    private func refresh() {
        let shown = self.shown
        // A faint tint over every widget's box, so its whole box reads as one thing to grab even where
        // the picture is transparent.
        let boxes = CGMutablePath()
        for widget in shown {
            boxes.addLines(between: toCanvas(widget.box).corners)
            boxes.closeSubpath()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
        wash.path = boxes
        CATransaction.commit()
        let chosen = shown.filter { selection.contains($0.id) }
        let group = chosen.count > 1
            ? chosen.dropFirst().reduce(chosen[0].boundingBox) { $0.union($1.boundingBox) }.insetBy(dx: -6, dy: -6)
            : nil
        chrome.show(
            outlines: shown.map { ChromeView.Outline(box: toCanvas($0.box), selected: selection.contains($0.id), hovered: $0.id == hoverID) },
            handles: single.map { HandleLayout(box: toCanvas($0.box), visible: toCanvas(visibleFrame)) },
            group: group.map(toCanvas),
            marquee: marquee.map(toCanvas),
            guides: guides.map(toCanvas),
            tooltip: tooltip.map { (text: $0.text, at: toCanvas($0.at)) })
        updateToolbar(chosen)
    }

    /// Shows the buttons just above the selection (below it when there is no room above), and hides
    /// them while something is being dragged.
    private func updateToolbar(_ chosen: [Widget]) {
        guard gesture == nil, marquee == nil, let first = chosen.first else {
            toolbarHost?.isHidden = true
            return
        }
        let ids = Set(chosen.map { $0.id })
        let host: ToolbarHost
        if let existing = toolbarHost {
            host = existing
        } else {
            host = ToolbarHost(rootView: CanvasToolbar(store: store, ids: ids) { [weak self] in self?.perform($0) })
            addSubview(host)
            toolbarHost = host
            toolbarIDs = ids
        }
        if toolbarIDs != ids {
            host.rootView = CanvasToolbar(store: store, ids: ids) { [weak self] in self?.perform($0) }
            toolbarIDs = ids
        }
        let size = host.fittingSize
        let union = toCanvas(chosen.dropFirst().reduce(first.boundingBox) { $0.union($1.boundingBox) })
        let room = toCanvas(visibleFrame).insetBy(dx: 6, dy: 6)
        let gap: CGFloat = 12
        // The rotate handle of a single widget hangs below it, or above it when there is no room below.
        let handleBelow = single.map { handles(for: $0).rotateBelow } ?? true
        let handleRoom = single == nil ? 0 : HandleLayout.rotateDistance + 16
        let above = union.maxY + gap + (handleBelow ? 0 : handleRoom)
        let below = union.minY - gap - size.height - (handleBelow ? handleRoom : 0)
        var y = above + size.height <= room.maxY ? above : below
        y = min(max(y, room.minY), room.maxY - size.height)
        let x = min(max(union.midX - size.width / 2, room.minX), room.maxX - size.width)
        host.frame = CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        host.isHidden = false
    }

    /// Carries out a toolbar command on the selection.
    func perform(_ command: CanvasCommand) {
        let ids = store.selection
        guard !ids.isEmpty, gesture == nil else { return }
        let one = ids.count == 1 ? ids.first : nil
        switch command {
        case .edit:
            if let id = one ?? ids.first { manager?.openStudio(selecting: id) }
        case .rotate(let degrees):
            store.update(ids, title: "Rotate") { $0.rotation += degrees }
        case .flip:
            store.update(ids, title: "Flip") { $0.mirrored.toggle() }
        case .removeBackground:
            if let id = one { manager?.removeBackground(id) }
        case .restoreBackground:
            if let id = one { store.restoreBackground(for: id) }
        case .style(let style):
            store.update(ids, title: "Change Look") { widget in
                if !widget.style.isTile && style.isTile && widget.cornerRadius == Widget().cornerRadius {
                    widget.cornerRadius = Widget.appleCornerRadius
                }
                widget.style = style
            }
        case .appleSize(let index):
            let size = Widget.appleSizes[min(max(index, 0), Widget.appleSizes.count - 1)]
            store.update(ids, title: "Resize") { widget in
                let centerX = widget.x + widget.width / 2, centerY = widget.y + widget.height / 2
                widget.width = size.width
                widget.height = size.height
                widget.x = centerX - size.width / 2
                widget.y = centerY - size.height / 2
            }
        case .matchShape:
            if let id = one { store.matchImageProportions(id) }
        case .front:
            store.bringToFront(ids)
        case .back:
            store.sendToBack(ids)
        case .duplicate:
            store.duplicate(ids, offset: CGVector(dx: 20, dy: -20))
        case .delete:
            store.delete(ids, selectNeighbor: false)
        case .align(let edge):
            store.align(ids, edge)
        case .distribute(let axis):
            store.distribute(ids, axis)
        }
        window?.makeFirstResponder(self) // keep the arrow keys and shortcuts working
    }

    // MARK: Mouse

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if let bar = toolbarHost, !bar.isHidden, bar.frame.contains(local) { return bar.hitTest(local) ?? bar }
        return super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let point = screenPoint(event)
        let shift = event.modifierFlags.contains(.shift)
        if let one = single, let handle = handles(for: one).handle(at: point) {
            switch handle {
            case .rotate: begin(.rotate, [one], at: point)
            case .resize(let sx, let sy): begin(.resize(sx: sx, sy: sy), [one], at: point)
            }
            return
        }
        if let hit = widget(at: point) {
            if event.clickCount == 2 && !shift {
                choose([hit.id])
                manager?.openStudio(selecting: hit.id)
                return
            }
            var collapse: UUID?, deselect: UUID?
            if shift {
                // Shift-click adds a widget to the selection, or takes it out. Taking out waits for the
                // release, so Shift-dragging a selected widget moves the selection in a straight line.
                if selection.contains(hit.id) { deselect = hit.id } else { choose(selection.union([hit.id])) }
            } else if !selection.contains(hit.id) {
                choose([hit.id])
            } else if selection.count > 1 {
                collapse = hit.id
            }
            begin(.move, shown.filter { selection.contains($0.id) }, at: point)
            gesture?.collapseTo = collapse
            gesture?.deselectOnClick = deselect
            return
        }
        // Empty space: the start of a selection rectangle, or (if it stays a click) a click away.
        var start = Gesture(kind: .marquee, starts: [], startPoint: point)
        start.hadSelection = !selection.isEmpty || shift
        start.baseSelection = shift ? selection : []
        if !shift { choose([]) }
        gesture = start
    }

    /// Shows widgets being dragged on another display's canvas where they cross onto this one (screen coordinates).
    func showGhosts(_ ghosts: [(image: NSImage?, frame: CGRect)]) {
        ghostHost.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        for ghost in ghosts where ghost.frame.intersects(screenFrame) {
            let shape = CALayer()
            shape.frame = toCanvas(ghost.frame)
            shape.cornerRadius = 14
            shape.cornerCurve = .continuous
            shape.masksToBounds = true
            shape.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
            shape.borderColor = NSColor.white.withAlphaComponent(0.75).cgColor
            shape.borderWidth = 1.5
            shape.contents = ghost.image
            shape.contentsGravity = .resize
            shape.opacity = 0.9
            ghostHost.layer?.addSublayer(shape)
        }
    }

    /// How many widgets from another display are showing here mid-drag (for the self-test).
    var ghostCount: Int { ghostHost.layer?.sublayers?.count ?? 0 }

    private static func picture(of view: NSView) -> NSImage? {
        guard !view.bounds.isEmpty, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    private func begin(_ kind: GestureKind, _ starts: [Widget], at point: CGPoint) {
        let moving = Set(starts.map { $0.id })
        let others = widgets.filter { !moving.contains($0.id) }.map { $0.boundingBox }
        let system = systemWidgetFrames().filter { $0.intersects(screenFrame) }
        gesture = Gesture(kind: kind, starts: starts, startPoint: point,
                          engine: SnapEngine(targets: others + system, screen: screenFrame, visible: visibleFrame))
        toolbarHost?.isHidden = true
        if case .move = kind {
            NSCursor.closedHand.set()
            // Pictures to show on the other displays if the widgets are dragged across to them.
            dragPictures = [:]
            if canvasCount > 1 {
                for start in starts { if let view = elements[start.id] { dragPictures[start.id] = Self.picture(of: view) } }
            }
        }
    }

    /// How many displays are being arranged on.
    private var canvasCount: Int { manager?.arrangeCanvases.count ?? 1 }

    override func mouseDragged(with event: NSEvent) {
        guard var g = gesture else { return }
        let point = screenPoint(event)
        var delta = CGVector(dx: point.x - g.startPoint.x, dy: point.y - g.startPoint.y)
        if !g.moved && hypot(delta.dx, delta.dy) < 3 { return } // still a click, not yet a drag
        g.moved = true
        gesture = g

        let flags = event.modifierFlags
        let snapping = !flags.contains(.command) // ⌘ turns the magnets off, as in Keynote and Canva
        guides = []
        tooltip = nil
        switch g.kind {
        case .marquee:
            let rect = CGRect(x: min(g.startPoint.x, point.x), y: min(g.startPoint.y, point.y),
                              width: abs(delta.dx), height: abs(delta.dy))
            marquee = rect
            let covered = widgets.filter { $0.boundingBox.intersects(rect) }.map { $0.id }
            choose(g.baseSelection.union(covered))
            refresh()
            return
        case .move:
            // Shift keeps the move straight across or straight up and down.
            let straight = flags.contains(.shift)
            let horizontal = abs(delta.dx) >= abs(delta.dy)
            if straight { if horizontal { delta.dy = 0 } else { delta.dx = 0 } }
            let union = g.starts.dropFirst().reduce(g.starts.first?.boundingBox ?? .null) { $0.union($1.boundingBox) }
            if snapping, let engine = g.engine, !union.isNull {
                var offset = engine.move(union.offsetBy(dx: delta.dx, dy: delta.dy)).offset
                if straight { if horizontal { offset.dy = 0 } else { offset.dx = 0 } }
                delta.dx += offset.dx
                delta.dy += offset.dy
                guides = engine.guides(for: union.offsetBy(dx: delta.dx, dy: delta.dy))
            }
            for start in g.starts {
                var next = start
                next.x += Double(delta.dx)
                next.y += Double(delta.dy)
                previews[start.id] = next
            }
        case .resize(let sx, let sy):
            guard let start = g.starts.first else { return }
            let proportional = sx != 0 && sy != 0 && !flags.contains(.shift) // corners keep the shape
            let fromCenter = flags.contains(.option)
            var box = ArrangeMath.resize(start.box, sx: sx, sy: sy, by: delta, proportional: proportional,
                                         fromCenter: fromCenter, minSide: CGFloat(Widget.minSide), maxSide: CGFloat(Widget.maxSide))
            if snapping && !fromCenter && box.degrees == 0, let engine = g.engine { // an upright box also snaps its dragged edges
                let aspect = proportional ? CGFloat(start.width / start.height) : nil
                let snap = engine.resize(box.bounds, sx: sx, sy: sy, aspect: aspect)
                box.center = CGPoint(x: snap.rect.midX, y: snap.rect.midY)
                box.size = snap.rect.size
                guides = snap.guides
            }
            var next = start
            next.box = box
            previews[start.id] = next
            tooltip = ("\(Int(next.width.rounded())) × \(Int(next.height.rounded()))", CGPoint(x: point.x + 22, y: point.y - 26))
        case .rotate:
            guard let start = g.starts.first else { return }
            let raw = ArrangeMath.rotation(start: start.rotation, center: start.box.center, from: g.startPoint, to: point)
            let steps = flags.contains(.shift)
            var next = start
            next.rotation = snapping || steps ? ArrangeMath.snappedAngle(raw, steps: steps) : raw
            previews[start.id] = next
            var degrees = next.rotation.truncatingRemainder(dividingBy: 360).rounded()
            if degrees > 180 { degrees -= 360 } else if degrees < -180 { degrees += 360 }
            tooltip = ("\(Int(degrees))°", CGPoint(x: point.x + 22, y: point.y - 26))
        }
        for (id, next) in previews {
            guard let view = elements[id] else { continue }
            view.frame = toCanvas(next.boundingBox)
            view.apply(next)
        }
        if case .move = g.kind, canvasCount > 1 {
            manager?.showCrossing(previews.map { (image: dragPictures[$0.key], frame: $0.value.boundingBox) }, from: self)
        }
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        guard let g = gesture else { return }
        gesture = nil
        if !dragPictures.isEmpty || canvasCount > 1 {
            dragPictures = [:]
            manager?.showCrossing([], from: self)
        }
        let results = g.starts.compactMap { previews[$0.id] }
        previews = [:]
        guides = []
        tooltip = nil
        marquee = nil
        switch g.kind {
        case .marquee:
            if !g.moved && !g.hadSelection {
                // A plain click on empty space with nothing selected: done arranging.
                store.isArranging = false
                return
            }
        case .move:
            if g.moved && !results.isEmpty {
                manager?.commit(results, title: results.count == 1 ? "Move" : "Move \(results.count) Widgets")
            } else if !g.moved, let only = g.collapseTo {
                choose([only])
            } else if !g.moved, let out = g.deselectOnClick {
                choose(selection.subtracting([out]))
            }
        case .resize:
            if g.moved { manager?.commit(results, title: "Resize") }
        case .rotate:
            if g.moved { manager?.commit(results, title: "Rotate") }
        }
        // Whether or not anything was saved, show the saved state again (whole points, whole degrees).
        for start in g.starts {
            if let saved = widgets.first(where: { $0.id == start.id }), let view = elements[saved.id] { place(view, saved) }
        }
        refresh()
        if case .move = g.kind { NSCursor.openHand.set() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = screenPoint(event)
        if let hit = widget(at: point) {
            if !selection.contains(hit.id) { choose([hit.id]) }
            return manager?.contextMenu(for: hit.id)
        }
        let store = self.store
        let menu = NSMenu()
        menu.addItem(ActionMenuItem("Select All") { [weak self] in self?.choose(Set(store.widgets.map { $0.id })) })
        let paste = ActionMenuItem("Paste Picture as New Widget") { [weak self] in self?.pastePicture(at: point) }
        paste.isAvailable = { NSPasteboard.general.hasPicture }
        menu.addItem(paste)
        if let undo = store.undoTitle {
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem(undo) { store.undo() })
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Done Arranging") { store.isArranging = false })
        return menu
    }

    // MARK: Hover and cursors

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        guard gesture == nil else { return }
        if let bar = toolbarFrame, bar.contains(convert(event.locationInWindow, from: nil)) {
            NSCursor.arrow.set()
            return
        }
        let point = screenPoint(event)
        var cursor = NSCursor.arrow
        var hover: UUID?
        if let one = single, let handle = handles(for: one).handle(at: point) {
            cursor = Self.cursor(for: handle, on: one.box)
            hover = one.id
        } else if let hit = widget(at: point) {
            cursor = .openHand
            hover = hit.id
        }
        cursor.set()
        if hover != hoverID {
            hoverID = hover
            refresh()
        }
    }

    private static let rotateCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
            // White underneath, black on top: readable on any wallpaper.
            for (color, weight, size) in [(NSColor.white, NSFont.Weight.black, CGFloat(16)), (NSColor.black, .bold, 14)] {
                let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
                guard let glyph = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)?
                    .withSymbolConfiguration(config) else { continue }
                glyph.draw(in: CGRect(x: rect.midX - glyph.size.width / 2, y: rect.midY - glyph.size.height / 2,
                                      width: glyph.size.width, height: glyph.size.height))
            }
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
    }()

    /// A resize arrow that points the way the handle moves on screen, even when the box is turned.
    private static func cursor(for handle: Handle, on box: OrientedBox) -> NSCursor {
        guard case .resize(let sx, let sy) = handle else { return rotateCursor }
        let direction = CGVector(dx: CGFloat(sx) * box.right.dx + CGFloat(sy) * box.up.dx,
                                 dy: CGFloat(sx) * box.right.dy + CGFloat(sy) * box.up.dy)
        let octant = (Int((atan2(direction.dy, direction.dx) / (.pi / 4)).rounded()) + 8) % 8 // 0 = right, 2 = up
        if #available(macOS 15.0, *) {
            let positions: [NSCursor.FrameResizePosition] = [.right, .topRight, .top, .topLeft, .left, .bottomLeft, .bottom, .bottomRight]
            return NSCursor.frameResize(position: positions[octant], directions: .all)
        }
        switch octant % 4 {
        case 0: return .resizeLeftRight
        case 2: return .resizeUpDown
        default: return .crosshair
        }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), handleCommand(event) { return }
        switch event.keyCode {
        case 53: // Esc
            store.isArranging = false
        case 51, 117: // Delete, Forward Delete
            deleteSelection()
        case 123, 124, 125, 126: // arrow keys nudge the selection; Shift moves ten points
            nudge(event)
        default:
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.contains(.command), handleCommand(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// The ⌘ shortcuts that work while arranging. Returns false for anything else.
    private func handleCommand(_ event: NSEvent) -> Bool {
        guard gesture == nil else { return false }
        let shift = event.modifierFlags.contains(.shift)
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "z": if shift { store.redo() } else { store.undo() }
        case "a": choose(Set(store.widgets.map { $0.id }))
        case "d": if !store.selection.isEmpty { store.duplicate(store.selection, offset: CGVector(dx: 20, dy: -20)) }
        case "v": pastePicture(at: nil)
        case "]": if !store.selection.isEmpty { store.bringToFront(store.selection) }
        case "[": if !store.selection.isEmpty { store.sendToBack(store.selection) }
        case "e": store.isArranging = false
        default: return false
        }
        return true
    }

    // The same commands when they arrive from a menu.
    override func selectAll(_ sender: Any?) { choose(Set(store.widgets.map { $0.id })) }
    @objc func paste(_ sender: Any?) { pastePicture(at: nil) }
    @objc func delete(_ sender: Any?) { deleteSelection() }

    private func deleteSelection() {
        guard gesture == nil, !store.selection.isEmpty else { return }
        store.delete(store.selection, selectNeighbor: false)
    }

    private func nudge(_ event: NSEvent) {
        guard gesture == nil else { return }
        let ids = store.selection
        let moving = store.widgets.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return }
        let step: Double = event.modifierFlags.contains(.shift) ? 10 : 1
        var dx = 0.0, dy = 0.0
        switch event.keyCode {
        case 123: dx = -step
        case 124: dx = step
        case 125: dy = -step
        default: dy = step
        }
        let moved = moving.map { widget -> Widget in
            var next = widget
            next.x += dx
            next.y += dy
            return next
        }
        // A run of key presses undoes as one step.
        manager?.commit(moved, title: "Nudge", merge: "nudge:" + ids.map { $0.uuidString }.sorted().joined())
    }

    /// Makes a new widget from the picture on the clipboard, centered on `point` (or the pointer).
    private func pastePicture(at point: CGPoint?) {
        store.beginStep("Paste Picture")
        defer { store.endStep() }
        guard let widget = store.addWidget(from: .general) else {
            NSSound.beep()
            return
        }
        let spot = point ?? pointerLocation()
        guard screenFrame.contains(spot) else { return }
        store.update(widget.id, title: "Paste Picture") { w in
            w.x = Double(spot.x) - w.width / 2
            w.y = Double(spot.y) - w.height / 2
        }
    }
}

/// A canvas view and the see-through window that carries it over one screen.
final class ArrangeCanvas {
    let window: CanvasWindow
    let view: ArrangeCanvasView

    init(screen: NSScreen, store: WidgetStore, manager: WidgetWindowManager) {
        window = CanvasWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.canHide = false
        window.animationBehavior = .none
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        view = ArrangeCanvasView(screenFrame: screen.frame, visibleFrame: screen.visibleFrame, store: store, manager: manager)
        window.contentView = view
        window.setFrame(screen.frame, display: false)
    }

    func show() {
        window.orderFrontRegardless()
        window.makeKey()
        window.makeFirstResponder(view)
    }

    func close() {
        window.orderOut(nil)
    }
}
