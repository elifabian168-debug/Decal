import AppKit
import Combine
import ImageIO

/// Ready-made widgets offered in the New Widget menu.
enum WidgetTemplate: String, CaseIterable, Identifiable {
    case nowPlaying, clock, date, countdown, battery, label

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nowPlaying: return "Now Playing"
        case .clock: return "Clock"
        case .date: return "Date"
        case .countdown: return "Countdown"
        case .battery: return "Battery"
        case .label: return "Text Label"
        }
    }

    var symbol: String {
        switch self {
        case .nowPlaying: return "music.note"
        case .clock: return "clock"
        case .date: return "calendar"
        case .countdown: return "hourglass"
        case .battery: return "battery.75percent"
        case .label: return "textformat"
        }
    }
}

enum AlignEdge: String, CaseIterable, Identifiable {
    case left, centerX, right, top, centerY, bottom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .left: return "Left"
        case .centerX: return "Center"
        case .right: return "Right"
        case .top: return "Top"
        case .centerY: return "Middle"
        case .bottom: return "Bottom"
        }
    }

    var symbol: String {
        switch self {
        case .left: return "align.horizontal.left"
        case .centerX: return "align.horizontal.center"
        case .right: return "align.horizontal.right"
        case .top: return "align.vertical.top"
        case .centerY: return "align.vertical.center"
        case .bottom: return "align.vertical.bottom"
        }
    }
}

enum DistributeAxis: String, CaseIterable, Identifiable {
    case horizontal, vertical
    var id: String { rawValue }
    var title: String { self == .horizontal ? "Horizontally" : "Vertically" }
    var symbol: String { self == .horizontal ? "distribute.horizontal.center" : "distribute.vertical.center" }
}

/// Owns the list of widgets, their pictures on disk, saving and loading, and undo.
final class WidgetStore: ObservableObject {
    /// Later widgets sit in front of earlier ones.
    @Published private(set) var widgets: [Widget] = []
    @Published var isArranging = false
    /// The widgets being edited: shown in the Studio and outlined on the arrange canvas.
    @Published var selection: Set<UUID> = []
    /// While set, widgets are kept off the desktop. The list itself is untouched.
    @Published var isHidden = false {
        didSet { if isHidden != oldValue { saveSettings() } }
    }
    /// Menu titles for the next undo and redo ("Undo Move"), or nil when there is nothing to undo or redo.
    @Published private(set) var undoTitle: String?
    @Published private(set) var redoTitle: String?
    /// Every layout. The widgets of the one showing live in `widgets`; its entry here can be out of date.
    @Published private(set) var layouts: [Layout] = []
    @Published private(set) var activeLayoutID = UUID()
    /// Widgets whose background is being removed right now.
    @Published private(set) var removingBackground: Set<UUID> = []
    /// Set when the wallpaper couldn't be changed; the app tells the user and clears it.
    @Published var wallpaperProblem: String?
    /// The layout whose name and wallpaper the Studio is showing for editing, if any.
    @Published var editingLayout: UUID?
    /// The ordinary desktop showing, as Decal last saw it arrive (nil until known).
    @Published private(set) var currentDesktop: DesktopID?
    /// Follows desktop changes. Started by the app.
    private(set) lazy var desktops = DesktopTracker(store: self)
    /// Keeps Decal's screen saver told what's playing, while it shows.
    private(set) lazy var saverFeed = SaverFeed(center: nowPlaying, folder: folder.appendingPathComponent("ScreenSaver", isDirectory: true))
    /// The layout for all desktops that was last showing, to return to from a desktop's own layout.
    private var lastGeneralLayoutID: UUID?

    static let wallpaperDidChange = Notification.Name("DecalWallpaperDidChange")

    let folder: URL
    let images: ImageLibrary
    /// What Spotify is playing, for Now Playing widgets.
    let nowPlaying: NowPlayingCenter

    /// Where the Spotify sign-in is kept: the keychain. A test data folder gets a keychain entry of its
    /// own, so tests never read or replace the real one. Replaceable, for the self-test.
    static var makeSpotifyVault: (URL) -> TokenVault = { folder in
        guard ProcessInfo.processInfo.environment["DECAL_DATA_DIR"] == nil else {
            return KeychainVault(service: "dev.decal.Decal.spotify.test." + String(UInt(bitPattern: folder.path.hashValue), radix: 36))
        }
        return KeychainVault(service: "dev.decal.Decal.spotify")
    }
    /// How Decal reaches the web. Replaceable, so the self-test never does.
    static var makeTransport: () -> HTTPTransport = { URLSessionTransport() }
    var imagesFolder: URL { images.folder }
    private let fileURL: URL
    private let settingsURL: URL
    private let iconCache = NSCache<NSString, NSImage>()
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private var autosave: AnyCancellable?
    private var layoutsAutosave: AnyCancellable?
    /// The wallpaper as Decal last saw it, to notice when it is changed in System Settings.
    private var lastSeenWallpaper: String?

    /// What is saved: every layout, and which one is showing.
    private struct LibraryFile: Codable {
        var version = 2
        var active: UUID
        var layouts: [Layout]
    }

    private struct Snapshot {
        var title: String
        var widgets: [Widget]
    }
    private struct Settings: Codable {
        var hidden = false
        /// Displays seen lately, newest first.
        var screens: [KnownScreen]?
    }
    /// Displays seen lately (newest first), to tell where a widget belongs once its display is gone.
    private(set) var knownScreens: [KnownScreen] = []
    /// The displays there are now (replaceable, for the self-test).
    static var currentScreens: () -> [KnownScreen] = {
        NSScreen.screens.map { KnownScreen(frame: $0.frame, visible: $0.visibleFrame) }
    }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var lastMerge: (key: String, at: TimeInterval)?
    private var openStep: (title: String, recorded: Bool)?
    /// Every picture file a widget has pointed at this session, live or in the undo history.
    private var knownFiles = Set<String>()

    private static let historyLimit = 80
    private static let backupsKept = 10
    /// Edits to the same thing that follow each other this closely (a slider drag, a burst of typing)
    /// count as one undo step.
    var mergeWindow: TimeInterval = 1

    /// The one widget selected, if exactly one is.
    var selectedID: UUID? { selection.count == 1 ? selection.first : nil }

    /// `folder` is where everything is kept; by default Decal's folder in Application Support
    /// (or DECAL_DATA_DIR, which lets tests run against a throwaway folder instead of the real widgets).
    init(folder custom: URL? = nil) {
        if let custom = custom {
            folder = custom
        } else if let override = ProcessInfo.processInfo.environment["DECAL_DATA_DIR"], !override.isEmpty {
            folder = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Decal", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        images = ImageLibrary(folder: folder.appendingPathComponent("Images", isDirectory: true))
        nowPlaying = NowPlayingCenter(folder: folder, vault: Self.makeSpotifyVault(folder), transport: Self.makeTransport())
        fileURL = folder.appendingPathComponent("layouts.json")
        settingsURL = folder.appendingPathComponent("settings.json")
        if load() {
            backUp()
            sweepUnusedImages()
        }
        loadSettings()
        if repairStandInWallpapers() { saveNow() }
        knownFiles = allLayoutFiles()
        lastSeenWallpaper = wallpaperSignature()
        autosave = $widgets
            .dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.saveNow() }
        layoutsAutosave = $layouts
            .dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.saveNow() }
    }

    // MARK: Persistence

    /// Reads the saved layouts or, the first time, the single widget list older versions kept (which
    /// becomes the first layout). Returns true when a saved file was read without trouble.
    private func load() -> Bool {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: fileURL) {
            do {
                let saved = try JSONDecoder().decode(LibraryFile.self, from: data)
                adopt(saved.layouts, active: saved.active)
                return true
            } catch {
                setAside(fileURL, error)
            }
        }
        let legacy = folder.appendingPathComponent("widgets.json")
        if let data = try? Data(contentsOf: legacy) {
            do {
                let list = try JSONDecoder().decode([Widget].self, from: data)
                adopt([Layout(name: "My Desktop", widgets: list)], active: nil)
                layouts[0].wallpaper = currentWallpaperReference() // paired with whatever is on screen now
                saveNow()
                try? fm.createDirectory(at: backupsFolder, withIntermediateDirectories: true)
                try? fm.moveItem(at: legacy, to: backupsFolder.appendingPathComponent("widgets-before-layouts.json"))
                return true
            } catch {
                setAside(legacy, error)
            }
        }
        adopt([Layout(name: "My Desktop")], active: nil)
        layouts[0].wallpaper = currentWallpaperReference()
        return false
    }

    /// Never overwrites a file that couldn't be read: sets it aside so nothing is lost.
    private func setAside(_ url: URL, _ error: Error) {
        let name = url.deletingPathExtension().lastPathComponent
        let aside = folder.appendingPathComponent("\(name).unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: aside)
        NSLog("Decal: could not read %@ (%@). Moved it to %@", url.lastPathComponent, "\(error)", aside.path)
    }

    /// Takes in saved layouts, giving any repeated id (from a hand-edited file) a fresh one.
    private func adopt(_ list: [Layout], active: UUID?) {
        var seenWidgets = Set<UUID>(), seenLayouts = Set<UUID>()
        var fixed: [Layout] = list.map { saved in
            var layout = saved
            if !seenLayouts.insert(layout.id).inserted {
                layout.id = UUID()
                seenLayouts.insert(layout.id)
            }
            layout.widgets = layout.widgets.map { saved in
                var widget = saved.normalized()
                if !seenWidgets.insert(widget.id).inserted {
                    widget.id = UUID()
                    seenWidgets.insert(widget.id)
                }
                return widget
            }
            return layout
        }
        if fixed.isEmpty { fixed = [Layout(name: "My Desktop")] }
        layouts = fixed
        let chosen = fixed.first { $0.id == active } ?? fixed[0]
        activeLayoutID = chosen.id
        widgets = chosen.widgets
    }

    func saveNow() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(LibraryFile(active: activeLayoutID, layouts: currentLayouts)).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Decal: could not save widgets: %@", "\(error)")
        }
    }

    /// Every layout, with the one showing holding its widgets as they are now.
    var currentLayouts: [Layout] {
        layouts.map { layout in
            guard layout.id == activeLayoutID else { return layout }
            var current = layout
            current.widgets = widgets
            return current
        }
    }

    /// Called as the app quits: saves, and drops the pictures only the undo history still needed.
    func finish() {
        clearHistory()
        saveNow()
    }

    private func loadSettings() {
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(Settings.self, from: data) else { return }
        isHidden = settings.hidden
        knownScreens = settings.screens ?? []
    }

    private func saveSettings() {
        guard let data = try? JSONEncoder().encode(Settings(hidden: isHidden, screens: knownScreens)) else { return }
        try? data.write(to: settingsURL, options: .atomic)
    }

    private var backupsFolder: URL { folder.appendingPathComponent("Backups", isDirectory: true) }

    /// Backups whose name starts with `prefix` ("layouts-"), oldest first; every backup with no prefix.
    private func backupFiles(_ prefix: String = "") -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: backupsFolder.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }.sorted()
            .map { backupsFolder.appendingPathComponent($0) }
    }

    /// Keeps a copy of the layouts as they were at the first launch of each day, for the last few such days.
    private func backUp() {
        let fm = FileManager.default
        try? fm.createDirectory(at: backupsFolder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let today = backupsFolder.appendingPathComponent("layouts-\(formatter.string(from: Date())).json")
        if !fm.fileExists(atPath: today.path) { try? fm.copyItem(at: fileURL, to: today) }
        for old in backupFiles("layouts-").dropLast(Self.backupsKept) { try? fm.removeItem(at: old) }
    }

    /// Clears out picture copies that nothing points at any more (left by a crash, say). Only files
    /// over a week old go, and only if no backup mentions them either, so a backup stays restorable.
    private func sweepUnusedImages() {
        var used = allLayoutFiles()
        for backup in backupFiles() {
            guard let data = try? Data(contentsOf: backup) else { continue }
            if let saved = try? JSONDecoder().decode(LibraryFile.self, from: data) {
                used.formUnion(saved.layouts.flatMap { layout in layout.widgets.flatMap { $0.files } + [layout.wallpaper?.file].compactMap { $0 } })
            } else if let list = try? JSONDecoder().decode([Widget].self, from: data) {
                used.formUnion(list.flatMap { $0.files }) // a backup from before layouts
            }
        }
        let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
        for file in images.allFiles() where !used.contains(file) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: images.url(for: file).path)
            guard let modified = attributes?[.modificationDate] as? Date, modified < cutoff else { continue }
            images.remove(file)
        }
    }

    // MARK: Changing the list (every change goes through here, so every change can be undone)

    private func mutate(_ title: String, merge key: String? = nil, undoable: Bool = true,
                        _ change: (inout [Widget]) -> Void) {
        var next = widgets
        change(&next)
        for index in next.indices { next[index] = next[index].normalized() }
        guard next != widgets else { return }
        if undoable { remember(title, merge: key) }
        knownFiles.formUnion(next.flatMap { $0.files })
        widgets = next
        let stillThere = selection.intersection(next.map { $0.id })
        if stillThere != selection { selection = stillThere }
        removeUnusedFiles()
    }

    private func remember(_ title: String, merge key: String?) {
        defer {
            redoStack.removeAll()
            refreshTitles()
        }
        if let step = openStep {
            guard !step.recorded else { return } // a later change in the same step
            openStep = (step.title, true)
            undoStack.append(Snapshot(title: step.title, widgets: widgets))
            lastMerge = nil
        } else {
            let now = ProcessInfo.processInfo.systemUptime
            if let key = key, let last = lastMerge, last.key == key, now - last.at < mergeWindow, !undoStack.isEmpty {
                lastMerge = (key, now) // part of the same burst; the earlier snapshot already covers it
                return
            }
            undoStack.append(Snapshot(title: title, widgets: widgets))
            lastMerge = key.map { ($0, now) }
        }
        if undoStack.count > Self.historyLimit { undoStack.removeFirst(undoStack.count - Self.historyLimit) }
    }

    /// Changes made between `beginStep` and `endStep` undo together, as one step with this title.
    func beginStep(_ title: String) {
        if openStep == nil { openStep = (title, false) }
    }

    func endStep() {
        openStep = nil
        lastMerge = nil
    }

    func undo() {
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(Snapshot(title: snapshot.title, widgets: widgets))
        restore(snapshot.widgets)
    }

    func redo() {
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(Snapshot(title: snapshot.title, widgets: widgets))
        restore(snapshot.widgets)
    }

    private func restore(_ list: [Widget]) {
        let before = Dictionary(widgets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = list.filter { before[$0.id] != $0 }.map { $0.id }
        lastMerge = nil
        openStep = nil
        widgets = list
        // Select what the step changed, so it is clear what just happened.
        selection = changed.isEmpty ? selection.intersection(list.map { $0.id }) : Set(changed)
        refreshTitles()
        removeUnusedFiles()
    }

    /// Forgets the undo history (and deletes the pictures only it still needed).
    func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        lastMerge = nil
        openStep = nil
        refreshTitles()
        removeUnusedFiles()
    }

    private func refreshTitles() {
        let undo = undoStack.last.map { "Undo " + $0.title }
        let redo = redoStack.last.map { "Redo " + $0.title }
        if undo != undoTitle { undoTitle = undo }
        if redo != redoTitle { redoTitle = redo }
    }

    /// Every picture file the layouts use: their widgets' pictures (and the photos cut-outs came from),
    /// and their wallpapers.
    private func allLayoutFiles() -> Set<String> {
        var used = Set(widgets.flatMap { $0.files })
        for layout in layouts {
            if layout.id != activeLayoutID { used.formUnion(layout.widgets.flatMap { $0.files }) }
            if let file = layout.wallpaper?.file { used.insert(file) }
        }
        return used
    }

    /// Deletes Decal's copy of any picture that no layout uses and no undo step could bring back.
    private func removeUnusedFiles() {
        var used = allLayoutFiles()
        for snapshot in undoStack + redoStack { used.formUnion(snapshot.widgets.flatMap { $0.files }) }
        for file in knownFiles.subtracting(used) { images.remove(file) }
        knownFiles.formIntersection(used)
    }

    // MARK: Adding

    private func insert(_ widget: Widget, title: String) -> Widget {
        let placed = widget.normalized()
        mutate(title) { $0.append(placed) }
        selection = [placed.id]
        return placed
    }

    private func freshName() -> String {
        var number = widgets.count + 1
        while widgets.contains(where: { $0.name == "Widget \(number)" }) { number += 1 }
        return "Widget \(number)"
    }

    /// A new widget showing a picture already copied into the library.
    private func addWidget(showing file: String, named name: String) -> Widget {
        var widget = Widget()
        widget.imageFile = file
        widget.name = name
        widget.frame = defaultFrame(for: images.facts(for: file)?.size)
        return insert(widget, title: "New Widget")
    }

    /// A new widget: blank, or showing the picture file at `url` if it is one.
    @discardableResult
    func addWidget(imageAt url: URL? = nil) -> Widget {
        if let url = url, let file = images.add(fileAt: url) {
            return addWidget(showing: file, named: url.deletingPathExtension().lastPathComponent)
        }
        var widget = Widget()
        widget.name = freshName()
        widget.frame = defaultFrame(for: nil)
        return insert(widget, title: "New Widget")
    }

    /// A new widget from picture data (Photos, the clipboard). Nil if the data isn't a picture.
    @discardableResult
    func addWidget(imageData data: Data) -> Widget? {
        guard let file = images.add(data: data) else { return nil }
        return addWidget(showing: file, named: freshName())
    }

    /// A new widget from whatever picture is on the pasteboard. Nil if there is none.
    @discardableResult
    func addWidget(from pasteboard: NSPasteboard) -> Widget? {
        guard let picture = pasteboard.picture() else { return nil }
        if let url = picture.file {
            guard let file = images.add(fileAt: url) else { return nil }
            return addWidget(showing: file, named: url.deletingPathExtension().lastPathComponent)
        }
        return picture.data.flatMap { addWidget(imageData: $0) }
    }

    @discardableResult
    func addWidget(template: WidgetTemplate) -> Widget {
        func opening(_ path: String) -> WidgetAction {
            FileManager.default.fileExists(atPath: path) ? WidgetAction(kind: .app, target: path) : WidgetAction()
        }
        var widget = Widget()
        widget.name = template.title
        widget.style = .glass
        widget.cornerRadius = Widget.appleCornerRadius
        widget.padding = 16
        var size = CGSize(width: 164, height: 164) // Apple's small widget
        switch template {
        case .nowPlaying:
            widget.kind = .nowPlaying
            widget.padding = 14
            size = CGSize(width: 344, height: 164) // Apple's medium widget
        case .clock:
            widget.text = WidgetText("{time}")
            widget.action = opening("/System/Applications/Clock.app")
            size = CGSize(width: 344, height: 164) // Apple's medium widget
        case .date:
            widget.text = WidgetText("^{weekday}\n{day}")
            widget.action = opening("/System/Applications/Calendar.app")
        case .countdown:
            // Counts down to the next New Year until another date is chosen.
            let year = Calendar(identifier: .gregorian).component(.year, from: Date()) + 1
            widget.text = WidgetText("{days until \(year)-01-01}\n^days to \(year)")
        case .battery:
            widget.text = WidgetText("{battery}\n^battery")
        case .label:
            widget.style = .plain
            widget.text = WidgetText("Label")
            size = CGSize(width: 240, height: 90)
        }
        widget.frame = defaultFrame(size: size)
        return insert(widget, title: "New \(template.title)")
    }

    // MARK: Editing

    /// Changes one widget. Without a title, the undo step is named after what changed ("Undo Resize").
    /// A run of quick changes of the same kind (a slider drag, typing) undoes as one step.
    func update(_ id: UUID, title: String? = nil, _ change: (inout Widget) -> Void) {
        guard let old = widgets.first(where: { $0.id == id }) else { return }
        var new = old
        change(&new)
        new = new.normalized()
        guard new != old else { return }
        let name = title ?? Self.describe(old, new)
        mutate(name, merge: "update:\(id.uuidString):\(name)") { list in
            guard let index = list.firstIndex(where: { $0.id == id }) else { return }
            list[index] = new
        }
    }

    /// A short name for a change, for the Undo menu.
    static func describe(_ old: Widget, _ new: Widget) -> String {
        if old.name != new.name { return "Rename" }
        if old.text != new.text { return "Edit Text" }
        if old.action != new.action { return "Change Action" }
        if old.imageFile != new.imageFile { return "Change Picture" }
        if old.width != new.width || old.height != new.height { return "Resize" }
        if old.rotation != new.rotation { return "Rotate" }
        if old.x != new.x || old.y != new.y { return "Move" }
        if old.mirrored != new.mirrored { return "Flip" }
        if old.layer != new.layer { return "Change Placement" }
        return "Change Look"
    }

    /// The same change to several widgets, as one step.
    func update(_ ids: Set<UUID>, title: String = "Edit", _ change: (inout Widget) -> Void) {
        mutate(title, merge: "update:" + ids.map { $0.uuidString }.sorted().joined()) { list in
            for index in list.indices where ids.contains(list[index].id) { change(&list[index]) }
        }
    }

    /// Saves where a drag left some widgets. Only position, size and angle are taken from them.
    func place(_ dragged: [Widget], title: String, merge key: String? = nil) {
        let byID = Dictionary(dragged.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        mutate(title, merge: key) { list in
            for index in list.indices {
                guard let moved = byID[list[index].id] else { continue }
                list[index].frame = moved.frame
                list[index].rotation = moved.rotation
            }
        }
    }

    /// `selectNeighbor` keeps something selected afterwards, as a list does when a row is deleted.
    func delete(_ ids: Set<UUID>, selectNeighbor: Bool = true) {
        guard let firstIndex = widgets.firstIndex(where: { ids.contains($0.id) }) else { return }
        let count = widgets.filter { ids.contains($0.id) }.count
        mutate(count == 1 ? "Delete Widget" : "Delete \(count) Widgets") { list in
            list.removeAll { ids.contains($0.id) }
        }
        if selectNeighbor, selection.isEmpty, !widgets.isEmpty {
            selection = [widgets[min(firstIndex, widgets.count - 1)].id]
        }
    }

    func delete(_ id: UUID) { delete([id]) }

    /// Copies widgets (sharing their pictures) and selects the copies.
    @discardableResult
    func duplicate(_ ids: Set<UUID>, offset: CGVector = CGVector(dx: 28, dy: -28)) -> [Widget] {
        var copies: [Widget] = widgets.filter { ids.contains($0.id) }.map { original in
            var copy = original
            copy.id = UUID()
            copy.name = original.name + " copy"
            copy.x += Double(offset.dx)
            copy.y += Double(offset.dy)
            return copy.normalized()
        }
        guard !copies.isEmpty else { return [] }
        mutate(copies.count == 1 ? "Duplicate" : "Duplicate \(copies.count) Widgets") { $0.append(contentsOf: copies) }
        copies = copies.compactMap { copy in widgets.first { $0.id == copy.id } }
        selection = Set(copies.map { $0.id })
        return copies
    }

    @discardableResult
    func duplicate(_ id: UUID) -> Widget? { duplicate([id]).first }

    // MARK: Pictures

    /// Copies the image into the app's own folder and reshapes the widget to the image's proportions.
    @discardableResult
    func setImage(from url: URL, for id: UUID) -> Bool {
        guard let file = images.add(fileAt: url) else { return false }
        return use(file, for: id, title: "Change Picture")
    }

    /// Sets a widget's picture from image data, such as a photo chosen from the Photos library.
    @discardableResult
    func setImage(data: Data, for id: UUID) -> Bool {
        guard let file = images.add(data: data) else { return false }
        return use(file, for: id, title: "Change Picture")
    }

    /// Sets a widget's picture from the pasteboard. False if there is no picture on it.
    @discardableResult
    func setImage(from pasteboard: NSPasteboard, for id: UUID) -> Bool {
        guard let picture = pasteboard.picture() else { return false }
        if let url = picture.file { return setImage(from: url, for: id) }
        return picture.data.map { setImage(data: $0, for: id) } ?? false
    }

    private func use(_ file: String, for id: UUID, title: String) -> Bool {
        guard widgets.contains(where: { $0.id == id }) else {
            images.remove(file)
            return false
        }
        let shape = images.facts(for: file)?.size
        mutate(title) { list in
            guard let index = list.firstIndex(where: { $0.id == id }) else { return }
            list[index].imageFile = file
            list[index].cutout = nil
            if let shape = shape { Self.reshape(&list[index], to: shape) }
        }
        return true
    }

    func removeImage(for id: UUID) {
        mutate("Remove Picture") { list in
            guard let index = list.firstIndex(where: { $0.id == id }) else { return }
            list[index].imageFile = nil
            list[index].cutout = nil
        }
    }

    /// Keeps the widget's longer side and its center, and adjusts the other side to the picture's shape.
    private static func reshape(_ widget: inout Widget, to shape: CGSize) {
        guard shape.width > 0, shape.height > 0 else { return }
        let scale = max(widget.width, widget.height) / Double(max(shape.width, shape.height))
        let centerX = widget.x + widget.width / 2, centerY = widget.y + widget.height / 2
        widget.width = max(Widget.minSide, Double(shape.width) * scale)
        widget.height = max(Widget.minSide, Double(shape.height) * scale)
        widget.x = centerX - widget.width / 2
        widget.y = centerY - widget.height / 2
    }

    /// Reshapes the widget so its picture isn't letterboxed.
    func matchImageProportions(_ id: UUID) {
        guard let widget = widgets.first(where: { $0.id == id }), let shape = picture(for: widget, maxPixel: 128)?.size else { return }
        mutate("Match Picture Shape") { list in
            guard let index = list.firstIndex(where: { $0.id == id }) else { return }
            Self.reshape(&list[index], to: shape)
        }
    }

    /// Lifts the subject out of the widget's photo (or, with `mainOnly`, just the largest of several).
    /// On a picture-only widget the subject stays exactly where it was on screen and the widget shrinks
    /// to hug it; on a tile, the tile stays as it is. Done again on a cut-out, it recuts from the
    /// original photo. The work happens off the main thread; `completion` gets nil when it worked, or a
    /// message when it didn't.
    func removeBackground(for id: UUID, mainOnly: Bool? = nil, completion: @escaping (String?) -> Void) {
        guard let widget = widgets.first(where: { $0.id == id }) else { return completion(nil) }
        guard let source = widget.cutout?.original ?? widget.imageFile else { return completion("This widget has no picture yet.") }
        guard !removingBackground.contains(id) else { return completion(nil) }
        let onlyMain = mainOnly ?? widget.cutout?.mainOnly ?? false
        let shownBefore = widget.imageFile
        removingBackground.insert(id)
        let url = images.url(for: source)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try SubjectCutout.cut(url, mainOnly: onlyMain) }
            DispatchQueue.main.async {
                self.removingBackground.remove(id)
                switch result {
                case .failure(let error):
                    completion((error as? SubjectCutout.Failure)?.message ?? error.localizedDescription)
                case .success(let cut):
                    // The widget may have been given another picture, or deleted, in the meantime.
                    guard let now = self.widgets.first(where: { $0.id == id }), now.imageFile == shownBefore else { return completion(nil) }
                    guard let file = self.images.add(data: cut.png) else { return completion("Decal couldn't save the cut-out.") }
                    let originalSize = self.images.facts(for: source)?.size ?? .zero
                    let shownSize = now.imageFile.flatMap { self.images.facts(for: $0)?.size } ?? originalSize
                    let title = now.cutout == nil ? "Remove Background" : (onlyMain ? "Keep Main Subject" : "Keep All Subjects")
                    let made = Cutout(original: source, crop: cut.crop, subjects: cut.subjects, mainOnly: onlyMain)
                    self.mutate(title) { list in
                        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
                        list[index] = Self.cutting(list[index], to: made, file: file, originalSize: originalSize, shownSize: shownSize)
                    }
                    completion(nil)
                }
            }
        }
    }

    /// Puts the photo's background back. A picture-only widget grows back around the subject, which
    /// stays where it is.
    func restoreBackground(for id: UUID) {
        guard let widget = widgets.first(where: { $0.id == id }), let cut = widget.cutout else { return }
        let originalSize = images.facts(for: cut.original)?.size ?? .zero
        let shownSize = widget.imageFile.flatMap { images.facts(for: $0)?.size } ?? originalSize
        mutate("Restore Background") { list in
            guard let index = list.firstIndex(where: { $0.id == id }) else { return }
            list[index] = Self.uncut(list[index], originalSize: originalSize, shownSize: shownSize)
        }
    }

    /// Where a picture of `shape` is drawn in a widget box of `size` (box coordinates, y up).
    static func shownRect(of shape: CGSize, in size: CGSize, fit: ImageFit) -> CGRect {
        guard shape.width > 0, shape.height > 0, size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: size) }
        let sx = size.width / shape.width, sy = size.height / shape.height
        let scale = fit == .fit ? min(sx, sy) : max(sx, sy)
        let w = shape.width * scale, h = shape.height * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    /// A flipped widget shows its picture mirrored, so a crop of the picture is mirrored on screen too.
    private static func drawnCrop(_ crop: CGRect, mirrored: Bool) -> CGRect {
        mirrored ? CGRect(x: 1 - crop.maxX, y: crop.minY, width: crop.width, height: crop.height) : crop
    }

    /// Where the whole original photo is (or would be) drawn, in the widget's box coordinates.
    private static func originalRect(for widget: Widget, originalSize: CGSize, shownSize: CGSize) -> CGRect {
        let box = CGSize(width: widget.width, height: widget.height)
        guard let cut = widget.cutout, cut.crop.width > 0, cut.crop.height > 0 else {
            return shownRect(of: originalSize, in: box, fit: widget.fit)
        }
        let shown = shownRect(of: shownSize, in: box, fit: widget.fit) // the cut-out as drawn
        let crop = drawnCrop(cut.crop, mirrored: widget.mirrored)
        let w = shown.width / crop.width, h = shown.height / crop.height
        return CGRect(x: shown.minX - crop.minX * w, y: shown.minY - crop.minY * h, width: w, height: h)
    }

    /// Moves and resizes a widget so that `rect` (in its box coordinates) becomes its whole box,
    /// turned the same way.
    private static func reframe(_ widget: inout Widget, to rect: CGRect) {
        let center = widget.box.point(rect.midX - CGFloat(widget.width) / 2, rect.midY - CGFloat(widget.height) / 2)
        widget.width = Double(rect.width)
        widget.height = Double(rect.height)
        widget.x = Double(center.x) - widget.width / 2
        widget.y = Double(center.y) - widget.height / 2
    }

    static func cutting(_ widget: Widget, to cut: Cutout, file: String, originalSize: CGSize, shownSize: CGSize) -> Widget {
        var result = widget
        if !result.style.isTile {
            let original = originalRect(for: result, originalSize: originalSize, shownSize: shownSize)
            let crop = drawnCrop(cut.crop, mirrored: result.mirrored)
            reframe(&result, to: CGRect(x: original.minX + crop.minX * original.width, y: original.minY + crop.minY * original.height,
                                        width: crop.width * original.width, height: crop.height * original.height))
            result.fit = .fit
        }
        result.imageFile = file
        result.cutout = cut
        return result
    }

    static func uncut(_ widget: Widget, originalSize: CGSize, shownSize: CGSize) -> Widget {
        guard let cut = widget.cutout else { return widget }
        var result = widget
        if !result.style.isTile {
            reframe(&result, to: originalRect(for: result, originalSize: originalSize, shownSize: shownSize))
            result.fit = .fit
        }
        result.imageFile = cut.original
        result.cutout = nil
        return result
    }

    /// The icon of the app a widget opens, when it opens one.
    func appIcon(for action: WidgetAction) -> NSImage? {
        guard action.kind == .app else { return nil }
        let path = (action.target as NSString).expandingTildeInPath
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        if let cached = iconCache.object(forKey: path as NSString) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 512, height: 512)
        iconCache.setObject(icon, forKey: path as NSString)
        return icon
    }

    /// The still picture a widget shows, decoded for showing at up to `maxPixel` along its longer
    /// side: its own image, else the target app's icon, else nil (a placeholder, or just its text).
    func picture(for widget: Widget, maxPixel: Int) -> NSImage? {
        if let file = widget.imageFile, let image = images.picture(file, maxPixel: maxPixel, mirrored: widget.mirrored) {
            return image
        }
        if widget.isTextOnly { return nil }
        return appIcon(for: widget.action)
    }

    /// A small version of the widget's picture, for lists and previews.
    func image(for widget: Widget) -> NSImage? { picture(for: widget, maxPixel: 512) }

    // MARK: Order, alignment, spacing

    /// Moves widgets in front of all the others, keeping their own order.
    func bringToFront(_ ids: Set<UUID>) {
        mutate("Bring to Front") { list in
            list = list.filter { !ids.contains($0.id) } + list.filter { ids.contains($0.id) }
        }
    }

    func sendToBack(_ ids: Set<UUID>) {
        mutate("Send to Back") { list in
            list = list.filter { ids.contains($0.id) } + list.filter { !ids.contains($0.id) }
        }
    }

    /// Reorders the list, as a drag in the Studio's sidebar does.
    func moveWidgets(fromOffsets source: IndexSet, toOffset destination: Int) {
        mutate("Reorder") { list in
            let moving = source.map { list[$0] }
            let removedBefore = source.filter { $0 < destination }.count
            for index in source.reversed() { list.remove(at: index) }
            list.insert(contentsOf: moving, at: min(max(destination - removedBefore, 0), list.count))
        }
    }

    /// The usable area of the screen showing most of `rect`.
    static func visibleFrame(around rect: CGRect) -> CGRect {
        func shared(_ screen: NSScreen) -> CGFloat {
            let overlap = screen.frame.intersection(rect)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        let screen = NSScreen.screens.max { shared($0) < shared($1) } ?? NSScreen.main
        return screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
    }

    /// Lines widgets up with each other. A single widget lines up with its screen instead
    /// (`area`, or the usable part of the screen it is on).
    func align(_ ids: Set<UUID>, _ edge: AlignEdge, within area: CGRect? = nil) {
        let chosen = widgets.filter { ids.contains($0.id) }
        guard let first = chosen.first else { return }
        let reference: CGRect
        if chosen.count == 1 {
            reference = area ?? Self.visibleFrame(around: first.boundingBox)
        } else {
            reference = chosen.dropFirst().reduce(first.boundingBox) { $0.union($1.boundingBox) }
        }
        mutate("Align") { list in
            for index in list.indices where ids.contains(list[index].id) {
                let box = list[index].boundingBox
                switch edge {
                case .left: list[index].x += Double(reference.minX - box.minX)
                case .centerX: list[index].x += Double(reference.midX - box.midX)
                case .right: list[index].x += Double(reference.maxX - box.maxX)
                case .bottom: list[index].y += Double(reference.minY - box.minY)
                case .centerY: list[index].y += Double(reference.midY - box.midY)
                case .top: list[index].y += Double(reference.maxY - box.maxY)
                }
            }
        }
    }

    /// Spaces three or more widgets evenly between the outermost two.
    func distribute(_ ids: Set<UUID>, _ axis: DistributeAxis) {
        func low(_ r: CGRect) -> CGFloat { axis == .horizontal ? r.minX : r.minY }
        func length(_ r: CGRect) -> CGFloat { axis == .horizontal ? r.width : r.height }
        let chosen = widgets.filter { ids.contains($0.id) }.sorted { low($0.boundingBox) < low($1.boundingBox) }
        guard chosen.count >= 3, let first = chosen.first, let last = chosen.last else { return }
        let span = low(last.boundingBox) + length(last.boundingBox) - low(first.boundingBox)
        let gap = (span - chosen.reduce(0) { $0 + length($1.boundingBox) }) / CGFloat(chosen.count - 1)
        var target: [UUID: CGFloat] = [:] // where each widget's low edge should be
        var cursor = low(first.boundingBox)
        for widget in chosen {
            target[widget.id] = cursor
            cursor += length(widget.boundingBox) + gap
        }
        mutate("Distribute") { list in
            for index in list.indices {
                guard let wanted = target[list[index].id] else { continue }
                let shift = Double(wanted - low(list[index].boundingBox))
                if axis == .horizontal { list[index].x += shift } else { list[index].y += shift }
            }
        }
    }

    // MARK: Layouts

    /// The layout showing now.
    var activeLayout: Layout { currentLayouts.first { $0.id == activeLayoutID } ?? Layout() }

    func widgetCount(in id: UUID) -> Int {
        id == activeLayoutID ? widgets.count : layouts.first { $0.id == id }?.widgets.count ?? 0
    }

    /// Shows another layout: its widgets replace the ones on the desktop, and its wallpaper goes on.
    /// Undo starts afresh in it.
    func switchToLayout(_ id: UUID) {
        guard id != activeLayoutID, let target = layouts.first(where: { $0.id == id }) else { return }
        if isArranging { isArranging = false }
        if activeLayout.showOn == .allDesktops { lastGeneralLayoutID = activeLayoutID }
        keepWallpaperChangedOutside()
        layouts = currentLayouts // file the widgets on screen away with their layout
        undoStack.removeAll()
        redoStack.removeAll()
        lastMerge = nil
        openStep = nil
        selection = []
        activeLayoutID = id
        widgets = target.widgets
        knownFiles.formUnion(allLayoutFiles())
        refreshTitles()
        removeUnusedFiles()
        if isHidden { isHidden = false }
        applyWallpaper(target.wallpaper)
        fitToScreens()
    }

    /// Makes a layout and switches to it. Empty, keeping the wallpaper on screen now, unless `source`
    /// names a layout to copy (widgets, pictures and wallpaper).
    @discardableResult
    func addLayout(named name: String? = nil, copying source: UUID? = nil) -> Layout {
        layouts = currentLayouts
        var layout = Layout(name: name ?? freshLayoutName())
        if let source = source, let original = layouts.first(where: { $0.id == source }) {
            if name == nil { layout.name = original.name + " copy" }
            layout.widgets = original.widgets.map { widget in
                var copy = widget
                copy.id = UUID()
                return copy
            }
            layout.wallpaper = original.wallpaper
        } else {
            layout.wallpaper = currentWallpaperReference()
        }
        let after = layouts.firstIndex { $0.id == (source ?? activeLayoutID) } ?? layouts.count - 1
        layouts.insert(layout, at: min(after + 1, layouts.count))
        knownFiles.formUnion(allLayoutFiles())
        switchToLayout(layout.id)
        return layout
    }

    private func freshLayoutName() -> String {
        var number = layouts.count + 1
        while layouts.contains(where: { $0.name == "Layout \(number)" }) { number += 1 }
        return "Layout \(number)"
    }

    func renameLayout(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = layouts.firstIndex(where: { $0.id == id }), layouts[index].name != trimmed else { return }
        layouts[index].name = trimmed
    }

    /// Deletes a layout, its widgets and Decal's copies of their pictures. The last layout can't go.
    // MARK: Desktops

    /// Shows a layout on every desktop, or only on one. A desktop has at most one layout of its own.
    func setShowOn(_ place: ShowOn, for id: UUID) {
        guard let index = layouts.firstIndex(where: { $0.id == id }) else { return }
        if case .oneDesktop(let desktop?) = place {
            for other in layouts.indices where other != index && layouts[other].showOn == .oneDesktop(desktop) {
                layouts[other].showOn = .allDesktops
            }
        }
        if place == .allDesktops { desktops.markers.forget(id) }
        if layouts[index].showOn != place { layouts[index].showOn = place }
    }

    /// "Only this desktop": ties a layout to the desktop showing on `screen`, and puts it on. Returns what to tell
    /// the user if that can't be done.
    func showOnlyOnDesktopShowing(_ id: UUID, screen: NSScreen?) -> String? {
        switch desktops.place(on: screen) {
        case .fullScreen:
            return "A full-screen app is showing here. Switch to an ordinary desktop, then choose Only This Desktop."
        case .desktop(let desktop):
            setShowOn(.oneDesktop(desktop), for: id)
            currentDesktop = desktop
        case .unknown:
            // The Dock's list can't be read: remember it by this session's mark, and ask after a restart.
            setShowOn(.oneDesktop(nil), for: id)
            desktops.markers.mark(layout: id)
        }
        switchToLayout(id)
        return nil
    }

    /// "Desktop 2" for a layout shown only on one desktop; nil for one shown on all desktops.
    func desktopLabel(for layout: Layout) -> String? {
        guard case .oneDesktop(let desktop) = layout.showOn else { return nil }
        guard let desktop = desktop else { return "one desktop" }
        return desktops.label(for: desktop) ?? "a desktop on another display"
    }

    /// Arriving on a desktop (macOS announced the change): its own layout goes on, or else the layout for all
    /// desktops, whose wallpaper is then put on this desktop too (macOS keeps a wallpaper per desktop).
    func arrived(at desktop: DesktopID, reapplyWallpaper: Bool = true) {
        currentDesktop = desktop
        arrived(ownLayout: layouts.first { $0.showOn == .oneDesktop(desktop) }?.id, reapplyWallpaper: reapplyWallpaper)
    }

    /// The same, when the desktop's own layout (if any) is already known.
    func arrived(ownLayout: UUID?, reapplyWallpaper: Bool = true) {
        // A different wallpaper here is this desktop's own, not one just chosen in System Settings.
        lastSeenWallpaper = wallpaperSignature()
        if let own = ownLayout {
            guard own == activeLayoutID else { return switchToLayout(own) }
        } else if activeLayout.showOn != .allDesktops {
            // Leaving a desktop that has a layout of its own for one that doesn't.
            if let general = generalLayoutID() { switchToLayout(general) }
            return
        }
        if reapplyWallpaper { reapplyActiveWallpaper() }
    }

    private func generalLayoutID() -> UUID? {
        if let last = lastGeneralLayoutID, layouts.contains(where: { $0.id == last && $0.showOn == .allDesktops }) { return last }
        return layouts.first { $0.showOn == .allDesktops }?.id
    }

    /// Puts the layout's wallpaper on the desktop just arrived on, unless it is there already.
    private func reapplyActiveWallpaper() {
        guard let wallpaper = activeLayout.wallpaper, !wallpaper.systemOnly,
              let url = wallpaperURL(wallpaper), !SystemWallpaper.isStandIn(url) else { return }
        if let showing = Self.readWallpaper(), showing.standardizedFileURL.path == url.standardizedFileURL.path { return }
        applyWallpaper(wallpaper)
    }

    /// A layout whose desktop has been deleted shows on all desktops again. Desktops of a display that isn't
    /// connected right now are kept, as they come back with it.
    func forgetDeletedDesktops(_ snapshot: DesktopSnapshot) {
        for index in layouts.indices {
            guard case .oneDesktop(let desktop?) = layouts[index].showOn,
                  let display = snapshot.display(desktop.display),
                  !display.desktops.contains(desktop.uuid) else { continue }
            layouts[index].showOn = .allDesktops
        }
    }

    func deleteLayout(_ id: UUID) {
        guard layouts.count > 1, let index = layouts.firstIndex(where: { $0.id == id }) else { return }
        if id == activeLayoutID { switchToLayout(layouts[index == 0 ? 1 : index - 1].id) }
        layouts.removeAll { $0.id == id }
        desktops.markers.forget(id)
        removeUnusedFiles()
    }

    func moveLayout(_ id: UUID, by offset: Int) {
        guard let index = layouts.firstIndex(where: { $0.id == id }) else { return }
        let target = min(max(index + offset, 0), layouts.count - 1)
        guard target != index else { return }
        let layout = layouts.remove(at: index)
        layouts.insert(layout, at: target)
    }

    // MARK: Wallpapers

    /// How Decal reads and sets the desktop picture. Replaceable, so the self-test never touches the
    /// real one. With a test data folder (DECAL_DATA_DIR), the real wallpaper is left alone anyway.
    static var readWallpaper: () -> URL? = {
        NSScreen.main.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
    }
    static var writeWallpaper: (URL) throws -> Void = { url in
        let environment = ProcessInfo.processInfo.environment
        if environment["DECAL_DATA_DIR"] != nil && environment["DECAL_ALLOW_WALLPAPER"] != "1" {
            NSLog("Decal: using a test data folder, so the wallpaper is left alone (it would be %@)", url.path)
            return
        }
        let fill: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
            .allowClipping: true,
        ]
        for screen in NSScreen.screens { try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: fill) }
    }

    /// The picture file a wallpaper stands for: Decal's copy if it has one, else the original.
    func wallpaperURL(_ wallpaper: Wallpaper) -> URL? {
        if let file = wallpaper.file {
            let url = images.url(for: file)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        if let path = wallpaper.path, FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        return nil
    }

    /// The wallpaper on screen now, as a layout keeps it. Nil if it can't be read.
    func currentWallpaperReference() -> Wallpaper? {
        guard let url = Self.readWallpaper() else { return nil }
        // For a color or a moving wallpaper macOS only names a stand-in file: look up what was really chosen.
        return SystemWallpaper.isStandIn(url) ? referenceForSystemChoice() : reference(forWallpaperAt: url)
    }

    /// The wallpaper System Settings shows when the usual answer is only the stand-in. Apple's colors
    /// become Apple's own picture of that color (or a picture Decal makes, for a color of your own); a
    /// moving or dynamic wallpaper, which apps can't put on, is remembered by name only.
    private func referenceForSystemChoice() -> Wallpaper? {
        guard let choice = SystemWallpaper.read() else { return nil }
        if choice.isColor {
            if let name = choice.colorName, let picture = SystemWallpaper.picture(forColor: name) {
                return Wallpaper(path: picture.path, label: choice.title)
            }
            if let rgb = choice.colorComponents, let png = SystemWallpaper.solidPNG(rgb), let file = images.add(data: png) {
                knownFiles.insert(file)
                return Wallpaper(file: file, label: choice.title)
            }
        }
        return Wallpaper(label: choice.title, systemOnly: true)
    }

    /// What is on the desktop now, as text that changes whenever the wallpaper does.
    private func wallpaperSignature() -> String? {
        guard let url = Self.readWallpaper() else { return nil }
        guard SystemWallpaper.isStandIn(url) else { return url.path }
        return url.path + "|" + (SystemWallpaper.read()?.signature ?? "")
    }

    /// Older versions could save the stand-in macOS names for a color or moving wallpaper, and putting
    /// it back showed Apple's default wallpaper instead. Swaps it for what was really meant: for the
    /// layout showing, the wallpaper chosen now; for the others, which can't be known, none.
    /// Returns true if anything changed.
    private func repairStandInWallpapers() -> Bool {
        var changed = false
        for index in layouts.indices {
            guard let wallpaper = layouts[index].wallpaper, wallpaper.file == nil, let path = wallpaper.path,
                  SystemWallpaper.isStandIn(URL(fileURLWithPath: path)) else { continue }
            if layouts[index].id == activeLayoutID, let now = Self.readWallpaper(), SystemWallpaper.isStandIn(now) {
                layouts[index].wallpaper = referenceForSystemChoice()
            } else {
                layouts[index].wallpaper = nil
            }
            changed = true
        }
        return changed
    }

    /// Notices a wallpaper chosen in System Settings while the layout is showing, so the Studio and the
    /// menus show it with that layout.
    func syncWallpaper() {
        keepWallpaperChangedOutside()
    }

    /// A wallpaper for the picture at `url`. One of Apple's stays where it is; a picture of the user's
    /// own is copied, so the layout keeps it even if the original is moved or deleted.
    private func reference(forWallpaperAt url: URL) -> Wallpaper {
        let path = url.path
        for layout in layouts {
            guard let known = layout.wallpaper else { continue }
            if known.path == path || wallpaperURL(known)?.path == path { return known }
        }
        if url.deletingLastPathComponent().standardizedFileURL.path == images.folder.standardizedFileURL.path {
            return Wallpaper(file: url.lastPathComponent, path: nil)
        }
        let isSystem = path.hasPrefix("/System/") || path.hasPrefix("/Library/")
        if !isSystem, let copy = images.add(fileAt: url) {
            knownFiles.insert(copy)
            return Wallpaper(file: copy, path: path)
        }
        return Wallpaper(file: nil, path: path)
    }

    /// If the wallpaper was changed in System Settings while this layout was showing, the layout
    /// keeps the new one.
    private func keepWallpaperChangedOutside() {
        guard let current = wallpaperSignature() else { return }
        defer { lastSeenWallpaper = current }
        guard let seen = lastSeenWallpaper, seen != current,
              let index = layouts.firstIndex(where: { $0.id == activeLayoutID }) else { return }
        let now = currentWallpaperReference()
        if layouts[index].wallpaper != now { layouts[index].wallpaper = now }
        knownFiles.formUnion(allLayoutFiles())
        removeUnusedFiles()
    }

    private func applyWallpaper(_ wallpaper: Wallpaper?) {
        defer {
            lastSeenWallpaper = wallpaperSignature()
            NotificationCenter.default.post(name: Self.wallpaperDidChange, object: self)
        }
        // Nothing to put on, or one of Apple's moving wallpapers that apps can't switch to: leave it.
        guard let wallpaper = wallpaper, !wallpaper.systemOnly else { return }
        guard let url = wallpaperURL(wallpaper) else {
            wallpaperProblem = "The wallpaper picture for this layout can't be found any more. Choose another one in Name and Wallpaper."
            return
        }
        // Never put the stand-in back on: it is Apple's default wallpaper, not what was chosen.
        guard !SystemWallpaper.isStandIn(url) else { return }
        do {
            try Self.writeWallpaper(url)
        } catch {
            wallpaperProblem = "Decal couldn't change the wallpaper: \(error.localizedDescription)"
        }
    }

    private func setLayoutWallpaper(_ wallpaper: Wallpaper?, for id: UUID) {
        guard let index = layouts.firstIndex(where: { $0.id == id }) else { return }
        layouts[index].wallpaper = wallpaper
        knownFiles.formUnion(allLayoutFiles())
        if id == activeLayoutID { applyWallpaper(wallpaper) }
        removeUnusedFiles()
    }

    /// Pairs a picture file with a layout (Decal keeps a copy). False if the file isn't a picture.
    @discardableResult
    func setWallpaper(fileAt url: URL, for id: UUID) -> Bool {
        guard let file = images.add(fileAt: url) else { return false }
        knownFiles.insert(file)
        setLayoutWallpaper(Wallpaper(file: file, path: url.path), for: id)
        return true
    }

    /// Pairs picture data (from Photos) with a layout. False if the data isn't a picture.
    @discardableResult
    func setWallpaper(data: Data, for id: UUID) -> Bool {
        guard let file = images.add(data: data) else { return false }
        knownFiles.insert(file)
        setLayoutWallpaper(Wallpaper(file: file, path: nil), for: id)
        return true
    }

    /// Pairs the wallpaper on screen now with a layout.
    func useCurrentWallpaper(for id: UUID) {
        setLayoutWallpaper(currentWallpaperReference(), for: id)
    }

    /// Pairs one of Apple's solid colors (a picture in Desktop Pictures/Solid Colors) with a layout.
    func useColor(_ picture: URL, named name: String, for id: UUID) {
        setLayoutWallpaper(Wallpaper(path: picture.path, label: name), for: id)
    }

    /// Switching to this layout will leave the wallpaper as it is.
    func leaveWallpaperAlone(for id: UUID) {
        setLayoutWallpaper(nil, for: id)
    }

    /// A small picture of a wallpaper, for the Studio.
    func thumbnail(for wallpaper: Wallpaper?) -> NSImage? {
        guard let wallpaper = wallpaper else { return nil }
        if let file = wallpaper.file, let picture = images.picture(file, maxPixel: 384) { return picture }
        guard let path = wallpaper.path else { return nil }
        if let cached = thumbnailCache.object(forKey: path as NSString) { return cached }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 384,
        ]
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let thumbnail = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        thumbnailCache.setObject(thumbnail, forKey: path as NSString)
        return thumbnail
    }

    // MARK: Placement

    private func defaultFrame(for imageSize: CGSize?) -> CGRect {
        var size = CGSize(width: 180, height: 180)
        if let s = imageSize, s.width > 0, s.height > 0 {
            let scale = 220 / max(s.width, s.height)
            size = CGSize(width: max(CGFloat(Widget.minSide), s.width * scale),
                          height: max(CGFloat(Widget.minSide), s.height * scale))
        }
        return defaultFrame(size: size)
    }

    /// The middle of the main screen, stepped a little for each widget so new ones don't stack exactly.
    private func defaultFrame(size: CGSize) -> CGRect {
        let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let step = CGFloat(widgets.count % 8) * 28
        return CGRect(x: visible.midX - size.width / 2 + step,
                      y: visible.midY - size.height / 2 - step,
                      width: size.width, height: size.height)
    }

    /// Keeps every widget on a display that's there. A widget whose display is gone (unplugged, or the lid
    /// closed) waits on the main display, in the same spot relative to the screen, and goes back to its own
    /// place when its display returns, unless it was moved meanwhile. Called at launch, when displays
    /// change, and on switching layouts. Not an edit of the user's, so it leaves the undo history alone.
    func fitToScreens() {
        let screens = Self.currentScreens()
        guard let home = screens.first else { return }
        rememberScreens(screens)
        let frames = screens.map { $0.frame }
        let known = knownScreens
        mutate("Move", undoable: false) { list in
            var waiting = 0
            for index in list.indices {
                var widget = list[index]
                if let away = widget.away {
                    if widget.x != away.parkedX || widget.y != away.parkedY {
                        widget.away = nil // moved by hand meanwhile: this is its home now
                    } else {
                        var back = widget
                        back.x = away.x
                        back.y = away.y
                        back.away = nil
                        if Self.isOnScreen(back.windowFrame, frames) { widget = back }
                    }
                }
                if widget.away == nil && !Self.isOnScreen(widget.windowFrame, frames) {
                    let middle = CGPoint(x: widget.boundingBox.midX, y: widget.boundingBox.midY)
                    var parked: Widget
                    if let gone = known.first(where: { $0.frame.contains(middle) && !frames.contains($0.frame) }) {
                        parked = Self.mapped(widget, from: gone.visible, to: home.visible)
                    } else {
                        // Nowhere known: near the middle of the main display, a little apart from the others.
                        parked = widget
                        let step = CGFloat(waiting % 8) * 26
                        parked.x = Double(home.visible.midX + step) - widget.width / 2
                        parked.y = Double(home.visible.midY - step) - widget.height / 2
                        waiting += 1
                    }
                    parked.x = parked.x.rounded()
                    parked.y = parked.y.rounded()
                    parked.away = Away(x: widget.x, y: widget.y, parkedX: parked.x, parkedY: parked.y)
                    widget = parked
                }
                list[index] = widget
            }
        }
    }

    /// The old name, from before widgets went back to their own display.
    func clampToScreens() { fitToScreens() }

    private func rememberScreens(_ screens: [KnownScreen]) {
        var list = screens
        for old in knownScreens where !list.contains(where: { $0.frame == old.frame }) { list.append(old) }
        list = Array(list.prefix(12))
        if list != knownScreens {
            knownScreens = list
            saveSettings()
        }
    }

    static func isOnScreen(_ frame: CGRect, _ screens: [CGRect]) -> Bool {
        screens.contains { screen in
            let overlap = screen.intersection(frame)
            return !overlap.isNull && overlap.width >= 24 && overlap.height >= 24
        }
    }

    /// `widget` moved from the screen area `from` to `to`, keeping its place relative to the screen: a widget
    /// against the right edge stays against it, one in the middle stays in the middle. Its size stays.
    static func mapped(_ widget: Widget, from: CGRect, to: CGRect) -> Widget {
        let box = widget.boundingBox
        func place(_ start: CGFloat, _ length: CGFloat, _ fromStart: CGFloat, _ fromLength: CGFloat,
                   _ toStart: CGFloat, _ toLength: CGFloat) -> CGFloat {
            let room = fromLength - length
            let share = room > 0 ? min(max((start - fromStart) / room, 0), 1) : 0.5
            return toStart + share * max(0, toLength - length) - (toLength < length ? (length - toLength) / 2 : 0)
        }
        var moved = widget
        moved.x += Double(place(box.minX, box.width, from.minX, from.width, to.minX, to.width) - box.minX)
        moved.y += Double(place(box.minY, box.height, from.minY, from.height, to.minY, to.height) - box.minY)
        moved.away = nil
        return moved
    }

    /// Moves widgets to the display with usable area `target`, each keeping its place relative to the
    /// screen it's on now.
    func move(_ ids: Set<UUID>, toScreen target: CGRect) {
        mutate(ids.count == 1 ? "Move to Display" : "Move Widgets to Display") { list in
            for index in list.indices where ids.contains(list[index].id) {
                let from = Self.visibleFrame(around: list[index].boundingBox)
                guard from != target else { continue }
                list[index] = Self.mapped(list[index], from: from, to: target)
            }
        }
    }
}
