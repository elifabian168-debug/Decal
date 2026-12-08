import AppKit
import Combine
import SwiftUI

extension NSWindow {
    /// See-through: only what its views draw shows, and no window shadow (a widget's panel sets its own, per widget).
    /// Decal keeps its windows itself, so closing one doesn't release it.
    func makeSeeThrough() {
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
    }
}

/// A borderless, transparent window holding one widget. It never takes keyboard focus,
/// so clicking a widget doesn't pull you out of the app you're in.
final class WidgetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The floating "Done" bar needs to accept its click even while another app is frontmost.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct ArrangeBar: View {
    @ObservedObject var store: WidgetStore
    let done: () -> Void

    private var tip: String {
        switch store.selection.count {
        case 0: return "Click a widget to select it, or drag across several. Click empty space to finish."
        case 1: return "Drag to move. Corners resize, side handles stretch, the round handle rotates. ⌘ turns snapping off."
        default: return "\(store.selection.count) selected. Drag to move them together. Delete removes them, ⌘D duplicates."
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.point.up.left").foregroundStyle(.secondary)
            Text(tip).lineLimit(1)
            Divider().frame(height: 18)
            Button { store.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless)
                .disabled(store.undoTitle == nil)
                .help(store.undoTitle ?? "Nothing to undo")
            Button { store.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(.borderless)
                .disabled(store.redoTitle == nil)
                .help(store.redoTitle ?? "Nothing to redo")
            Button("Done", action: done)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15)))
        .fixedSize()
        .frame(maxWidth: .infinity, maxHeight: .infinity) // centered in a fixed, see-through panel
    }
}

/// A menu item that runs a closure. It can also say when it is available and what it is called
/// right now ("Undo Move"); menus ask just before they open and before a shortcut runs.
/// The apps hidden while arranging (so the widgets are seen on the bare desktop), and the app that was in
/// front, to bring them back as they were afterward. Apps that were already hidden stay hidden.
struct ClearedDesktop {
    var hidden: [NSRunningApplication]
    var front: NSRunningApplication?

    static func hideOtherApps() -> ClearedDesktop {
        let me = NSRunningApplication.current
        let front = NSWorkspace.shared.frontmostApplication
        let showing = NSWorkspace.shared.runningApplications.filter {
            $0 != me && $0.activationPolicy == .regular && !$0.isHidden && !$0.isTerminated
        }
        showing.forEach { $0.hide() }
        return ClearedDesktop(hidden: showing, front: front == me ? nil : front)
    }

    func bringBack() {
        for app in hidden where !app.isTerminated { app.unhide() }
        guard let front = front, !front.isTerminated else { return }
        if #available(macOS 14.0, *) {
            front.activate()
        } else {
            front.activate(options: [])
        }
    }
}

final class ActionMenuItem: NSMenuItem, NSMenuItemValidation {
    private let handler: () -> Void
    var isAvailable: (() -> Bool)?
    var currentTitle: (() -> String)?

    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { handler() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let title = currentTitle?() { menuItem.title = title }
        return isAvailable?() ?? true
    }
}

/// Keeps one view on screen per widget, in step with the store. On the desktop each view sits in its
/// own small window, stacked in the list's order. While arranging, the views move onto a full-screen
/// canvas instead. Also keeps live words (a clock) up to date.
final class WidgetWindowManager {
    private let store: WidgetStore
    private var panels: [UUID: WidgetPanel] = [:]
    private var views: [UUID: WidgetView] = [:]
    private var occlusionObservers: [UUID: NSObjectProtocol] = [:]
    private var canvases: [ArrangeCanvas] = [] // one per screen, only while arranging
    private var subscriptions = Set<AnyCancellable>()
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isArranging = false
    private var isHidden: Bool
    private var arrangeBar: NSPanel?
    private var lastOrder: [UUID] = []
    private var tickTimer: Timer?
    private var tickCadence = LiveText.Cadence.never

    /// Set by the app delegate: opens the Studio window, optionally selecting a widget.
    var onOpenStudio: ((UUID?) -> Void)?
    /// The full Now Playing view.
    private(set) lazy var nowPlayingViewer = NowPlayingWindowController(center: store.nowPlaying)
    /// Now Playing widgets fading in, and fading out (then hidden).
    private var arriving: Set<UUID> = []
    private var leaving: Set<UUID> = []
    /// Whether to leave out the spring as widgets appear (Reduce Motion). Replaceable for the self-test.
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// While arranging, other apps are hidden so the widgets are seen on the real desktop. These are
    /// replaceable, so the self-test never hides your apps.
    var clearDesktop: () -> ClearedDesktop = ClearedDesktop.hideOtherApps
    var restoreDesktop: (ClearedDesktop) -> Void = { $0.bringBack() }
    private var cleared: ClearedDesktop?

    // For the self-test:
    var arrangeCanvases: [ArrangeCanvasView] { canvases.map { $0.view } }
    func view(for id: UUID) -> WidgetView? { views[id] }
    /// How often live words are being refreshed right now.
    var liveTextCadence: LiveText.Cadence { tickTimer?.isValid == true ? tickCadence : .never }

    init(store: WidgetStore) {
        self.store = store
        isHidden = store.isHidden
        // @Published emits the new value just before it is stored, so always use the value handed in.
        store.$widgets
            .sink { [weak self] widgets in self?.sync(widgets) }
            .store(in: &subscriptions)
        store.$isArranging
            .removeDuplicates()
            .sink { [weak self] on in self?.setArranging(on) }
            .store(in: &subscriptions)
        store.$selection
            .removeDuplicates()
            .sink { [weak self] ids in self?.canvases.forEach { $0.view.select(ids) } }
            .store(in: &subscriptions)
        store.$isHidden
            .removeDuplicates()
            .sink { [weak self] hidden in self?.setHidden(hidden) }
            .store(in: &subscriptions)
        // Now Playing widgets leave the desktop while nothing plays. (Delivered after the change.)
        store.nowPlaying.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.applyPlayerVisibility(self.store.widgets)
            }
            .store(in: &subscriptions)

        let local = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        let watch: [(NotificationCenter, Notification.Name, (WidgetWindowManager) -> Void)] = [
            (workspace, NSWorkspace.didWakeNotification, { $0.tick() }),
            (local, .NSSystemClockDidChange, { $0.tick() }),
            (local, .NSSystemTimeZoneDidChange, { $0.tick() }),
            (local, NSLocale.currentLocaleDidChangeNotification, { $0.tick() }),
            (local, NSApplication.didChangeScreenParametersNotification, { $0.screensChanged() }),
            (local, DesktopPicture.didChange, { manager in manager.views.values.forEach { $0.desktopPictureChanged() } }),
            (local, WidgetStore.wallpaperDidChange, { _ in DesktopPicture.shared.refresh() }),
        ]
        for (center, name, handler) in watch {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                if let self = self { handler(self) }
            }
            observers.append((center, token))
        }
    }

    deinit {
        tickTimer?.invalidate()
        observers.forEach { $0.0.removeObserver($0.1) }
        occlusionObservers.values.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: Keeping views in step with the store

    private func sync(_ widgets: [Widget]) {
        let live = Set(widgets.map { $0.id })
        for id in Array(panels.keys) where !live.contains(id) {
            canvases.forEach { $0.view.release(id) }
            views[id]?.removeFromSuperview()
            views[id] = nil
            if let token = occlusionObservers.removeValue(forKey: id) { NotificationCenter.default.removeObserver(token) }
            panels[id]?.orderOut(nil)
            panels[id] = nil
        }
        var created = false
        for widget in widgets {
            if panels[widget.id] == nil {
                makePanel(for: widget)
                created = true
            }
            guard let panel = panels[widget.id], let view = views[widget.id] else { continue }
            if isArranging {
                // The view belongs on the canvas of whichever screen shows most of the widget.
                guard let home = canvas(for: widget) else { continue }
                if !home.view.holds(widget.id) {
                    canvases.forEach { $0.view.release(widget.id) }
                    if panel.contentView === view { panel.contentView = NSView() }
                    panel.orderOut(nil)
                    home.view.adopt(view, for: widget)
                    view.setOnScreen(true)
                }
            } else {
                configure(panel, with: widget)
                if panel.frame != widget.windowFrame { panel.setFrame(widget.windowFrame, display: true) }
                view.apply(widget)
            }
        }
        let order = widgets.map { $0.id }
        if isArranging {
            canvases.forEach { $0.view.update(widgets) }
        } else if created || order != lastOrder {
            restack(widgets)
        }
        lastOrder = order
        scheduleTick(for: widgets)
        // Glass tiles need to know the wallpaper behind them; nothing is watched without one.
        DesktopPicture.shared.setWatching(widgets.contains { $0.style == .glass || $0.style == .clearGlass })
        // Spotify is only asked what's playing while a Now Playing widget exists.
        store.nowPlaying.widgetsPresent = widgets.contains { $0.kind == .nowPlaying }
        applyPlayerVisibility(widgets)
    }

    /// A Now Playing widget is on the desktop only while there is something to show: a song, or a
    /// request to connect Spotify. (While arranging, every widget shows.) It springs in as music starts
    /// and fades away when it stops.
    private func applyPlayerVisibility(_ widgets: [Widget]) {
        guard !isArranging, !isHidden else { return }
        let show = store.nowPlaying.showsPlayer
        var revealed = false
        for widget in widgets where widget.kind == .nowPlaying {
            guard let panel = panels[widget.id] else { continue }
            if show && (!panel.isVisible || leaving.contains(widget.id)) {
                popIn(panel, widget)
                revealed = true
            } else if !show && panel.isVisible && !leaving.contains(widget.id) {
                popOut(panel, widget.id)
            }
        }
        if revealed { restack(widgets) }
    }

    /// Whether a widget's window belongs on screen now (a Now Playing widget only while it has something to show).
    private func belongsOnScreen(_ widget: Widget) -> Bool {
        widget.kind != .nowPlaying || store.nowPlaying.showsPlayer
    }

    private func popIn(_ panel: WidgetPanel, _ widget: Widget) {
        let id = widget.id
        leaving.remove(id)
        arriving.insert(id)
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        let still = reduceMotion()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = still ? 0.2 : 0.32
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = CGFloat(min(max(widget.opacity, 0.1), 1))
        }, completionHandler: { [weak self] in
            self?.arriving.remove(id)
        })
        if !still { views[id]?.springIn() }
    }

    private func popOut(_ panel: WidgetPanel, _ id: UUID) {
        arriving.remove(id)
        leaving.insert(id)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak panel] in
            // Unless it was asked back meanwhile.
            guard let self = self, let panel = panel, self.leaving.remove(id) != nil else { return }
            panel.orderOut(nil)
            if let widget = self.store.widgets.first(where: { $0.id == id }) {
                panel.alphaValue = CGFloat(min(max(widget.opacity, 0.1), 1))
            }
        })
    }

    private func makePanel(for widget: Widget) {
        let panel = WidgetPanel(contentRect: widget.windowFrame,
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.makeSeeThrough()
        panel.hidesOnDeactivate = false // panels hide when their app is inactive unless told not to
        panel.isMovable = false // moving is handled by Decal itself
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.canHide = false // ⌘H hides the Studio, never the widgets
        // `ignoresMouseEvents` is deliberately never set (see WidgetView): left alone, clicks on the
        // window's see-through parts reach whatever is underneath.
        let view = WidgetView(widget: widget, store: store)
        view.manager = self
        panel.contentView = view
        panels[widget.id] = panel
        views[widget.id] = view
        // Animated pictures stop while their window is covered or off screen.
        occlusionObservers[widget.id] = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main
        ) { [weak self, weak panel, weak view] _ in
            guard let self = self, !self.isArranging, let panel = panel, let view = view else { return }
            view.setOnScreen(panel.occlusionState.contains(.visible))
        }
        if !isArranging {
            configure(panel, with: widget)
            if !isHidden && belongsOnScreen(widget) { panel.orderFrontRegardless() }
        }
    }

    private func configure(_ panel: WidgetPanel, with widget: Widget) {
        let alpha = CGFloat(min(max(widget.opacity, 0.1), 1))
        // (A Now Playing widget fading in or out carries its own opacity until it's done.)
        if panel.alphaValue != alpha && !arriving.contains(widget.id) && !leaving.contains(widget.id) { panel.alphaValue = alpha }
        if panel.hasShadow != widget.shadow { panel.hasShadow = widget.shadow }
        let level: NSWindow.Level
        let behavior: NSWindow.CollectionBehavior
        if widget.layer == .floating {
            level = .floating
            behavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        } else {
            // One step above Finder's desktop icons: below every app window, but still clickable.
            // (Anything lower sits under Finder's desktop, which swallows the clicks.)
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            behavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        }
        if panel.level != level { panel.level = level }
        if panel.collectionBehavior != behavior { panel.collectionBehavior = behavior }
        panel.setAccessibilityTitle(widget.name)
    }

    /// Puts the widget windows in the list's order: later widgets in front of earlier ones.
    private func restack(_ widgets: [Widget]) {
        guard !isArranging, !isHidden else { return }
        var lowest: [Int: WidgetPanel] = [:] // the panel each new one goes just above, per window level
        for widget in widgets {
            guard let panel = panels[widget.id], panel.isVisible else { continue }
            if let below = lowest[panel.level.rawValue] { panel.order(.above, relativeTo: below.windowNumber) }
            lowest[panel.level.rawValue] = panel
        }
    }

    // MARK: Hiding

    private func setHidden(_ hidden: Bool) {
        guard hidden != isHidden else { return }
        isHidden = hidden
        store.nowPlaying.widgetsHidden = hidden // nothing to show what plays: Spotify needn't be asked
        guard !isArranging else { return }
        if hidden {
            panels.values.forEach { $0.orderOut(nil) }
        } else {
            for widget in store.widgets where belongsOnScreen(widget) { panels[widget.id]?.orderFrontRegardless() }
            restack(store.widgets)
            applyPlayerVisibility(store.widgets)
        }
        tick()
    }

    // MARK: Arrange mode

    private func canvas(for widget: Widget) -> ArrangeCanvas? {
        canvases.mostOverlapping(widget.boundingBox) { $0.view.screenFrame }
    }

    private func setArranging(_ on: Bool) {
        guard on != isArranging else { return }
        isArranging = on
        if on {
            if isHidden { store.isHidden = false } // arranging shows the widgets
            arriving.removeAll()
            leaving.removeAll()
            cleared = clearDesktop() // the widgets on the real desktop, with other apps out of the way
            canvases = NSScreen.screens.map { ArrangeCanvas(screen: $0, store: store, manager: self) }
            canvases.forEach { $0.view.select(store.selection) }
            sync(store.widgets) // moves every widget's view onto a canvas and hides its own window
            canvases.forEach { $0.show() }
            showArrangeBar()
        } else {
            for (id, view) in views {
                view.removeFromSuperview()
                view.alphaValue = 1 // on the desktop the window carries the opacity
                panels[id]?.contentView = view
            }
            canvases.forEach { $0.close() }
            canvases = []
            if let apps = cleared { restoreDesktop(apps) } // the apps come back as they were
            cleared = nil
            sync(store.widgets) // window frames and layers
            if !isHidden { for widget in store.widgets where belongsOnScreen(widget) { panels[widget.id]?.orderFrontRegardless() } }
            restack(store.widgets)
            applyPlayerVisibility(store.widgets)
            hideArrangeBar()
        }
    }

    private func screensChanged() {
        // The canvases were made for the old screens; finish rather than leave them misplaced.
        if isArranging { store.isArranging = false }
        // Widgets of a display that went away wait on another; those of one that came back return to it.
        store.fitToScreens()
    }

    // MARK: Displays

    /// A menu of the displays, to move `ids` to one (each keeping its place relative to the screen).
    func displayMenu(_ title: String, ids: Set<UUID>) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        let chosen = store.widgets.filter { ids.contains($0.id) }
        for screen in NSScreen.screens {
            let target = screen.visibleFrame
            let entry = ActionMenuItem(screen.localizedName) { [weak self] in self?.store.move(ids, toScreen: target) }
            let here = !chosen.isEmpty && chosen.allSatisfy { WidgetStore.visibleFrame(around: $0.boundingBox) == target }
            entry.state = here ? .on : .off
            menu.addItem(entry)
        }
        item.submenu = menu
        return item
    }

    /// Shows a dragged widget on the other displays' arrange canvases as it crosses over to them.
    func showCrossing(_ ghosts: [(image: NSImage?, frame: CGRect)], from source: ArrangeCanvasView?) {
        for canvas in canvases where canvas.view !== source { canvas.view.showGhosts(ghosts) }
    }

    private func showArrangeBar() {
        guard arrangeBar == nil, let screen = NSScreen.main else { return }
        let host = FirstMouseHostingView(rootView: ArrangeBar(store: store, done: { [weak self] in
            self?.store.isArranging = false
        }))
        host.sizingOptions = [] // the panel keeps its size; the bar centers itself in it
        let visible = screen.visibleFrame
        let size = NSSize(width: min(visible.width - 40, 1000), height: 46)
        let frame = NSRect(x: (visible.midX - size.width / 2).rounded(),
                           y: (visible.maxY - size.height - 10).rounded(),
                           width: size.width, height: size.height)
        let bar = KeyablePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        bar.makeSeeThrough()
        bar.level = .statusBar
        bar.hidesOnDeactivate = false
        bar.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        host.frame = NSRect(origin: .zero, size: size)
        bar.contentView = host
        bar.orderFrontRegardless()
        arrangeBar = bar
    }

    private func hideArrangeBar() {
        arrangeBar?.orderOut(nil)
        arrangeBar = nil
    }

    // MARK: Live words

    /// Sets a timer for the next moment any widget's words change: the next whole minute for a clock,
    /// the next second if anything shows seconds. Nothing runs when no widget has live words.
    private func scheduleTick(for widgets: [Widget]) {
        var need = LiveText.Cadence.never
        if !isHidden || isArranging {
            for widget in widgets where !widget.text.isEmpty {
                need = max(need, LiveText.cadence(of: widget.text.content))
            }
        }
        if need == tickCadence, need == .never || tickTimer?.isValid == true { return }
        tickCadence = need
        tickTimer?.invalidate()
        tickTimer = nil
        guard need != .never else { return }
        let interval: TimeInterval = need == .second ? 1 : 60
        let now = Date().timeIntervalSinceReferenceDate
        let next = (now / interval).rounded(.down) * interval + interval + 0.01
        let timer = Timer(fire: Date(timeIntervalSinceReferenceDate: next), interval: 0, repeats: false) { [weak self] _ in
            self?.tick()
        }
        timer.tolerance = need == .second ? 0.05 : 0.2
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    /// Fills in every widget's live words again, and sets the next timer. Also called after the Mac
    /// wakes, and when the clock, time zone or region changes.
    private func tick() {
        tickTimer?.invalidate()
        tickTimer = nil
        let context = LiveText.Context()
        for view in views.values where view.textCadence != .never { view.refreshLiveText(context) }
        scheduleTick(for: store.widgets)
    }

    // MARK: Called by the widget views and the canvas

    func runAction(for id: UUID) {
        guard !store.isArranging, let widget = store.widgets.first(where: { $0.id == id }) else { return }
        if widget.kind == .nowPlaying {
            // Connected: open the full view. Otherwise the Studio, where Spotify is set up.
            let center = store.nowPlaying
            // Waiting for music with nothing to show yet: a click opens Spotify.
            if center.status == .nothingPlaying && center.playback == nil { return center.openSpotify() }
            return center.isConnected ? openNowPlaying(from: id) : openStudio(selecting: id)
        }
        // A widget with no action yet opens its editor, so a fresh widget is never a dead end.
        guard widget.action.kind != .none else { return openStudio(selecting: id) }
        ActionRunner.run(widget.action) { [weak self] error in
            guard let error = error else { return }
            self?.showFailure(error, for: widget, doing: "couldn't run its action")
        }
    }

    /// Saves where a drag left widgets: their position, size and angle.
    func commit(_ dragged: [Widget], title: String, merge: String? = nil) {
        store.place(dragged, title: title, merge: merge)
    }

    func openStudio(selecting id: UUID?) {
        onOpenStudio?(id)
    }

    /// Opens the full Now Playing view, its album art growing out of the widget's (if a widget is given).
    func openNowPlaying(from id: UUID? = nil) {
        var art: CGRect?
        var screen: NSScreen?
        if let id = id, let widget = store.widgets.first(where: { $0.id == id }) {
            let content = WidgetView.playerContentRect(of: widget)
            let square = NowPlayingTile.Layout(size: content.size, hasLength: (store.nowPlaying.playback?.durationMs ?? 0) > 0,
                                               likeable: store.nowPlaying.canLike).art // from the top left
            art = CGRect(x: content.minX + square.minX, y: content.maxY - square.maxY, width: square.width, height: square.height)
            let middle = CGPoint(x: widget.frame.midX, y: widget.frame.midY)
            screen = NSScreen.screens.first { $0.frame.contains(middle) }
        }
        nowPlayingViewer.open(from: art, on: screen)
    }

    func removeBackground(_ id: UUID, mainOnly: Bool? = nil) {
        store.removeBackground(for: id, mainOnly: mainOnly) { [weak self] error in
            guard let self = self, let error = error,
                  let widget = self.store.widgets.first(where: { $0.id == id }) else { return }
            self.showFailure(error, for: widget, doing: "couldn't lose its background")
        }
    }

    /// The right-click menu. While arranging, a right-click on one of several selected widgets acts on
    /// all of them.
    func contextMenu(for id: UUID) -> NSMenu {
        let store = self.store
        let ids: Set<UUID> = store.isArranging && store.selection.contains(id) ? store.selection : [id]
        let several = ids.count > 1
        let menu = NSMenu()
        func add(_ title: String, _ handler: @escaping () -> Void) -> ActionMenuItem {
            let item = ActionMenuItem(title, handler)
            menu.addItem(item)
            return item
        }

        if !several { _ = add("Edit Widget…") { [weak self] in self?.openStudio(selecting: id) } }
        _ = add(store.isArranging ? "Done Arranging" : "Move, Resize & Rotate Widgets") {
            if !store.isArranging { store.selection = [id] } // start with this widget selected
            store.isArranging.toggle()
        }
        menu.addItem(.separator())
        _ = add("Rotate Left") { store.update(ids, title: "Rotate") { $0.rotation -= 90 } }
        _ = add("Rotate Right") { store.update(ids, title: "Rotate") { $0.rotation += 90 } }
        if NSScreen.screens.count > 1 {
            menu.addItem(displayMenu(several ? "Move \(ids.count) Widgets to Display" : "Move to Display", ids: ids))
            menu.addItem(displayMenu("Move All Widgets to Display", ids: Set(store.widgets.map { $0.id })))
        }
        if !several, let widget = store.widgets.first(where: { $0.id == id }), widget.kind == .nowPlaying {
            _ = add(store.nowPlaying.isConnected ? "Open Now Playing" : "Set Up Spotify…") { [weak self] in self?.runAction(for: id) }
            let center = store.nowPlaying
            if center.isConnected, center.playback != nil {
                for button in center.menuButtons {
                    _ = add(center.label(for: button)) { center.press(button) }
                }
            }
            _ = add("Spotify Settings…") { [weak self] in self?.openStudio(selecting: id) }
        } else if !several, let widget = store.widgets.first(where: { $0.id == id }) {
            let flip = add("Flip Horizontally") { store.update(id, title: "Flip") { $0.mirrored.toggle() } }
            flip.state = widget.mirrored ? .on : .off
            flip.isAvailable = { widget.imageFile != nil }
            let animated = widget.imageFile.flatMap { store.images.facts(for: $0)?.animated } ?? false
            if let cut = widget.cutout {
                _ = add("Restore Background") { store.restoreBackground(for: id) }
                if cut.subjects > 1 {
                    let main = add("Keep Only the Main Subject") { [weak self] in self?.removeBackground(id, mainOnly: !cut.mainOnly) }
                    main.state = cut.mainOnly ? .on : .off
                }
            } else if widget.imageFile != nil && SubjectCutout.isSupported && !animated {
                _ = add("Remove Background") { [weak self] in self?.removeBackground(id) }
            }
            let paste = add("Paste Picture") { store.setImage(from: .general, for: id) }
            paste.isAvailable = { NSPasteboard.general.hasPicture }
            _ = add("Center on Screen") {
                store.beginStep("Center on Screen")
                store.align([id], .centerX)
                store.align([id], .centerY)
                store.endStep()
            }
        }
        menu.addItem(.separator())
        if several {
            let align = NSMenu()
            for edge in AlignEdge.allCases { align.addItem(ActionMenuItem(edge.title) { store.align(ids, edge) }) }
            let alignItem = NSMenuItem(title: "Align", action: nil, keyEquivalent: "")
            alignItem.submenu = align
            menu.addItem(alignItem)
            if ids.count >= 3 {
                let spread = NSMenu()
                for axis in DistributeAxis.allCases { spread.addItem(ActionMenuItem(axis.title) { store.distribute(ids, axis) }) }
                let spreadItem = NSMenuItem(title: "Distribute", action: nil, keyEquivalent: "")
                spreadItem.submenu = spread
                menu.addItem(spreadItem)
            }
            menu.addItem(.separator())
        }
        _ = add("Bring to Front") { store.bringToFront(ids) }
        _ = add("Send to Back") { store.sendToBack(ids) }
        menu.addItem(.separator())
        _ = add(several ? "Duplicate \(ids.count) Widgets" : "Duplicate") { store.duplicate(ids) }
        _ = add(several ? "Delete \(ids.count) Widgets…" : "Delete Widget…") { [weak self] in self?.confirmDelete(ids) }
        if let undo = store.undoTitle {
            menu.addItem(.separator())
            _ = add(undo) { store.undo() }
        }
        if !store.isArranging {
            menu.addItem(.separator())
            _ = add("Hide All Widgets") { store.isHidden = true }
        }
        return menu
    }

    func confirmDelete(_ ids: Set<UUID>) {
        let chosen = store.widgets.filter { ids.contains($0.id) }
        guard let first = chosen.first else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = chosen.count == 1 ? "Delete “\(first.name)”?" : "Delete \(chosen.count) widgets?"
        alert.informativeText = "Undo in Decal's menu brings it back. Your original image files aren't touched."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { store.delete(ids, selectNeighbor: !store.isArranging) }
    }

    private func showFailure(_ message: String, for widget: Widget, doing what: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(widget.name)” \(what)"
        alert.informativeText = message
        alert.addButton(withTitle: "Edit Widget…")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn { openStudio(selecting: widget.id) }
    }
}
