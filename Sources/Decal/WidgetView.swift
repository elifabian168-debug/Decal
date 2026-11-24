import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Holds the picture. It is its own class so the picture is re-laid out whenever its size changes,
/// including when a glass tile (which owns this view's frame) resizes it.
private final class PictureHost: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }
}

/// The thin edge of a glass tile catching the light: brightest at the top left and bottom right.
private final class RimView: NSView {
    private let gradient = CAGradientLayer()
    private let border = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        gradient.startPoint = CGPoint(x: 0, y: 1)
        gradient.endPoint = CGPoint(x: 1, y: 0)
        gradient.locations = [0, 0.3, 0.7, 1]
        border.borderColor = NSColor.black.cgColor
        border.borderWidth = 1
        border.cornerCurve = .continuous
        gradient.mask = border
        layer?.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(radius: CGFloat, strength: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        border.frame = bounds
        border.cornerRadius = radius
        gradient.colors = [0.9, 0.15, 0.15, 0.65].map { NSColor.white.withAlphaComponent($0 * strength).cgColor }
        isHidden = strength <= 0
        CATransaction.commit()
    }
}

/// Draws one widget: its picture and its words, optionally on a glass tile. On the desktop it is the
/// content of the widget's own window and turns a click into the widget's action. While arranging,
/// the same view is moved onto the arrange canvas, which handles all the mouse input itself.
///
/// The widget's window never sets `ignoresMouseEvents`, on purpose: left alone, macOS sends a click
/// to a see-through window only where something is drawn, so the empty corners around a turned
/// picture and the clear parts of a cut-out let clicks through to whatever is underneath. (Setting
/// that property at all, even to false, switches this off and makes the whole rectangle take clicks.)
final class WidgetView: NSView {
    private(set) var widget: Widget
    private let store: WidgetStore
    weak var manager: WidgetWindowManager?

    /// The glass or frosted tile behind the picture; nil for a picture-only widget.
    private(set) var backdrop: NSView?
    private var backdropStyle = WidgetStyle.plain
    private var frostedRadius: CGFloat = -1
    private let pictureHost = PictureHost()
    /// Behind a glass tile: the slice of the wallpaper the tile covers, for the glass to bend.
    private let wallpaperView = NSView()
    private let rimView = RimView()
    private(set) var glassLook: GlassLook?
    private let clip = NSView() // the picture's own box: rounded, clipped, and turned with the picture
    private let imageView = NSImageView()
    private let textView = TextOverlayView()
    /// The Spotify player, on a Now Playing widget.
    private var playerHost: NSHostingView<NowPlayingTile>?
    /// A pressed player button, or a drag along its progress bar.
    let playerInteraction = TileInteraction()

    /// What the image view holds, so a picture is loaded again only when it has to be.
    enum Source: Equatable {
        case still(String, mirrored: Bool)
        case animation(String)
        case appIcon(String)
        case placeholder(onTile: Bool)
        case nothing(onTile: Bool) // a widget of words alone
    }
    private(set) var source: Source?
    /// The size the still picture now showing was decoded at (0 for anything else).
    private(set) var loadedPixels = 0
    private var sharpenScheduled = false
    private var isPlaceholder = false
    private var isOnScreen = true

    private enum Drag: Equatable {
        case none, press, move
        /// A player button held down.
        case control(PlayerButton)
        /// A drag along the player's progress bar.
        case scrub
    }
    private var drag = Drag.none
    private var dragStartMouse = NSPoint.zero
    private var dragStart: Widget
    private var didDrag = false

    /// Where the pointer is on screen. A property so the self-test can script drags.
    var mouseLocation: () -> NSPoint = { NSEvent.mouseLocation }

    // For the self-test:
    /// The outline box of the picture within this view.
    var pictureFrame: CGRect { convert(clip.bounds, from: clip) }
    /// The box the words are laid out in, within this view.
    var textFrame: CGRect { convert(textView.bounds, from: textView) }
    /// The layer showing the wallpaper behind the glass.
    var wallpaperLayer: CALayer? { wallpaperView.superview == nil ? nil : wallpaperView.layer }
    /// The part of the wallpaper drawn behind the glass, in the wallpaper picture's unit space (nil when none is).
    var wallpaperSlice: CGRect? { wallpaperView.isHidden || wallpaperView.superview == nil ? nil : wallpaperView.layer?.contentsRect }
    /// The words now showing, with live words filled in ("" when there are none).
    var shownText: String { textView.isHidden ? "" : textView.string }
    var shownImage: NSImage? { imageView.image }
    var isAnimating: Bool { imageView.animates }

    init(widget: Widget, store: WidgetStore) {
        self.widget = widget
        self.store = store
        self.dragStart = widget
        super.init(frame: NSRect(origin: .zero, size: widget.windowFrame.size))
        wantsLayer = true
        pictureHost.wantsLayer = true
        wallpaperView.wantsLayer = true
        wallpaperView.layer?.masksToBounds = true
        wallpaperView.layer?.cornerCurve = .continuous
        wallpaperView.layer?.contentsGravity = .resize
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        imageView.wantsLayer = true
        imageView.imageScaling = .scaleAxesIndependently
        imageView.animates = true
        imageView.isEditable = false
        imageView.unregisterDraggedTypes() // let drops reach this view instead
        clip.addSubview(imageView)
        pictureHost.addSubview(clip)
        pictureHost.onLayout = { [weak self] in self?.layoutPicture() }
        addSubview(pictureHost)
        registerForDraggedTypes([.fileURL, .png, .tiff])
        apply(widget, force: true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Appearance

    /// Shows the given widget. Also used for the live state during a drag, which need not be saved yet.
    func apply(_ new: Widget, force: Bool = false) {
        guard force || new != widget else { return }
        widget = new
        let wanted = Self.source(for: new, in: store)
        if force || wanted != source { load(wanted) }
        updateBackdrop()
        updateGlassLook()
        updateText()
        updatePlayer()
        refreshWallpaperSlice()
        needsLayout = true
        pictureHost.needsLayout = true
    }

    /// A Now Playing widget shows the Spotify player in place of a picture and words.
    private func updatePlayer() {
        guard widget.kind == .nowPlaying else {
            playerHost?.removeFromSuperview()
            playerHost = nil
            clip.isHidden = false
            return
        }
        clip.isHidden = true
        textView.isHidden = true
        let tile = NowPlayingTile(center: store.nowPlaying, interaction: playerInteraction,
                                  lightText: glassLook?.lightText ?? !widget.style.isTile,
                                  ownBackground: !widget.style.isTile,
                                  cornerRadius: CGFloat(widget.cornerRadius))
        if let host = playerHost {
            host.rootView = tile
        } else {
            let host = NSHostingView(rootView: tile)
            host.sizingOptions = []
            pictureHost.addSubview(host)
            playerHost = host
        }
    }

    /// Where a Now Playing widget's player sits within its frame (bottom-left origin), for the full view's
    /// opening animation.
    static func playerContentRect(of widget: Widget) -> CGRect {
        let frame = widget.frame
        let pad = widget.style.isTile ? max(0, min(CGFloat(widget.padding), min(frame.width, frame.height) / 2 - 8)) : 0
        let inner = NowPlayingTile.innerPadding(ownBackground: !widget.style.isTile)
        return frame.insetBy(dx: pad + inner, dy: pad + inner)
    }

    private static func source(for widget: Widget, in store: WidgetStore) -> Source {
        if widget.kind == .nowPlaying { return .nothing(onTile: true) }
        if let file = widget.imageFile, let facts = store.images.facts(for: file) {
            return facts.animated ? .animation(file) : .still(file, mirrored: widget.mirrored)
        }
        if widget.isTextOnly { return .nothing(onTile: widget.style.isTile) }
        if store.appIcon(for: widget.action) != nil { return .appIcon(widget.action.target) }
        return .placeholder(onTile: widget.style.isTile)
    }

    private func load(_ wanted: Source) {
        source = wanted
        loadedPixels = 0
        isPlaceholder = false
        imageView.contentTintColor = nil
        clip.layer?.backgroundColor = NSColor.clear.cgColor
        switch wanted {
        case .still(let file, let mirrored):
            let pixels = ImageLibrary.bucket(for: neededPixels)
            imageView.image = store.images.picture(file, maxPixel: pixels, mirrored: mirrored)
            loadedPixels = pixels
        case .animation(let file):
            imageView.image = store.images.animation(file)
            imageView.animates = isOnScreen
        case .appIcon:
            imageView.image = store.appIcon(for: widget.action)
        case .placeholder(let onTile):
            let config = NSImage.SymbolConfiguration(pointSize: 48, weight: .regular)
            imageView.image = NSImage(systemSymbolName: "photo.badge.plus", accessibilityDescription: "No image yet")?
                .withSymbolConfiguration(config)
            // On a tile the tile itself is the background; a bare placeholder needs its own.
            imageView.contentTintColor = onTile ? .secondaryLabelColor : .white
            if !onTile { clip.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 0.82).cgColor }
            isPlaceholder = true
        case .nothing(let onTile):
            imageView.image = nil
            // Words alone would take clicks only on the letters themselves. A fill too faint to see
            // makes the whole box clickable (a tile already is).
            if !onTile { clip.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.012).cgColor }
        }
    }

    /// How many pixels the picture's longer side covers on screen.
    private var neededPixels: Int {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let shown = max(imageView.frame.width, imageView.frame.height)
        let box = CGFloat(max(widget.width, widget.height))
        return Int((max(shown, box) * scale).rounded(.up))
    }

    /// Loads a larger version of the picture once the widget has grown past the one showing. Held
    /// back a moment, so dragging a corner doesn't decode the picture at every step.
    private func sharpenSoonIfNeeded() {
        guard case .still = source, !sharpenScheduled, ImageLibrary.bucket(for: neededPixels) > loadedPixels else { return }
        sharpenScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self = self else { return }
            self.sharpenScheduled = false
            guard case .still(let file, let mirrored) = self.source else { return }
            let pixels = ImageLibrary.bucket(for: self.neededPixels)
            guard pixels > self.loadedPixels else { return }
            self.imageView.image = self.store.images.picture(file, maxPixel: pixels, mirrored: mirrored)
            self.loadedPixels = pixels
        }
    }

    /// Animated pictures stop while nothing of the widget can be seen, to save power.
    func setOnScreen(_ visible: Bool) {
        isOnScreen = visible
        if case .animation = source { imageView.animates = visible }
        // The player's progress bar stops moving while nobody can see it.
        if playerInteraction.visible != visible { playerInteraction.visible = visible }
    }

    // MARK: Words

    private func updateText() {
        // On a tile the words stay upright with the tile; on a bare picture they turn with it.
        let parent: NSView = widget.style.isTile ? pictureHost : clip
        if textView.superview !== parent { parent.addSubview(textView) }
        textView.isHidden = widget.text.isEmpty || widget.kind == .nowPlaying
        textView.spec = widget.text
        textView.onTile = widget.style.isTile
        textView.lightText = glassLook?.lightText ?? false
        textView.string = widget.text.isEmpty ? "" : LiveText.render(widget.text.content)
    }

    /// How often the words have to be redrawn to stay right (a clock: every minute).
    var textCadence: LiveText.Cadence {
        widget.text.isEmpty ? .never : LiveText.cadence(of: widget.text.content)
    }

    /// Fills the live words in again. Called by the window manager when the clock ticks.
    func refreshLiveText(_ context: LiveText.Context = LiveText.Context()) {
        guard !widget.text.isEmpty else { return }
        textView.string = LiveText.render(widget.text.content, context)
    }

    // MARK: Tile

    /// Swaps the tile behind the picture when the style changes.
    private func updateBackdrop() {
        guard widget.style != backdropStyle else { return }
        backdropStyle = widget.style
        frostedRadius = -1
        pictureHost.removeFromSuperview()
        backdrop?.removeFromSuperview()
        backdrop = nil
        wallpaperView.removeFromSuperview()
        rimView.removeFromSuperview()
        glassLook = nil
        switch widget.style {
        case .plain:
            addSubview(pictureHost)
            return
        case .glass, .clearGlass:
            if #available(macOS 26.0, *) {
                // The same material Apple's own widgets and controls use.
                let glass = NSGlassEffectView()
                glass.contentView = pictureHost
                backdrop = glass
                addSubview(wallpaperView) // under the glass, which bends what is behind it
            } else {
                backdrop = Self.makeFrosted(holding: pictureHost) // closest look before macOS 26
            }
        case .frosted:
            backdrop = Self.makeFrosted(holding: pictureHost)
        }
        if let backdrop = backdrop { addSubview(backdrop) }
        if wallpaperView.superview != nil { addSubview(rimView) }
    }

    /// The glass follows the widget's style and, for Liquid Glass, the look of Apple's widgets on this Mac.
    private func updateGlassLook() {
        guard #available(macOS 26.0, *), let glass = backdrop as? NSGlassEffectView else {
            glassLook = nil
            return
        }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let look = GlassLook.make(for: widget.style, system: DesktopPicture.shared.systemStyle, darkMode: dark)
        guard look != glassLook else { return }
        glassLook = look
        glass.style = look.clear ? .clear : .regular
        glass.tintColor = look.tint
        textView.lightText = look.lightText
        needsLayout = true
    }

    /// Puts the slice of the wallpaper this tile covers behind its glass. With a wallpaper that isn't a
    /// single still picture there is none, and the glass shows the desktop through the window instead.
    private func refreshWallpaperSlice() {
        guard wallpaperView.superview != nil, let layer = wallpaperView.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true) // follow a drag exactly
        if let backdrop = DesktopPicture.shared.backdrop(for: widget.frame) {
            if layer.contents as AnyObject? !== backdrop.image { layer.contents = backdrop.image }
            layer.contentsRect = backdrop.unitRect(for: widget.frame)
            wallpaperView.isHidden = false
        } else {
            layer.contents = nil
            wallpaperView.isHidden = true
        }
        CATransaction.commit()
    }

    /// Called when the wallpaper or the Mac's widget style changes.
    func desktopPictureChanged() {
        updateGlassLook()
        updatePlayer()
        refreshWallpaperSlice()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateGlassLook()
        updatePlayer()
    }

    private static func makeFrosted(holding content: NSView) -> NSVisualEffectView {
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active // stay frosted even though a widget window is never the active one
        effect.addSubview(content)
        return effect
    }

    /// A stretchable rounded-rectangle mask, the supported way to round a behind-window blur.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    private var tileRadius: CGFloat {
        min(CGFloat(widget.cornerRadius), min(bounds.width, bounds.height) / 2)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        if wallpaperView.superview != nil {
            wallpaperView.frame = bounds
            wallpaperView.layer?.cornerRadius = tileRadius
            rimView.frame = bounds
            rimView.update(radius: tileRadius, strength: glassLook?.rim ?? 0)
        }
        if let backdrop = backdrop {
            backdrop.frame = bounds
            if #available(macOS 26.0, *), let glass = backdrop as? NSGlassEffectView {
                glass.cornerRadius = tileRadius // the glass view sizes its content view itself
            } else if let effect = backdrop as? NSVisualEffectView {
                if tileRadius != frostedRadius {
                    frostedRadius = tileRadius
                    effect.maskImage = Self.roundedMask(radius: tileRadius)
                }
                pictureHost.frame = effect.bounds
            }
        } else {
            pictureHost.frame = bounds
        }
        layoutPicture()
        window?.invalidateShadow()
    }

    private static func centered(_ size: CGSize, in rect: CGRect) -> CGRect {
        CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// Places the picture and the words. Always laid out upright first and turned afterwards, because
    /// a turned view's frame is its bounding box, not its own rectangle.
    private func layoutPicture() {
        let container = pictureHost.bounds
        guard container.width > 0, container.height > 0 else { return }
        if let player = playerHost {
            // The player stays upright, in the tile's padded area (a picture-only widget's own box).
            let pad = widget.style.isTile ? max(0, min(CGFloat(widget.padding), min(container.width, container.height) / 2 - 8)) : 0
            let box = widget.style.isTile ? container : Self.centered(CGSize(width: widget.width, height: widget.height), in: container)
            player.frame = box.insetBy(dx: pad, dy: pad)
            return
        }
        clip.frameCenterRotation = 0
        imageView.frameCenterRotation = 0
        let turn = -CGFloat(widget.rotation) // AppKit turns counter-clockwise; the saved angle is clockwise
        let radians = CGFloat(widget.rotation) * .pi / 180
        let c = abs(cos(radians)), s = abs(sin(radians))
        var imageSize: CGSize?
        if !isPlaceholder, let size = imageView.image?.size, size.width > 0, size.height > 0 { imageSize = size }

        func placeholderFrame(in box: CGRect) -> CGRect {
            guard let size = imageView.image?.size, size.width > 0, size.height > 0 else { return box }
            let room = box.insetBy(dx: box.width * 0.28, dy: box.height * 0.28)
            let scale = min(room.width / size.width, room.height / size.height)
            return Self.centered(CGSize(width: size.width * scale, height: size.height * scale), in: room)
        }

        guard widget.style.isTile else {
            // Picture only: the picture's box is the widget, and this view is that box's rotated outline.
            let box = CGSize(width: widget.width, height: widget.height)
            clip.frame = Self.centered(box, in: container)
            clip.layer?.cornerRadius = min(CGFloat(widget.cornerRadius), min(box.width, box.height) / 2)
            if let size = imageSize {
                let sx = box.width / size.width, sy = box.height / size.height
                let scale = widget.fit == .fit ? min(sx, sy) : max(sx, sy)
                imageView.frame = Self.centered(CGSize(width: size.width * scale, height: size.height * scale), in: clip.bounds)
            } else {
                imageView.frame = placeholderFrame(in: clip.bounds)
            }
            let margin = max(4, min(box.width, box.height) * 0.06) // keep words off the very edge
            textView.frame = clip.bounds.insetBy(dx: margin, dy: margin)
            clip.frameCenterRotation = turn
            sharpenSoonIfNeeded()
            return
        }

        // On a tile: the tile stays upright and the picture turns inside its padded content area.
        let pad = max(0, min(CGFloat(widget.padding), min(container.width, container.height) / 2 - 8))
        let area = container.insetBy(dx: pad, dy: pad)
        let innerRadius = max(0, tileRadius - pad) // corners concentric with the tile's
        textView.frame = area
        if let size = imageSize, widget.fit == .fit {
            // The largest box of the image's shape whose rotated outline still fits the content area.
            let scale = min(area.width / (size.width * c + size.height * s),
                            area.height / (size.width * s + size.height * c))
            let box = CGSize(width: size.width * scale, height: size.height * scale)
            clip.frame = Self.centered(box, in: area)
            clip.layer?.cornerRadius = min(innerRadius, min(box.width, box.height) / 2)
            imageView.frame = clip.bounds
            clip.frameCenterRotation = turn
        } else {
            // Fill: the content area is the clip, and the image turns inside it, scaled to cover it.
            clip.frame = area
            clip.layer?.cornerRadius = min(innerRadius, min(area.width, area.height) / 2)
            if let size = imageSize {
                let scale = max((area.width * c + area.height * s) / size.width,
                                (area.width * s + area.height * c) / size.height)
                imageView.frame = Self.centered(CGSize(width: size.width * scale, height: size.height * scale), in: clip.bounds)
                imageView.frameCenterRotation = turn
            } else {
                imageView.frame = placeholderFrame(in: clip.bounds)
            }
        }
        sharpenSoonIfNeeded()
    }

    /// Springs the widget in from a little smaller, as it appears (a Now Playing widget, when music starts).
    func springIn() {
        guard let layer = layer else { return }
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        var start = CATransform3DMakeTranslation(middle.x, middle.y, 0)
        start = CATransform3DScale(start, 0.86, 0.86, 1)
        start = CATransform3DTranslate(start, -middle.x, -middle.y, 0)
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = start
        spring.toValue = CATransform3DIdentity
        spring.mass = 1
        spring.stiffness = 170
        spring.damping = 15
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "pop")
    }

    /// Whether the spring-in is under way (for the self-test).
    var isSpringingIn: Bool { layer?.animation(forKey: "pop") != nil }

    /// The player's layout, and where `point` (in this view) falls in its contents (from their top left),
    /// on a Now Playing widget showing a song.
    func playerPoint(_ point: NSPoint) -> (layout: NowPlayingTile.Layout, point: CGPoint)? {
        guard widget.kind == .nowPlaying, let host = playerHost, !store.isArranging,
              store.nowPlaying.isConnected, let playback = store.nowPlaying.playback else { return nil }
        var local = host.convert(point, from: self)
        if !host.isFlipped { local.y = host.bounds.height - local.y }
        let inner = NowPlayingTile.innerPadding(ownBackground: !widget.style.isTile)
        let size = CGSize(width: max(0, host.bounds.width - 2 * inner), height: max(0, host.bounds.height - 2 * inner))
        return (NowPlayingTile.Layout(size: size, hasLength: playback.durationMs > 0), CGPoint(x: local.x - inner, y: local.y - inner))
    }

    /// Where the player's contents sit in this view (for the self-test to aim at its buttons).
    func playerContentFrame() -> CGRect? {
        guard let host = playerHost else { return nil }
        let inner = NowPlayingTile.innerPadding(ownBackground: !widget.style.isTile)
        return convert(host.bounds, from: host).insetBy(dx: inner, dy: inner)
    }

    private func perform(_ button: PlayerButton) {
        let center = store.nowPlaying
        switch button {
        case .previous: center.previous()
        case .playPause: center.playPause()
        case .next: center.next()
        }
    }

    /// Brief "pressed in" feedback on the picture.
    private func setPressed(_ pressed: Bool) {
        guard let layer = pictureHost.layer else { return }
        let scale: CGFloat = pressed ? 0.94 : 1
        let middle = CGPoint(x: pictureHost.bounds.midX, y: pictureHost.bounds.midY)
        var transform = CATransform3DIdentity
        transform = CATransform3DTranslate(transform, middle.x, middle.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -middle.x, -middle.y, 0)
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = layer.presentation()?.transform ?? layer.transform
        animation.toValue = transform
        animation.duration = pressed ? 0.08 : 0.18
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "press")
        layer.transform = transform
    }

    // MARK: Mouse (on the desktop; the arrange canvas takes over while arranging)

    // Every click lands on this view, and the first click counts even when another app is frontmost.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        didDrag = false
        dragStartMouse = mouseLocation()
        dragStart = widget
        // On a playing Now Playing widget, the buttons and the progress bar take their own clicks.
        if !event.modifierFlags.contains(.command), let hit = playerPoint(convert(event.locationInWindow, from: nil)) {
            if let button = hit.layout.button(at: hit.point) {
                drag = .control(button)
                playerInteraction.pressed = button
                return
            }
            if let spot = hit.layout.barFraction(at: hit.point) {
                drag = .scrub
                playerInteraction.scrub = spot
                return
            }
        }
        if event.modifierFlags.contains(.command) {
            drag = .move // ⌘-drag moves a widget without entering arrange mode
        } else {
            drag = .press
            setPressed(true)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let now = mouseLocation()
        let dx = now.x - dragStartMouse.x, dy = now.y - dragStartMouse.y
        switch drag {
        case .none:
            break
        case .control(let button):
            // Off the button it lets go; back on, it's pressed again.
            let hit = playerPoint(convert(event.locationInWindow, from: nil))
            playerInteraction.pressed = hit.flatMap { $0.layout.button(at: $0.point) } == button ? button : nil
        case .scrub:
            if let hit = playerPoint(convert(event.locationInWindow, from: nil)),
               let spot = hit.layout.barFraction(following: hit.point) {
                playerInteraction.scrub = spot
            }
        case .press:
            // Dragging away cancels the click, like a normal button.
            if !didDrag && hypot(dx, dy) > 6 {
                didDrag = true
                setPressed(false)
            }
        case .move:
            didDrag = true
            var next = dragStart
            next.x += Double(dx)
            next.y += Double(dy)
            widget = next.normalized()
            window?.setFrame(widget.windowFrame, display: true)
            refreshWallpaperSlice()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let finished = drag
        drag = .none
        switch finished {
        case .none:
            break
        case .control(let button):
            let hit = playerPoint(convert(event.locationInWindow, from: nil))
            playerInteraction.pressed = nil
            if hit.flatMap({ $0.layout.button(at: $0.point) }) == button { perform(button) }
        case .scrub:
            let hit = playerPoint(convert(event.locationInWindow, from: nil))
            let spot = hit.flatMap { $0.layout.barFraction(following: $0.point) } ?? playerInteraction.scrub
            playerInteraction.scrub = nil
            if let spot = spot { store.nowPlaying.seek(toFraction: spot) }
        case .press:
            if !didDrag {
                setPressed(false)
                manager?.runAction(for: widget.id)
            }
        case .move:
            if didDrag { manager?.commit([widget], title: "Move") }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        manager?.contextMenu(for: widget.id)
    }

    // MARK: VoiceOver (a widget is a button named after itself)

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { widget.name }

    private var playerDescription: String? {
        guard widget.kind == .nowPlaying, let playing = store.nowPlaying.playback else { return nil }
        return playing.artist.isEmpty ? playing.title : "\(playing.title), \(playing.artist)"
    }
    override func accessibilityHelp() -> String? { widget.kind == .nowPlaying ? "Opens Now Playing" : widget.action.summary }
    override func accessibilityValue() -> Any? { playerDescription ?? (shownText.isEmpty ? nil : shownText) }

    /// A Now Playing widget also offers its buttons (VoiceOver's Actions menu).
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard widget.kind == .nowPlaying, let playing = store.nowPlaying.playback else { return nil }
        let center = store.nowPlaying
        return [
            NSAccessibilityCustomAction(name: playing.isPlaying ? "Pause" : "Play") { center.playPause(); return true },
            NSAccessibilityCustomAction(name: "Next") { center.next(); return true },
            NSAccessibilityCustomAction(name: "Previous") { center.previous(); return true },
        ]
    }

    override func accessibilityPerformPress() -> Bool {
        guard !store.isArranging else { return false }
        manager?.runAction(for: widget.id)
        return true
    }

    // MARK: Drop a picture on the widget to change its picture

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.hasPicture ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        store.setImage(from: sender.draggingPasteboard, for: widget.id)
    }
}
