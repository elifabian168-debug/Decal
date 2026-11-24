import AppKit
import Combine
import ServiceManagement
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let store = WidgetStore()
    private var windows: WidgetWindowManager!
    private var statusItem: NSStatusItem!
    private var studio: NSWindow?
    private var loginMenuItem: NSMenuItem?
    private var layoutsMenu: NSMenu?
    private var subscriptions = Set<AnyCancellable>()
    /// True while the Studio is put away so the desktop is clear for arranging.
    private var studioAwayForArranging = false

    /// While arranging, the Studio floats just above the arrange canvas, so it stays usable.
    private static let studioLevelWhileArranging = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        store.fitToScreens()
        windows = WidgetWindowManager(store: store)
        windows.onOpenStudio = { [weak self] id in self?.showStudio(selecting: id) }
        // Follow desktop changes: each desktop's own layout, or the one for all desktops.
        store.desktops.start()
        // Tell Decal's screen saver what's playing while it shows, and keep an installed copy up to date.
        store.saverFeed.start()
        ScreenSaverInstaller.updateIfOutdated()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "photo.on.rectangle.angled",
                                           accessibilityDescription: "Decal")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        store.$isArranging
            .removeDuplicates()
            .sink { [weak self] on in self?.arrangingChanged(on) }
            .store(in: &subscriptions)
        store.$wallpaperProblem
            .compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] problem in self?.showWallpaperProblem(problem) }
            .store(in: &subscriptions)

        // First run (nothing to show yet) opens the editor; otherwise stay quietly in the menu bar.
        let environment = ProcessInfo.processInfo.environment
        if store.widgets.isEmpty || environment["DECAL_OPEN_STUDIO"] == "1" {
            showStudio(selecting: nil)
        }
        // For testing: start straight in arrange mode.
        if environment["DECAL_START_ARRANGING"] == "1" {
            store.selection = Set(store.widgets.prefix(1).map { $0.id })
            store.isArranging = true
        }
    }

    /// Opening the app again while it's running (Finder, Spotlight, Dock) brings up the editor.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showStudio(selecting: nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// decal://now-playing opens the full Now Playing view (from Shortcuts, say); other decal:// links open the Studio.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme?.lowercased() == "decal" {
            switch url.host?.lowercased() {
            case "spotify-callback":
                // Spotify sending the browser back after signing in: show the Studio, now connected.
                if store.nowPlaying.receiveLink(url) {
                    showStudio(selecting: store.widgets.first { $0.kind == .nowPlaying }?.id)
                }
            case "now-playing", "nowplaying":
                windows.openNowPlaying(from: store.widgets.first { $0.kind == .nowPlaying }?.id)
            default:
                showStudio(selecting: nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.finish()
    }

    // MARK: Studio window

    private func showStudio(selecting id: UUID?) {
        if let id = id {
            store.selection = [id]
        } else if store.selection.isEmpty, let first = store.widgets.first {
            store.selection = [first.id]
        }
        if studio == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Decal Studio"
            window.contentViewController = NSHostingController(rootView: StudioView(store: store))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 860, height: 660))
            window.center()
            window.setFrameAutosaveName("DecalStudio")
            studio = window
        }
        studio?.level = store.isArranging ? Self.studioLevelWhileArranging : .normal
        store.syncWallpaper()
        // Show a Dock icon and menu bar only while the editor is open.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        studio?.makeKeyAndOrderFront(nil)
    }

    /// The Studio steps aside while arranging, so the whole desktop is free, and comes back after.
    /// (Opened while arranging, from a widget's Edit button, it floats above the canvas.)
    private func arrangingChanged(_ on: Bool) {
        guard let studio = studio else { return }
        if on {
            studio.level = Self.studioLevelWhileArranging
            if studio.isVisible {
                studio.orderOut(nil)
                studioAwayForArranging = true
            }
        } else {
            studio.level = .normal
            if studioAwayForArranging {
                studioAwayForArranging = false
                NSApp.activate(ignoringOtherApps: true)
                studio.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func showWallpaperProblem(_ problem: String) {
        store.wallpaperProblem = nil
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The wallpaper didn't change"
        alert.informativeText = problem
        alert.runModal()
    }

    private func editLayout(_ id: UUID) {
        showStudio(selecting: nil)
        store.editingLayout = id
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === studio else { return }
        store.saveNow()
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }

    // MARK: Making widgets

    private func newWidget() {
        let widget = store.addWidget()
        showStudio(selecting: widget.id)
    }

    private func newWidget(_ template: WidgetTemplate) {
        let widget = store.addWidget(template: template)
        showStudio(selecting: widget.id)
    }

    private func newWidgetFromFile() {
        NSApp.activate(ignoringOtherApps: true)
        guard let url = choosePictureFile(message: "Choose a picture for the new widget") else { return }
        let widget = store.addWidget(imageAt: url)
        showStudio(selecting: widget.id)
    }

    private func newWidgetFromClipboard() {
        guard let widget = store.addWidget(from: .general) else { return NSSound.beep() }
        showStudio(selecting: widget.id)
    }

    private func toggleArranging() {
        guard store.isArranging || !store.widgets.isEmpty else { return }
        store.isArranging.toggle()
    }

    /// New Widget's submenu, shared by the menu-bar icon and the File menu.
    private func newWidgetMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionMenuItem("Blank Widget") { [weak self] in self?.newWidget() })
        menu.addItem(ActionMenuItem("From a Picture File…") { [weak self] in self?.newWidgetFromFile() })
        let clipboard = ActionMenuItem("From the Clipboard") { [weak self] in self?.newWidgetFromClipboard() }
        clipboard.isAvailable = { NSPasteboard.general.hasPicture }
        menu.addItem(clipboard)
        menu.addItem(.separator())
        for template in WidgetTemplate.allCases {
            let item = ActionMenuItem(template.title) { [weak self] in self?.newWidget(template) }
            item.image = NSImage(systemSymbolName: template.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        return menu
    }

    // MARK: Menu bar item

    func menuNeedsUpdate(_ menu: NSMenu) {
        store.syncWallpaper() // a wallpaper just chosen in System Settings shows with its layout
        if menu === layoutsMenu {
            menu.removeAllItems()
            addLayoutItems(to: menu, withKeys: true)
            return
        }
        let loginState: NSControl.StateValue = SMAppService.mainApp.status == .enabled ? .on : .off
        guard menu === statusItem?.menu else {
            loginMenuItem?.state = loginState // the Decal app menu
            return
        }
        menu.removeAllItems()
        menu.autoenablesItems = false
        let new = NSMenuItem(title: "New Widget", action: nil, keyEquivalent: "")
        new.submenu = newWidgetMenu()
        menu.addItem(new)
        menu.addItem(ActionMenuItem("Open Studio…") { [weak self] in self?.showStudio(selecting: nil) })
        if store.nowPlaying.isConnected {
            menu.addItem(ActionMenuItem("Now Playing…") { [weak self] in
                guard let self = self else { return }
                self.windows.openNowPlaying(from: self.store.widgets.first { $0.kind == .nowPlaying }?.id)
            })
        }
        menu.addItem(.separator())
        addLayoutItems(to: menu, withKeys: false)
        menu.addItem(.separator())
        let arrange = ActionMenuItem(store.isArranging ? "Done Arranging" : "Move, Resize & Rotate Widgets") { [weak self] in
            self?.toggleArranging()
        }
        arrange.isEnabled = store.isArranging || !store.widgets.isEmpty
        menu.addItem(arrange)
        let hide = ActionMenuItem(store.isHidden ? "Show Widgets" : "Hide Widgets") { [weak self] in
            self?.store.isHidden.toggle()
        }
        hide.isEnabled = !store.widgets.isEmpty
        menu.addItem(hide)
        if NSScreen.screens.count > 1 && !store.widgets.isEmpty {
            menu.addItem(windows.displayMenu("Move All Widgets to Display", ids: Set(store.widgets.map { $0.id })))
        }
        if store.undoTitle != nil || store.redoTitle != nil {
            menu.addItem(.separator())
            if let title = store.undoTitle { menu.addItem(ActionMenuItem(title) { [weak self] in self?.store.undo() }) }
            if let title = store.redoTitle { menu.addItem(ActionMenuItem(title) { [weak self] in self?.store.redo() }) }
        }
        menu.addItem(.separator())
        let login = ActionMenuItem("Launch at Login") { [weak self] in self?.toggleLaunchAtLogin() }
        login.state = loginState
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Quit Decal") { NSApp.terminate(nil) })
    }

    /// One item per layout (the one showing is ticked), then New Layout and Name and Wallpaper.
    private func addLayoutItems(to menu: NSMenu, withKeys: Bool) {
        if #available(macOS 14.0, *) {
            menu.addItem(.sectionHeader(title: "Layouts"))
        } else {
            let header = NSMenuItem(title: "Layouts", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
        }
        for (index, layout) in store.layouts.enumerated() {
            let key = withKeys && index < 9 ? "\(index + 1)" : ""
            let title = layout.name + (store.desktopLabel(for: layout).map { " — \($0)" } ?? "")
            let item = ActionMenuItem(title, key: key, modifiers: [.control, .command]) { [weak self] in
                self?.store.switchToLayout(layout.id)
            }
            item.state = layout.id == store.activeLayoutID ? .on : .off
            if let thumbnail = store.thumbnail(for: layout.wallpaper) {
                let icon = NSImage(size: NSSize(width: 24, height: 16), flipped: false) { rect in
                    NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).addClip()
                    thumbnail.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
                    return true
                }
                item.image = icon
            }
            menu.addItem(item)
        }
        menu.addItem(ActionMenuItem("New Layout…") { [weak self] in
            guard let self = self else { return }
            self.editLayout(self.store.addLayout().id)
        })
        menu.addItem(ActionMenuItem("Name and Wallpaper…") { [weak self] in
            guard let self = self else { return }
            self.editLayout(self.store.activeLayoutID)
        })
    }

    private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = error.localizedDescription
                + "\n\nYou can add Decal yourself in System Settings › General › Login Items."
            alert.runModal()
        }
    }

    // MARK: Main menu (visible while the Studio is open; also makes the shortcuts work)

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ menu: NSMenu) {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        let hasSelection: () -> Bool = { [weak self] in !(self?.store.selection.isEmpty ?? true) }
        let hasWidgets: () -> Bool = { [weak self] in !(self?.store.widgets.isEmpty ?? true) }

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Decal",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        // Also here, in case the menu-bar icon is hidden behind the notch on a crowded menu bar.
        let login = ActionMenuItem("Launch at Login") { [weak self] in self?.toggleLaunchAtLogin() }
        appMenu.addItem(login)
        appMenu.delegate = self
        loginMenuItem = login
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Decal", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Decal", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(appMenu)

        let file = NSMenu(title: "File")
        file.addItem(ActionMenuItem("New Widget", key: "n") { [weak self] in self?.newWidget() })
        let more = NSMenuItem(title: "New Widget From", action: nil, keyEquivalent: "")
        more.submenu = newWidgetMenu()
        file.addItem(more)
        let fromClipboard = ActionMenuItem("New Widget from Clipboard", key: "v", modifiers: [.command, .shift]) { [weak self] in
            self?.newWidgetFromClipboard()
        }
        fromClipboard.isAvailable = { NSPasteboard.general.hasPicture }
        file.addItem(fromClipboard)
        file.addItem(.separator())
        let duplicate = ActionMenuItem("Duplicate", key: "d") { [weak self] in
            guard let self = self else { return }
            self.store.duplicate(self.store.selection)
        }
        duplicate.isAvailable = hasSelection
        file.addItem(duplicate)
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        add(file)

        let edit = NSMenu(title: "Edit")
        let undo = ActionMenuItem("Undo", key: "z") { [weak self] in self?.store.undo() }
        undo.currentTitle = { [weak self] in self?.store.undoTitle ?? "Undo" }
        undo.isAvailable = { [weak self] in self?.store.undoTitle != nil }
        edit.addItem(undo)
        let redo = ActionMenuItem("Redo", key: "z", modifiers: [.command, .shift]) { [weak self] in self?.store.redo() }
        redo.currentTitle = { [weak self] in self?.store.redoTitle ?? "Redo" }
        redo.isAvailable = { [weak self] in self?.store.redoTitle != nil }
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        add(edit)

        let widgets = NSMenu(title: "Widgets")
        let arrange = ActionMenuItem("Move, Resize & Rotate", key: "e") { [weak self] in self?.toggleArranging() }
        arrange.currentTitle = { [weak self] in self?.store.isArranging == true ? "Done Arranging" : "Move, Resize & Rotate" }
        arrange.isAvailable = { [weak self] in self?.store.isArranging == true || hasWidgets() }
        widgets.addItem(arrange)
        let hide = ActionMenuItem("Hide Widgets", key: "h", modifiers: [.command, .shift]) { [weak self] in
            self?.store.isHidden.toggle()
        }
        hide.currentTitle = { [weak self] in self?.store.isHidden == true ? "Show Widgets" : "Hide Widgets" }
        hide.isAvailable = hasWidgets
        widgets.addItem(hide)
        widgets.addItem(.separator())
        let front = ActionMenuItem("Bring to Front", key: "]") { [weak self] in
            guard let self = self else { return }
            self.store.bringToFront(self.store.selection)
        }
        front.isAvailable = hasSelection
        widgets.addItem(front)
        let back = ActionMenuItem("Send to Back", key: "[") { [weak self] in
            guard let self = self else { return }
            self.store.sendToBack(self.store.selection)
        }
        back.isAvailable = hasSelection
        widgets.addItem(back)
        let align = NSMenu()
        for edge in AlignEdge.allCases {
            let item = ActionMenuItem(edge.title) { [weak self] in
                guard let self = self else { return }
                self.store.align(self.store.selection, edge)
            }
            item.isAvailable = hasSelection
            align.addItem(item)
        }
        let alignItem = NSMenuItem(title: "Align", action: nil, keyEquivalent: "")
        alignItem.submenu = align
        widgets.addItem(alignItem)
        let spread = NSMenu()
        for axis in DistributeAxis.allCases {
            let item = ActionMenuItem(axis.title) { [weak self] in
                guard let self = self else { return }
                self.store.distribute(self.store.selection, axis)
            }
            item.isAvailable = { [weak self] in (self?.store.selection.count ?? 0) >= 3 }
            spread.addItem(item)
        }
        let spreadItem = NSMenuItem(title: "Space Evenly", action: nil, keyEquivalent: "")
        spreadItem.submenu = spread
        widgets.addItem(spreadItem)
        add(widgets)

        let layouts = NSMenu(title: "Layouts")
        layouts.delegate = self // filled in each time it opens
        layoutsMenu = layouts
        addLayoutItems(to: layouts, withKeys: true)
        add(layouts)

        return main
    }
}
