import AppKit

/// The desktops (Spaces) macOS keeps, as the Dock lists them in its preferences (com.apple.spaces). Decal only
/// ever reads this list, and never uses the window server's private calls.
struct DesktopSnapshot: Equatable {
    struct Display: Equatable {
        /// "Main", or the display's own ID when displays have separate desktops.
        var id: String
        /// The uuids of its ordinary desktops, in order. Full-screen apps' spaces are left out.
        var desktops: [String]
        /// The desktop showing on it, if that is an ordinary desktop.
        var current: String?
        /// True while a full-screen app is showing on it.
        var currentIsFullScreen: Bool
    }

    var displays: [Display]

    func display(_ id: String) -> Display? { displays.first { $0.id == id } }

    /// The ordinary desktop showing on each display.
    var showing: [DesktopID] {
        displays.compactMap { display in display.current.map { DesktopID(display: display.id, uuid: $0) } }
    }

    /// "2" for the second desktop of its display, nil if it isn't in the list.
    func number(of desktop: DesktopID) -> Int? {
        display(desktop.display)?.desktops.firstIndex(of: desktop.uuid).map { $0 + 1 }
    }
}

enum DesktopList {
    /// Reads the Dock's list through the preferences system (read only). Nil if it can't be read or
    /// isn't in the expected form.
    static func read() -> DesktopSnapshot? {
        parse(CFPreferencesCopyAppValue("SpacesDisplayConfiguration" as CFString, "com.apple.spaces" as CFString))
    }

    /// The list's form, as found on macOS 26: Management Data › Monitors › [Display Identifier, Current Space,
    /// Spaces › [uuid, type]], where type 0 is an ordinary desktop and other types are full-screen apps. A display
    /// that isn't connected keeps only a "Collapsed Space", and is left out.
    static func parse(_ value: Any?) -> DesktopSnapshot? {
        guard let configuration = value as? [String: Any],
              let management = configuration["Management Data"] as? [String: Any],
              let monitors = management["Monitors"] as? [[String: Any]] else { return nil }
        func type(_ space: [String: Any]) -> Int { (space["type"] as? NSNumber)?.intValue ?? -1 }
        var displays: [DesktopSnapshot.Display] = []
        for monitor in monitors {
            guard let id = monitor["Display Identifier"] as? String,
                  let spaces = monitor["Spaces"] as? [[String: Any]], !spaces.isEmpty else { continue }
            let desktops = spaces.filter { type($0) == 0 }.compactMap { $0["uuid"] as? String }
            let current = monitor["Current Space"] as? [String: Any]
            let currentType = current.map(type)
            displays.append(DesktopSnapshot.Display(
                id: id, desktops: desktops,
                current: currentType == 0 ? current?["uuid"] as? String : nil,
                currentIsFullScreen: currentType.map { $0 != 0 } ?? false))
        }
        return displays.isEmpty ? nil : DesktopSnapshot(displays: displays)
    }

    /// The display ID the Dock's list uses for a screen: its own ID when listed, else "Main" for the screen
    /// with the menu bar (which is how a single display, or shared desktops, are listed).
    static func displayID(for screen: NSScreen?, in snapshot: DesktopSnapshot) -> String? {
        guard let screen = screen else { return snapshot.displays.first?.id }
        if let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
           let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
           let text = CFUUIDCreateString(nil, uuid) as String?,
           snapshot.display(text) != nil {
            return text
        }
        if screen == NSScreen.screens.first, snapshot.display("Main") != nil { return "Main" }
        return snapshot.displays.count == 1 ? snapshot.displays[0].id : nil
    }
}

/// When the Dock's list can't be read: tiny invisible windows, one per desktop visited, tell desktops apart
/// for the rest of the session (a window stays on the desktop it was put on, and macOS says whether it is on
/// the desktop showing). They don't survive a restart, which is why Decal then asks again.
final class DesktopMarkers {
    private var marks: [(window: NSWindow, layout: UUID?)] = []

    /// Which mark is on the desktop showing, if this desktop has been marked. Replaceable for the self-test.
    lazy var markShowing: () -> Int? = { [unowned self] in self.marks.firstIndex { $0.window.isOnActiveSpace } }

    func layout(at index: Int) -> UUID? { index < marks.count ? marks[index].layout : nil }

    /// Marks the desktop showing (or re-marks it) as having this layout of its own (nil: none).
    @discardableResult
    func mark(layout: UUID?) -> Int {
        if let index = markShowing() {
            marks[index].layout = layout
            return index
        }
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.alphaValue = 0.01 // nothing to see, but still a window on this desktop
        window.collectionBehavior = [.stationary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        marks.append((window, layout))
        return marks.count - 1
    }

    /// Forgets a layout everywhere (it was deleted, or now shows on all desktops).
    func forget(_ layout: UUID) {
        for index in marks.indices where marks[index].layout == layout { marks[index].layout = nil }
    }
}

/// Follows which desktop is showing: when macOS announces a desktop change, puts on that desktop's own layout,
/// or the layout for all desktops (with its wallpaper put on this desktop too). Full-screen apps are ignored.
final class DesktopTracker {
    enum Place: Equatable {
        case desktop(DesktopID)
        case fullScreen
        /// The Dock's list can't be read.
        case unknown
    }

    private weak var store: WidgetStore?
    private(set) var lastSnapshot: DesktopSnapshot?
    private var observer: NSObjectProtocol?
    private var pending: DispatchWorkItem?
    let markers = DesktopMarkers()

    /// Reads the Dock's desktop list. Replaceable, so the self-test can play the Dock.
    var read: () -> DesktopSnapshot? = { DesktopList.read() }
    /// The display the pointer is on, to choose between displays that changed together. Replaceable.
    var pointerDisplay: (DesktopSnapshot) -> String? = { snapshot in
        let pointer = NSEvent.mouseLocation
        return DesktopList.displayID(for: NSScreen.screens.first { $0.frame.contains(pointer) }, in: snapshot)
    }
    /// Asks which layout goes with a desktop Decal can't identify (nil: the layout for all desktops). Replaceable.
    var ask: ([Layout]) -> UUID? = { DesktopTracker.askWhichLayout($0) }
    /// Whether a full-screen app is showing; used only when the list can't be read. Replaceable.
    var fullScreenAppShowing: () -> Bool = { DesktopTracker.frontAppIsFullScreen() }
    /// The Dock may update its list just after announcing a change: how long to wait between looks.
    var retryDelays: [TimeInterval] = [0.05, 0.1, 0.2, 0.3, 0.5, 0.8]

    init(store: WidgetStore) {
        self.store = store
    }

    deinit {
        if let observer = observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    /// Starts following desktop changes, and puts on the layout of the desktop showing now (leaving the wallpaper).
    /// The self-test passes `observing: false` and announces changes itself.
    func start(observing: Bool = true) {
        if observing && observer == nil {
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.desktopChanged() }
        }
        guard let snapshot = read() else { return }
        lastSnapshot = snapshot
        store?.forgetDeletedDesktops(snapshot)
        if let here = choose(snapshot.showing, in: snapshot) { store?.arrived(at: here, reapplyWallpaper: false) }
    }

    /// Where "this desktop" is for a window on `screen`.
    func place(on screen: NSScreen?) -> Place {
        guard let snapshot = read() else { return fullScreenAppShowing() ? .fullScreen : .unknown }
        lastSnapshot = lastSnapshot ?? snapshot
        guard let id = DesktopList.displayID(for: screen, in: snapshot), let display = snapshot.display(id) else { return .unknown }
        if let current = display.current { return .desktop(DesktopID(display: id, uuid: current)) }
        return display.currentIsFullScreen ? .fullScreen : .unknown
    }

    /// "Desktop 2", or "Desktop 2 on the second display" with several displays; nil if it isn't in the list now.
    func label(for desktop: DesktopID) -> String? {
        guard let snapshot = lastSnapshot ?? read(), let number = snapshot.number(of: desktop) else { return nil }
        guard snapshot.displays.count > 1, let index = snapshot.displays.firstIndex(where: { $0.id == desktop.display }) else {
            return "Desktop \(number)"
        }
        let ordinals = ["first", "second", "third", "fourth", "fifth"]
        return "Desktop \(number) on the \(index < ordinals.count ? ordinals[index] : "other") display"
    }

    /// macOS announced a desktop change.
    func desktopChanged() {
        pending?.cancel()
        look(attempt: 0)
    }

    private func look(attempt: Int) {
        guard let snapshot = read() else { return unidentifiedDesktopShowing() }
        let arrivals = Self.arrivals(from: lastSnapshot, to: snapshot)
        let wentFullScreen = snapshot.displays.contains { display in
            display.currentIsFullScreen && !(lastSnapshot?.display(display.id)?.currentIsFullScreen ?? false)
        }
        if arrivals.isEmpty && !wentFullScreen && attempt < retryDelays.count {
            let work = DispatchWorkItem { [weak self] in self?.look(attempt: attempt + 1) }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + retryDelays[attempt], execute: work)
            return
        }
        lastSnapshot = snapshot
        store?.forgetDeletedDesktops(snapshot)
        // A full-screen app, or no change to an ordinary desktop: nothing to do.
        guard let here = choose(arrivals, in: snapshot) else { return }
        store?.arrived(at: here)
    }

    /// The ordinary desktops that have just come up, on whichever displays changed.
    static func arrivals(from old: DesktopSnapshot?, to new: DesktopSnapshot) -> [DesktopID] {
        new.displays.compactMap { display in
            guard let current = display.current else { return nil }
            if let before = old?.display(display.id), before.current == current { return nil }
            return DesktopID(display: display.id, uuid: current)
        }
    }

    /// With separate desktops per display, a change shows on one display: prefer the one the pointer is on.
    private func choose(_ candidates: [DesktopID], in snapshot: DesktopSnapshot) -> DesktopID? {
        guard candidates.count > 1 else { return candidates.first }
        let pointer = pointerDisplay(snapshot)
        return candidates.first { $0.display == pointer } ?? candidates.first { $0.display == "Main" } ?? candidates.first
    }

    // MARK: When the list can't be read

    /// Recognizes the desktop by its mark from earlier this session, or asks once which layout goes with it.
    private func unidentifiedDesktopShowing() {
        guard let store = store, !fullScreenAppShowing() else { return }
        if let index = markers.markShowing() {
            store.arrived(ownLayout: markers.layout(at: index))
            return
        }
        let choices = store.layouts.filter { $0.showOn.isOneDesktop }
        let chosen = choices.isEmpty ? nil : ask(choices)
        markers.mark(layout: chosen)
        store.arrived(ownLayout: chosen)
    }

    static func askWhichLayout(_ choices: [Layout]) -> UUID? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Which layout goes with this desktop?"
        alert.informativeText = "Decal can't read macOS's list of desktops, so it asks once on each desktop after a restart."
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
