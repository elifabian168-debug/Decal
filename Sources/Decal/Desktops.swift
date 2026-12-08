import AppKit
import os

/// Desktop marks: one tiny invisible window on each desktop (Space) Decal has seen. A window stays on the desktop
/// it was put on, and macOS says whether it's on the desktop showing, which tells desktops apart without the window
/// server's private calls.
///
/// (Decal used to read the Dock's own list of desktops, in com.apple.spaces. On macOS 27 that list isn't kept
/// current as you switch desktops, and macOS doesn't reliably announce the switch to an app like Decal, so neither
/// can be relied on: checked on 2026-12-03 by swiping between two desktops.)
///
/// Marks don't survive a restart. Then a desktop is recognized by its wallpaper (Decal put it there), and asked
/// about only when that can't tell.
///
/// A new window doesn't always land on the desktop showing: when Decal is assigned to a desktop in the Dock (Options ›
/// Assign To), macOS puts every new Decal window on that desktop. Then marks can't be made anywhere else; see
/// `DesktopTracker.check`. (Found on 2026-12-07: assigned to desktop 1, Decal made three marks a second on desktop 2,
/// each landing on desktop 1, and kept the window server busy.)
final class DesktopMarkers {
    struct Mark: Equatable {
        let id: Int
        /// The screen it's on: with separate desktops per display, each display's desktops are marked apart.
        let screen: String
        /// The layout this desktop has of its own; nil for a desktop that shows the layout for all desktops.
        var layout: UUID?
    }

    private(set) var marks: [Mark] = []
    private var windows: [Int: NSWindow] = [:]
    private var nextID = 1

    /// Makes a mark's window on the desktop showing, on a screen. Replaceable: the self-test makes none.
    var makeWindow: (String) -> NSWindow? = { DesktopMarkers.window(on: $0) }
    /// Whether a mark is on the desktop showing. Replaceable, so the self-test can play macOS.
    lazy var isShowing: (Mark) -> Bool = { [unowned self] mark in self.windows[mark.id]?.isOnActiveSpace ?? false }
    /// Told about each new mark (the self-test notes which pretend desktop it went on).
    var onCreate: ((Mark) -> Void)?

    func showing(on screen: String) -> [Mark] { marks.filter { $0.screen == screen && isShowing($0) } }
    func hasMark(for layout: UUID) -> Bool { marks.contains { $0.layout == layout } }

    /// Marks the desktop showing on `screen`, as having `layout` of its own (nil: none).
    @discardableResult
    func mark(layout: UUID?, on screen: String) -> Mark {
        let mark = Mark(id: nextID, screen: screen, layout: layout)
        nextID += 1
        windows[mark.id] = makeWindow(screen)
        marks.append(mark)
        onCreate?(mark)
        return mark
    }

    func setLayout(_ layout: UUID?, of id: Int) {
        if let index = marks.firstIndex(where: { $0.id == id }) { marks[index].layout = layout }
    }

    func remove(_ id: Int) {
        windows.removeValue(forKey: id)?.close()
        marks.removeAll { $0.id == id }
    }

    /// Forgets a layout everywhere (it was deleted, or now shows on all desktops).
    func forget(_ layout: UUID) {
        for index in marks.indices where marks[index].layout == layout { marks[index].layout = nil }
    }

    /// A window too small and faint to see, on the desktop showing on `screen`, that stays on that desktop.
    static func window(on screen: String) -> NSWindow? {
        let frame = (DesktopTracker.screen(for: screen) ?? NSScreen.screens.first)?.frame ?? .zero
        let window = NSWindow(contentRect: NSRect(x: frame.minX, y: frame.minY, width: 1, height: 1),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.makeSeeThrough()
        window.ignoresMouseEvents = true
        window.alphaValue = 0.01 // nothing to see, but still a window on this desktop
        window.collectionBehavior = [.ignoresCycle]
        window.isExcludedFromWindowsMenu = true
        // Decal hides itself after the full view closes; a hidden mark would make this desktop look unmarked.
        window.canHide = false
        window.orderFrontRegardless()
        return window
    }
}

/// Follows which desktop is showing, and puts on its layout: the desktop's own, or else the layout for all
/// desktops, with that layout's wallpaper put on this desktop too (macOS keeps a wallpaper per desktop).
/// Full-screen apps are ignored. It looks a few times a second (a look costs next to nothing), and also when
/// macOS announces a desktop change, if it does.
final class DesktopTracker {
    private weak var store: WidgetStore?
    let markers = DesktopMarkers()
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    /// What showed at the last look ("screen: marks"), so Decal acts only on a change.
    private var lastLook: String?
    private var screensAsleep = false

    /// Which screen's desktop decides the layout: the one with the pointer when displays have separate desktops,
    /// else the main one. Replaceable.
    var screenKey: () -> String = { DesktopTracker.decidingScreen() }
    /// Whether a full-screen app is showing (then there's no desktop to mark). Replaceable.
    var fullScreenAppShowing: () -> Bool = { DesktopTracker.frontAppIsFullScreen() }
    /// The wallpaper on the desktop showing, to recognize a desktop after a restart. Replaceable.
    var wallpaperShowing: () -> String? = { WidgetStore.readWallpaper()?.standardizedFileURL.path }
    /// Asks which layout goes with a desktop Decal can't recognize (nil: the layout for all desktops). Replaceable.
    var ask: ([Layout]) -> UUID? = { DesktopTracker.askWhichLayout($0) }
    /// Whether Decal is assigned to a desktop (or to all of them) in the Dock. Replaceable.
    var assignedInDock: () -> Bool = { DesktopTracker.isAssignedInDock() }
    /// Seconds between looks.
    var interval: TimeInterval = 0.5
    /// How long a new mark's window gets to land on the desktop showing before it's judged. Replaceable.
    var landingTime: TimeInterval = 0.8
    var now: () -> Date = { Date() }
    /// A mark just made, not yet seen on the desktop showing, and the look it was made at.
    private var newMark: (id: Int, at: Date, look: String?)?
    /// No more marks than this, whatever happens (a desktop each, with plenty to spare).
    static let maxMarks = 32
    private static let log = Logger(subsystem: "dev.decal.Decal", category: "desktops")

    init(store: WidgetStore) {
        self.store = store
    }

    deinit {
        timer?.invalidate()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        DistributedNotificationCenter.default().removeObserver(self)
    }

    /// Starts following desktop changes, and puts on the layout of the desktop showing now (leaving the wallpaper).
    /// The self-test passes `observing: false` and looks itself.
    func start(observing: Bool = true) {
        if observing && timer == nil {
            let workspace = NSWorkspace.shared.notificationCenter
            observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                   queue: .main) { [weak self] _ in self?.check() })
            for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
                observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.screensAsleep = asleep
                    if !asleep { self?.check() }
                })
            }
            let ticker = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.check() }
            ticker.tolerance = interval / 3
            RunLoop.main.add(ticker, forMode: .common)
            timer = ticker
        }
        check(arriving: false)
    }

    /// Looks which desktop is showing, and puts its layout on if that changed. `arriving` false (at launch) leaves
    /// the wallpaper as it is.
    func check(arriving: Bool = true) {
        guard let store = store, !screensAsleep else { return }
        let screen = screenKey()
        var here = markers.showing(on: screen)
        if let made = newMark {
            if here.contains(where: { $0.id == made.id }) {
                newMark = nil
                if here.count == 1 && lastLook == made.look {
                    lastLook = Self.describe(screen, here) // it landed, on the desktop it was made for, still showing
                    return
                }
                if here.count > 1 {
                    // It turned up on a desktop that has a mark of its own: not the one it was made for.
                    Self.log.notice("A new desktop mark turned up on a desktop that has one")
                    markers.remove(made.id)
                    here = markers.showing(on: screen)
                }
            } else if here.isEmpty {
                if now().timeIntervalSince(made.at) < landingTime { return } // macOS shows a new window a moment after it's made
                newMark = nil
                if assignedInDock() {
                    // Decal is assigned to a desktop in the Dock, so the mark went there, not here: no use, and wrong there.
                    Self.log.notice("A new desktop mark landed on another desktop: Decal is assigned to a desktop in the Dock")
                    markers.remove(made.id)
                } else {
                    lastLook = nil // it's on the desktop just left, so this is another one: look at it afresh
                }
            }
        }
        guard Self.describe(screen, here) != lastLook else { return }
        // A full-screen app has no desktop to mark (looked at again next time).
        if here.isEmpty && fullScreenAppShowing() { return }
        if here.count > 1 {
            // Two marks on one desktop: a desktop was deleted, and macOS moved its windows (and its mark) here.
            // The deleted desktop's layout shows on all desktops again; this desktop keeps its own mark.
            let keep = here.first { $0.layout == nil } ?? here[0]
            for mark in here where mark.id != keep.id {
                if let layout = mark.layout, layout != keep.layout { store.setShowOn(.allDesktops, for: layout) }
                markers.remove(mark.id)
            }
            here = markers.showing(on: screen)
        }
        let own: UUID?
        if let mark = here.first {
            own = mark.layout
        } else {
            own = recognize() // a desktop not seen since Decal started
            makeMark(layout: own, on: screen)
        }
        // (Not counting a mark just made: macOS says a new window is on the desktop showing before it really is.)
        lastLook = Self.describe(screen, here)
        if newMark != nil && newMark?.look == nil { newMark?.look = lastLook }
        store.arrived(ownLayout: own, reapplyWallpaper: arriving)
    }

    private func makeMark(layout: UUID?, on screen: String) {
        guard markers.marks.count < Self.maxMarks else {
            Self.log.error("Not marking another desktop: \(Self.maxMarks) marks already")
            return
        }
        newMark = (markers.mark(layout: layout, on: screen).id, now(), nil) // its look is filled in by the caller
    }

    /// "Only this desktop": the desktop showing becomes this layout's own, and only it (a desktop has at most one
    /// layout of its own, and a layout one desktop). False when this desktop can't be marked: Decal is assigned to
    /// another desktop in the Dock.
    @discardableResult
    func claim(_ layout: UUID) -> Bool {
        guard let store = store else { return false }
        let screen = screenKey()
        // (A mark just made counts: it was made for the desktop showing. Unless Decal is assigned to a desktop in the
        // Dock: then it may have landed on that one instead.)
        let here = markers.showing(on: screen)
        let seen = here.filter { $0.id != newMark?.id }
        if seen.isEmpty && assignedInDock() { return false }
        for mark in markers.marks where mark.layout == layout { markers.setLayout(nil, of: mark.id) }
        if let mark = here.first {
            if let other = mark.layout, other != layout { store.setShowOn(.allDesktops, for: other) }
            markers.setLayout(layout, of: mark.id)
        } else {
            makeMark(layout: layout, on: screen)
        }
        lastLook = Self.describe(screen, seen)
        if newMark != nil && newMark?.look == nil { newMark?.look = lastLook }
        return true
    }

    /// Which layout a desktop not seen since Decal started has of its own. Its wallpaper usually tells (Decal put
    /// it there); Decal asks only when it can't: for a layout without a wallpaper of its own.
    private func recognize() -> UUID? {
        guard let store = store else { return nil }
        let unplaced = store.layouts.filter { $0.showOn == .oneDesktop && !markers.hasMark(for: $0.id) }
        guard !unplaced.isEmpty else { return nil }
        let showing = wallpaperShowing()
        let general = store.generalLayoutID().flatMap { id in store.layouts.first { $0.id == id } }.flatMap { store.wallpaperPath(of: $0) }
        let matches = unplaced.filter { showing != nil && store.wallpaperPath(of: $0) == showing }
        if matches.count == 1 { return matches[0].id }
        // Assigned to a desktop in the Dock, Decal can't mark this one, so it would ask on every visit: it doesn't.
        guard !assignedInDock() else { return nil }
        let unclear = matches.count > 1 ? matches : unplaced.filter { layout in
            let path = store.wallpaperPath(of: layout)
            return path == nil || path == general
        }
        return unclear.isEmpty ? nil : ask(unclear)
    }

    private static func describe(_ screen: String, _ marks: [DesktopMarkers.Mark]) -> String {
        screen + ":" + marks.map { String($0.id) }.sorted().joined(separator: ",")
    }

    // MARK: Screens

    /// "Main", or with separate desktops per display, the display with the pointer.
    static func decidingScreen() -> String {
        guard NSScreen.screensHaveSeparateSpaces, NSScreen.screens.count > 1 else { return "Main" }
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }), screen != NSScreen.screens.first else {
            return "Main"
        }
        return key(of: screen)
    }

    static func key(of screen: NSScreen) -> String {
        guard let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
              let text = CFUUIDCreateString(nil, uuid) as String? else { return "Main" }
        return text
    }

    static func screen(for key: String) -> NSScreen? {
        key == "Main" ? NSScreen.screens.first : NSScreen.screens.first { Self.key(of: $0) == key }
    }

    // MARK: Asking, full-screen apps, and the Dock

    /// Whether Decal is assigned to a desktop, or to all of them, in the Dock (right-click its icon › Options ›
    /// Assign To). macOS then puts all of Decal's new windows there, so desktops can't be marked apart. Read from the
    /// Dock's own settings (com.apple.spaces), never changed.
    static func isAssignedInDock() -> Bool {
        let bindings = CFPreferencesCopyAppValue("app-bindings" as CFString, "com.apple.spaces" as CFString) as? [String: Any]
        return bindings?[(Bundle.main.bundleIdentifier ?? "dev.decal.Decal").lowercased()] != nil
    }

    /// What to do about it.
    static let dockAssignmentAdvice = "Decal is assigned to a desktop in the Dock, so it can't tell your desktops apart. Open the Studio so "
        + "Decal shows in the Dock, right-click its icon, and choose Options › Assign To › None."

    static func askWhichLayout(_ choices: [Layout]) -> UUID? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Which layout goes with this desktop?"
        alert.informativeText = "Decal can't tell this desktop apart after a restart, so it asks once."
        let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
        menu.addItem(withTitle: "None: the layout for all desktops")
        choices.forEach { menu.addItem(withTitle: $0.name) }
        alert.accessoryView = menu
        alert.addButton(withTitle: "OK")
        alert.runModal()
        let picked = menu.indexOfSelectedItem
        return picked > 0 ? choices[picked - 1].id : nil
    }

    /// Whether the frontmost app has a window filling a whole screen (only window sizes are read, which needs no
    /// permission).
    static func frontAppIsFullScreen() -> Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let sizes = NSScreen.screens.map { $0.frame.size }
        return list.contains { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid, info[kCGWindowLayer as String] as? Int == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return sizes.contains { abs($0.width - (bounds["Width"] ?? 0)) < 1 && abs($0.height - (bounds["Height"] ?? 0)) < 1 }
        }
    }
}
