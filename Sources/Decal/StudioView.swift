import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private let photoTrouble = "It may still be downloading from iCloud. Open it in Photos once, then try again."

extension View {
    /// Once a photo is picked into `selection` (by the system photo picker), loads it and hands its data to `use`
    /// on the main thread (nil if it couldn't be loaded). `selection` is cleared first, so the same photo can be
    /// picked again later.
    fileprivate func loadingPickedPhoto(_ selection: Binding<PhotosPickerItem?>, then use: @escaping (Data?) -> Void) -> some View {
        onChange(of: selection.wrappedValue) { item in
            guard let item = item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                await MainActor.run {
                    selection.wrappedValue = nil
                    use(data)
                }
            }
        }
    }

    /// The alert for a photo that couldn't be loaded.
    fileprivate func photoTroubleAlert(isPresented: Binding<Bool>) -> some View {
        alert("Couldn't load that photo", isPresented: isPresented) {
            Button("OK") {}
        } message: {
            Text(photoTrouble)
        }
    }

    /// A "That didn't work" alert showing `problem`, while there is one.
    fileprivate func problemAlert(_ problem: Binding<String?>) -> some View {
        alert("That didn't work", isPresented: problem.isPresent()) {
            Button("OK") {}
        } message: {
            Text(problem.wrappedValue ?? "")
        }
    }
}

extension Binding {
    /// True while the optional holds something; setting it to false empties it. For sheets and alerts.
    fileprivate func isPresent<Wrapped>() -> Binding<Bool> where Value == Wrapped? {
        Binding<Bool>(get: { wrappedValue != nil }, set: { if !$0 { wrappedValue = nil } })
    }
}

/// A button that opens the system photo picker (your Photos library) and hands back the chosen
/// picture's data. The picker runs outside the app, so Decal needs no access to the library itself.
private struct PhotoLibraryButton: View {
    let title: String
    /// Returns false if the data could not be used as a picture.
    let onPick: (Data) -> Bool

    @State private var item: PhotosPickerItem?
    @State private var failed = false

    var body: some View {
        PhotosPicker(selection: $item, matching: .images) { Text(title) }
            .loadingPickedPhoto($item) { data in
                if let data = data, onPick(data) { return }
                failed = true
            }
            .photoTroubleAlert(isPresented: $failed)
    }
}

extension WidgetStore {
    func binding(for id: UUID) -> Binding<Widget> {
        Binding(
            get: { self.widgets.first(where: { $0.id == id }) ?? Widget() },
            set: { new in self.update(id) { $0 = new } }
        )
    }
}

/// Asks for a picture file. Nil if cancelled.
func choosePictureFile(message: String) -> URL? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.allowsMultipleSelection = false
    panel.message = message
    return panel.runModal() == .OK ? panel.url : nil
}

/// Takes the first dropped picture, as a file or as picture data (dragged from a browser, say),
/// and hands it over on the main queue.
private func loadDroppedPicture(_ providers: [NSItemProvider],
                                file: @escaping (URL) -> Void, data: @escaping (Data) -> Void) -> Bool {
    if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url = url else { return }
            DispatchQueue.main.async { file(url) }
        }
        return true
    }
    if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) {
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { blob, _ in
            guard let blob = blob else { return }
            DispatchQueue.main.async { data(blob) }
        }
        return true
    }
    return false
}

/// A widget's words as one line, for lists and previews.
private func plainLine(_ widget: Widget) -> String {
    LiveText.render(widget.text.content)
        .components(separatedBy: "\n")
        .map { $0.hasPrefix("^") ? String($0.dropFirst()) : $0 }
        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        .joined(separator: " · ")
}

private struct Thumbnail: View {
    let widget: Widget
    let image: NSImage?
    let side: CGFloat

    var body: some View {
        Group {
            if let image = image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else if widget.isTextOnly {
                Image(systemName: "textformat").foregroundStyle(.secondary)
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
    }
}

// MARK: - Studio window

struct StudioView: View {
    @ObservedObject var store: WidgetStore
    @State private var choosingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var photoFailed = false

    var body: some View {
        NavigationSplitView {
            List(selection: $store.selection) {
                ForEach(store.widgets) { widget in
                    row(widget)
                        .tag(widget.id)
                        .contextMenu { rowMenu(widget) }
                }
                .onMove { store.moveWidgets(fromOffsets: $0, toOffset: $1) }
            }
            .onDeleteCommand { store.delete(store.selection) }
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
            .safeAreaInset(edge: .top) { LayoutBar(store: store, editing: $store.editingLayout) }
            .safeAreaInset(edge: .bottom) { footer }
        } detail: {
            detail
        }
        .frame(minWidth: 760, minHeight: 560)
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
        .loadingPickedPhoto($photo) { data in
            if let data = data, store.addWidget(imageData: data) != nil { return }
            photoFailed = true
        }
        .photoTroubleAlert(isPresented: $photoFailed)
        .sheet(isPresented: $store.editingLayout.isPresent()) {
            if let id = store.editingLayout { LayoutEditor(store: store, layoutID: id) }
        }
    }

    private func row(_ widget: Widget) -> some View {
        HStack(spacing: 10) {
            Thumbnail(widget: widget, image: store.image(for: widget), side: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(widget.name).lineLimit(1)
                Text(subtitle(widget)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private func subtitle(_ widget: Widget) -> String {
        if widget.action.kind != .none { return widget.action.summary }
        if !widget.text.isEmpty { return plainLine(widget) }
        return widget.action.summary
    }

    @ViewBuilder private func rowMenu(_ widget: Widget) -> some View {
        let ids: Set<UUID> = store.selection.contains(widget.id) ? store.selection : [widget.id]
        Button(ids.count > 1 ? "Duplicate \(ids.count) Widgets" : "Duplicate") { store.duplicate(ids) }
        Button("Bring to Front") { store.bringToFront(ids) }
        Button("Send to Back") { store.sendToBack(ids) }
        Divider()
        Button(ids.count > 1 ? "Delete \(ids.count) Widgets" : "Delete", role: .destructive) { store.delete(ids) }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if store.isHidden {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash")
                    Text("Widgets are hidden").font(.caption)
                    Spacer()
                    Button("Show") { store.isHidden = false }.controlSize(.small)
                }
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                NewWidgetMenu(store: store, choosingPhoto: $choosingPhoto)
                Spacer()
                Toggle(isOn: $store.isArranging) {
                    Label("Arrange", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                }
                .toggleStyle(.button)
                .disabled(store.widgets.isEmpty)
                .help("Move, resize and rotate widgets right on the desktop")
            }
        }
        .padding(10)
    }

    @ViewBuilder private var detail: some View {
        let live = store.selection.filter { id in store.widgets.contains { $0.id == id } }
        if live.count == 1, let id = live.first {
            WidgetEditor(store: store, widget: store.binding(for: id)).id(id)
        } else if live.count > 1 {
            MultiEditor(store: store, ids: live)
        } else {
            EmptyStudio(store: store, choosingPhoto: $choosingPhoto)
        }
    }
}

private struct NewWidgetMenu: View {
    @ObservedObject var store: WidgetStore
    @Binding var choosingPhoto: Bool

    var body: some View {
        Menu {
            Button("Blank Widget") { store.addWidget() }
            Button("From a Picture File…") {
                if let url = choosePictureFile(message: "Choose a picture for the new widget") { store.addWidget(imageAt: url) }
            }
            Button("From Photos…") { choosingPhoto = true }
            Button("From the Clipboard") {
                if store.addWidget(from: .general) == nil { NSSound.beep() }
            }
            Divider()
            ForEach(WidgetTemplate.allCases) { template in
                Button { store.addWidget(template: template) } label: { Label(template.title, systemImage: template.symbol) }
            }
        } label: {
            Label("New Widget", systemImage: "plus")
        } primaryAction: {
            store.addWidget()
        }
        .fixedSize()
        .help("A blank widget. The arrow offers pictures, Photos, the clipboard and live widgets.")
    }
}

private struct EmptyStudio: View {
    @ObservedObject var store: WidgetStore
    @Binding var choosingPhoto: Bool
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            Text(store.widgets.isEmpty ? "Make your first widget" : "Select a widget")
                .font(.title2.weight(.semibold))
            Text("Drop any picture here, or start with a blank widget.\nThen choose what happens when you click it.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            HStack {
                Button("New Widget") { store.addWidget() }
                    .buttonStyle(.borderedProminent)
                Button("From Photos…") { choosingPhoto = true }
                Button("From the Clipboard") {
                    if store.addWidget(from: .general) == nil { NSSound.beep() }
                }
            }
            .controlSize(.large)
            Text("Or start with a live widget")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 10)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
                ForEach(WidgetTemplate.allCases) { template in
                    Button { store.addWidget(template: template) } label: {
                        Label(template.title, systemImage: template.symbol).frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(maxWidth: 520)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(dropTargeted ? Color.accentColor.opacity(0.1) : Color.clear)
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            loadDroppedPicture(providers, file: { _ = store.addWidget(imageAt: $0) }, data: { _ = store.addWidget(imageData: $0) })
        }
    }
}

// MARK: - Layouts

private struct WallpaperThumb: View {
    let image: NSImage?
    let size: CGSize

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size.height * 0.16).fill(Color.primary.opacity(0.08))
            if let image = image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: size.height * 0.16))
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary).font(.system(size: size.height * 0.4))
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay(RoundedRectangle(cornerRadius: size.height * 0.16).strokeBorder(Color.primary.opacity(0.15)))
    }
}

/// The top of the sidebar: which layout is showing, and switching between layouts.
struct LayoutBar: View {
    @ObservedObject var store: WidgetStore
    @Binding var editing: UUID?
    @State private var confirmingDelete = false

    var body: some View {
        let active = store.activeLayout
        HStack(spacing: 10) {
            WallpaperThumb(image: store.thumbnail(for: active.wallpaper), size: CGSize(width: 40, height: 26))
            VStack(alignment: .leading, spacing: 1) {
                Text("Layout").font(.caption2).foregroundStyle(.secondary)
                Menu {
                    ForEach(store.layouts) { layout in
                        Button { store.switchToLayout(layout.id) } label: {
                            if layout.id == store.activeLayoutID {
                                Label(layout.name + (store.desktopLabel(for: layout).map { " — \($0)" } ?? ""), systemImage: "checkmark")
                            } else {
                                Text(layout.name + (store.desktopLabel(for: layout).map { " — \($0)" } ?? ""))
                            }
                        }
                    }
                    Divider()
                    Button("New Layout") { editing = store.addLayout().id }
                    Button("Duplicate “\(active.name)”") { editing = store.addLayout(copying: active.id).id }
                    Button("Name and Wallpaper…") { editing = active.id }
                    Divider()
                    Button("Delete “\(active.name)”…") { confirmingDelete = true }
                        .disabled(store.layouts.count < 2)
                } label: {
                    Text(active.name).lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Each layout is its own set of widgets with its own wallpaper. Switch, add and edit them here.")
            }
            Spacer(minLength: 0)
            Button { editing = active.id } label: { Image(systemName: "photo.on.rectangle") }
                .buttonStyle(.borderless)
                .help("Name and wallpaper of this layout")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .confirmationDialog("Delete the layout “\(active.name)”?", isPresented: $confirmingDelete) {
            Button("Delete Layout", role: .destructive) { store.deleteLayout(active.id) }
        } message: {
            Text("Its \(store.widgetCount(in: active.id)) widgets and Decal's copies of their pictures go too. This can't be undone.")
        }
    }
}

/// Names a layout and pairs a wallpaper with it.
struct LayoutEditor: View {
    @ObservedObject var store: WidgetStore
    let layoutID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var choosingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var problem: String?

    private var layout: Layout? { store.currentLayouts.first { $0.id == layoutID } }

    private var caption: String {
        guard let wallpaper = layout?.wallpaper else {
            return "Switching to this layout leaves the wallpaper as it is."
        }
        if wallpaper.systemOnly {
            return "This layout goes with \(wallpaper.label ?? "one of Apple's wallpapers"). Apps can't switch to Apple's moving or "
                + "dynamic wallpapers, so switching to this layout leaves the wallpaper as it is. To pair one with it, choose a picture or a color."
        }
        return "Switching to this layout puts \(wallpaper.label ?? "this wallpaper") on. A picture or color you choose in System Settings "
            + "while the layout is showing becomes its wallpaper too."
    }

    private var showOnCaption: String {
        guard let layout = layout, layout.showOn == .oneDesktop else {
            return "Shows on every desktop that has no layout of its own. Its wallpaper goes onto each desktop as you go to it."
        }
        return "Shows only on the desktop where you chose this. Going there puts this layout and its wallpaper on; other desktops get the layout for all desktops."
    }

    /// "Black", or the picture's name.
    private var wallpaperName: String {
        guard let wallpaper = layout?.wallpaper else { return "No wallpaper of its own" }
        if let label = wallpaper.label { return label }
        let source = wallpaper.path ?? wallpaper.file ?? ""
        let name = (source as NSString).lastPathComponent
        return wallpaper.path == nil ? "A picture" : (name as NSString).deletingPathExtension
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Layout").font(.title2.weight(.semibold))
            TextField("Name", text: $name, prompt: Text("School, Gaming, Focus…"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { store.renameLayout(layoutID, to: name) }
            Text("Show on").font(.headline)
            Picker("Show on", selection: Binding(
                get: { layout?.showOn == .oneDesktop },
                set: { onlyHere in
                    if onlyHere {
                        problem = store.showOnlyOnDesktopShowing(layoutID, screen: NSApp.keyWindow?.screen ?? NSScreen.main)
                    } else {
                        store.setShowOn(.allDesktops, for: layoutID)
                    }
                })) {
                Text("All desktops").tag(false)
                Text("Only this desktop").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Text(showOnCaption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if store.desktops.assignedInDock() {
                Label(DesktopTracker.dockAssignmentAdvice, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("Wallpaper").font(.headline)
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    WallpaperThumb(image: store.thumbnail(for: layout?.wallpaper), size: CGSize(width: 192, height: 120))
                    Text(wallpaperName).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 192, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Button("Choose Picture…") {
                        guard let url = choosePictureFile(message: "Choose a wallpaper for this layout") else { return }
                        if !store.setWallpaper(fileAt: url, for: layoutID) { problem = "That file isn't a picture Decal can use." }
                    }
                    Button("Choose from Photos…") { choosingPhoto = true }
                    Menu("Choose a Color") {
                        ForEach(SystemWallpaper.colors(), id: \.url) { color in
                            Button(color.name) { store.useColor(color.url, named: color.name, for: layoutID) }
                        }
                    }
                    .fixedSize()
                    Button("Use the Current Wallpaper") {
                        store.syncWallpaper()
                        store.useCurrentWallpaper(for: layoutID)
                    }
                    Button("Leave the Wallpaper Alone") { store.leaveWallpaperAlone(for: layoutID) }
                        .disabled(layout?.wallpaper == nil)
                }
            }
            Text(caption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("\(store.widgetCount(in: layoutID)) widgets").foregroundStyle(.secondary)
                Spacer()
                if layoutID != store.activeLayoutID {
                    Button("Switch to It") {
                        store.renameLayout(layoutID, to: name)
                        store.switchToLayout(layoutID)
                        dismiss()
                    }
                }
                Button("Done") {
                    store.renameLayout(layoutID, to: name)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 470)
        .onAppear {
            name = layout?.name ?? ""
            store.syncWallpaper() // pick up a wallpaper just chosen in System Settings
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
        .loadingPickedPhoto($photo) { data in
            if let data = data, store.setWallpaper(data: data, for: layoutID) { return }
            problem = photoTrouble
        }
        .problemAlert($problem)
    }
}

// MARK: - Spotify

/// Connecting Spotify for Now Playing widgets: the Client ID of the user's own Spotify app, signing in
/// and out, and how to set the app up.
struct SpotifySettings: View {
    @ObservedObject var center: NowPlayingCenter
    @State private var showsSteps: Bool?
    @State private var copied = false

    private var status: (title: String, detail: String, symbol: String, tint: Color) {
        switch center.status {
        case .needsSetup:
            return ("Not set up", "Make a Spotify app (steps below), then paste its Client ID here.", "music.note", .secondary)
        case .signedOut(let reason):
            return ("Not signed in", reason ?? "Sign in to show what's playing.", "person.crop.circle.badge.xmark", .secondary)
        case .signingIn:
            return ("Waiting for Spotify…", "Finish signing in in your browser. If Spotify's page says the redirect URI is invalid, save the one chosen below in your Spotify app, then try again.", "person.badge.key", .accentColor)
        case .nothingPlaying:
            return ("Connected", "Nothing is playing right now.", "checkmark.circle.fill", .green)
        case .playing:
            let song = center.playback.map { $0.artist.isEmpty ? $0.title : "\($0.title) – \($0.artist)" } ?? ""
            return ("Connected", (center.playback?.isPlaying == false ? "Paused: " : "Playing: ") + song, "checkmark.circle.fill", .green)
        case .offline:
            return ("Offline", "Can't reach Spotify. Decal keeps trying.", "wifi.slash", .orange)
        case .problem(let message):
            return ("Spotify refused", message, "exclamationmark.triangle.fill", .orange)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: status.symbol).font(.title2).foregroundStyle(status.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.title).font(.headline)
                Text(status.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if center.status == .signingIn {
                Button("Cancel") { center.cancelSignIn() }
            } else if center.isSignedIn {
                Button("Sign Out") { center.signOut() }
            } else {
                Button("Sign In with Spotify") { center.signIn() }
                    .buttonStyle(.borderedProminent)
                    .disabled(center.clientID.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        LabeledContent("Client ID") {
            TextField("Client ID", text: $center.clientID, prompt: Text("From your Spotify app's settings"))
                .labelsHidden()
                .font(.system(.body, design: .monospaced))
        }
        Toggle("When nothing plays, keep showing the last song", isOn: $center.keepsLastSong)
            .help("Paused, with its play button starting Spotify again (opening the app if needed). Off: the widget leaves the desktop until music plays.")
        Picker("Redirect URI", selection: $center.returnAddress) {
            Text(SpotifyAuth.dashboardRedirectURI).tag(NowPlayingCenter.ReturnAddress.loopback)
            Text(SpotifyAuth.appLinkRedirectURI).tag(NowPlayingCenter.ReturnAddress.appLink)
        }
        .help("The address registered in your Spotify app. Spotify sends your browser there after you sign in.")
        DisclosureGroup("How to set up Spotify", isExpanded: Binding(
            get: { showsSteps ?? !center.isSignedIn },
            set: { showsSteps = $0 })) {
            VStack(alignment: .leading, spacing: 8) {
                step(1, "Open the Spotify Developer Dashboard and log in with your Spotify account (it needs Premium).")
                Link("developer.spotify.com/dashboard", destination: URL(string: "https://developer.spotify.com/dashboard")!)
                    .padding(.leading, 22)
                step(2, "Create an app. Any name and description will do. Tick \"Web API\".")
                step(3, "Add this Redirect URI, then Save:")
                HStack {
                    Text(center.returnAddress.redirectURI).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(center.returnAddress.redirectURI, forType: .string)
                        copied = true
                    }
                    .controlSize(.small)
                }
                .padding(.leading, 22)
                Text(center.returnAddress == .loopback
                     ? "Spotify may say this address \"is not secure\". Its rules allow it for 127.0.0.1, so click Save anyway. If it won't save, choose decal://spotify-callback under Redirect URI above, and add that instead."
                     : "When you approve, your browser asks to open Decal. Allow it, and Decal finishes signing in.")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 22).fixedSize(horizontal: false, vertical: true)
                step(4, "In the app's settings, under User Management, add your own Spotify account's email.")
                step(5, "Copy the app's Client ID into the field above, then click Sign In with Spotify.")
            }
            .padding(.top, 4)
        }
        Text("Decal only reads what's playing. Your sign-in stays in your Mac's keychain, and lyrics come from LRCLIB. No client secret is used.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).").font(.callout.weight(.semibold)).frame(width: 14, alignment: .trailing)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Installs Decal's screen saver, which shows the song, its art and lyrics full screen while the Mac is idle.
struct ScreenSaverSettings: View {
    @State private var state = ScreenSaverInstaller.state()
    @State private var problem: String?

    private var words: (title: String, detail: String) {
        switch state {
        case .installed:
            return ("Screen saver installed",
                    "Choose “Decal Now Playing” in \(ScreenSaverInstaller.whereToChoose). Decal has to be running for it to show what's playing.")
        case .outdated:
            return ("Screen saver needs updating", "An older version is installed.")
        case .notInstalled:
            return ("Screen saver", "Shows the song, its album art and lyrics full screen while your Mac is idle, under a big clock.")
        case .unavailable:
            return ("Screen saver", "Not included in this copy of Decal.")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles.tv").font(.title2)
                .foregroundStyle(state == .installed ? Color.accentColor : Color.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(words.title).font(.headline)
                Text(words.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            switch state {
            case .notInstalled, .outdated:
                Button(state == .outdated ? "Update" : "Install") { install() }.buttonStyle(.borderedProminent)
            case .installed:
                Button("Open Settings") { ScreenSaverInstaller.openSettings() }
            case .unavailable:
                EmptyView()
            }
        }
        if state == .installed {
            HStack {
                Spacer()
                Button("Remove Screen Saver") { remove() }.controlSize(.small)
            }
        }
        if let problem = problem {
            Text(problem).font(.caption).foregroundStyle(.red)
        }
    }

    private func install() {
        do {
            try ScreenSaverInstaller.install()
            problem = nil
            state = ScreenSaverInstaller.state()
            ScreenSaverInstaller.openSettings()
        } catch {
            problem = "Couldn't install the screen saver: \(error.localizedDescription)"
        }
    }

    private func remove() {
        do {
            try ScreenSaverInstaller.remove()
            problem = nil
        } catch {
            problem = "Couldn't remove the screen saver: \(error.localizedDescription)"
        }
        state = ScreenSaverInstaller.state()
    }
}

// MARK: - Several widgets at once

private struct MultiEditor: View {
    @ObservedObject var store: WidgetStore
    let ids: Set<UUID>
    @State private var confirmingDelete = false

    private var chosen: [Widget] { store.widgets.filter { ids.contains($0.id) } }

    /// A setting shared by all the selected widgets: shows the first one's, and changes them all.
    private func shared<Value>(_ path: WritableKeyPath<Widget, Value>, _ title: String) -> Binding<Value> {
        Binding(
            get: { chosen.first?[keyPath: path] ?? Widget()[keyPath: path] },
            set: { value in store.update(ids, title: title) { $0[keyPath: path] = value } })
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(ids.count) widgets selected").font(.headline)
                    Text("Changes here apply to all of them. Shift-click or ⌘-click in the list to change the selection.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                HStack {
                    Text("Move them together on the desktop.").foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        store.selection = ids
                        store.isArranging = true
                    } label: { Label("Adjust on Desktop", systemImage: "hand.point.up.left") }
                        .buttonStyle(.borderedProminent)
                }
            }
            Section("Align") {
                HStack(spacing: 6) {
                    ForEach(AlignEdge.allCases) { edge in
                        Button { store.align(ids, edge) } label: { Image(systemName: edge.symbol) }
                            .help("Line up their \(edge.title.lowercased()) edges")
                    }
                    Spacer()
                }
                HStack {
                    ForEach(DistributeAxis.allCases) { axis in
                        Button { store.distribute(ids, axis) } label: { Label("Space Evenly \(axis.title)", systemImage: axis.symbol) }
                            .disabled(ids.count < 3)
                    }
                }
                if ids.count < 3 {
                    Text("Spacing evenly needs three or more widgets.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Look") {
                Picker("Style", selection: shared(\.style, "Change Look")) {
                    ForEach(WidgetStyle.allCases) { Text($0.title).tag($0) }
                }
                Picker("Placement", selection: shared(\.layer, "Change Placement")) {
                    ForEach(WidgetLayer.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Rounded corners") {
                    HStack {
                        Slider(value: shared(\.cornerRadius, "Change Look"), in: 0...120)
                        Button("Apple") { store.update(ids, title: "Change Look") { $0.cornerRadius = Widget.appleCornerRadius } }
                    }
                }
                LabeledContent("Opacity") { Slider(value: shared(\.opacity, "Change Look"), in: 0.15...1) }
                Toggle("Shadow", isOn: shared(\.shadow, "Change Look"))
            }
            Section("Order") {
                HStack {
                    Button("Bring to Front") { store.bringToFront(ids) }
                    Button("Send to Back") { store.sendToBack(ids) }
                }
            }
            Section {
                HStack {
                    Button("Duplicate All") { store.duplicate(ids) }
                    Spacer()
                    Button("Delete \(ids.count) Widgets…", role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete \(ids.count) widgets?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { store.delete(ids) }
        } message: {
            Text("Undo brings them back. Your original image files aren't touched.")
        }
    }
}

// MARK: - Editor for one widget

private struct WidgetEditor: View {
    @ObservedObject var store: WidgetStore
    @Binding var widget: Widget

    @State private var dropTargeted = false
    @State private var keepProportions = true
    @State private var testStatus: String?
    @State private var testFailed = false
    @State private var confirmingDelete = false
    @State private var problem: String?
    @AppStorage("DecalShowExactNumbers") private var showExactNumbers = false

    var body: some View {
        Form {
            if widget.kind == .nowPlaying {
                Section("Spotify") { SpotifySettings(center: store.nowPlaying) }
                Section("Screen Saver") { ScreenSaverSettings() }
                Section("Name") {
                    TextField("Name", text: $widget.name).labelsHidden()
                }
            } else {
                Section("Picture") { imageWell }
                Section("Name") {
                    TextField("Name", text: $widget.name).labelsHidden()
                }
                Section("When Clicked") { actionControls }
                Section("Text") { textControls }
            }
            Section("Size & Position") { placementControls }
            Section("Look") { lookControls }
            Section("Arrange") { arrangeControls }
            Section {
                HStack {
                    Button("Duplicate") { store.duplicate(widget.id) }
                    Spacer()
                    Button("Delete Widget…", role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete “\(widget.name)”?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { store.delete(widget.id) }
        } message: {
            Text("Undo brings it back. Your original image file isn't touched.")
        }
        .problemAlert($problem)
    }

    // MARK: Picture

    private var isAnimated: Bool {
        widget.imageFile.flatMap { store.images.facts(for: $0)?.animated } ?? false
    }

    private var imageWell: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06))
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(dropTargeted ? Color.accentColor : Color.primary.opacity(0.2),
                                  style: StrokeStyle(lineWidth: dropTargeted ? 2 : 1, dash: [5, 4]))
                if let image = store.image(for: widget) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(8)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo.badge.plus").font(.title)
                        Text("Drop a picture").font(.caption)
                    }
                    .foregroundStyle(.secondary)
                }
                if isRemovingBackground {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 150, height: 110)
            .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
                loadDroppedPicture(providers,
                                   file: { _ = store.setImage(from: $0, for: widget.id) },
                                   data: { _ = store.setImage(data: $0, for: widget.id) })
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Choose…") { chooseImage() }
                    PhotoLibraryButton(title: "Photos…") { data in
                        store.setImage(data: data, for: widget.id)
                    }
                    Button("Paste") {
                        if !store.setImage(from: .general, for: widget.id) { NSSound.beep() }
                    }
                    .help("Use the picture on the clipboard")
                }
                if widget.imageFile != nil {
                    HStack {
                        if widget.cutout != nil {
                            Button("Restore Background") { store.restoreBackground(for: widget.id) }
                                .help("Put the photo's background back")
                        } else {
                            Button(isRemovingBackground ? "Removing Background…" : "Remove Background") { removeBackground(mainOnly: nil) }
                                .disabled(isRemovingBackground || !SubjectCutout.isSupported || isAnimated)
                                .help("Keep just the person, animal or object, as Photos does when you lift a subject")
                        }
                        Button("Remove Picture") { store.removeImage(for: widget.id) }
                    }
                    if let cut = widget.cutout, cut.subjects > 1 {
                        Toggle("Keep only the main subject", isOn: Binding(
                            get: { cut.mainOnly },
                            set: { removeBackground(mainOnly: $0) }))
                            .toggleStyle(.checkbox)
                            .disabled(isRemovingBackground)
                            .help("The photo has \(cut.subjects) subjects. Keep just the largest one, or all of them.")
                    }
                }
                Text(imageHint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var imageHint: String {
        if widget.imageFile == nil && !widget.text.isEmpty {
            return "No picture: the widget shows just its text."
        }
        if widget.imageFile == nil && widget.action.kind == .app && !widget.action.target.isEmpty {
            return "Showing the app's own icon until you pick a picture."
        }
        if widget.cutout != nil {
            return "Background removed. The subject stays where it was on your desktop; Restore Background puts the rest back."
        }
        return "Any picture works, including GIFs. One with a transparent background floats with no box around it; Remove Background makes one."
    }

    private func chooseImage() {
        if let url = choosePictureFile(message: "Choose a picture for this widget") {
            store.setImage(from: url, for: widget.id)
        }
    }

    private var isRemovingBackground: Bool { store.removingBackground.contains(widget.id) }

    private func removeBackground(mainOnly: Bool?) {
        store.removeBackground(for: widget.id, mainOnly: mainOnly) { error in problem = error }
    }

    // MARK: Action

    /// Switching action type clears the old target: an app path is meaningless as a web address.
    private var kindBinding: Binding<ActionKind> {
        Binding(
            get: { widget.action.kind },
            set: { new in
                guard new != widget.action.kind else { return }
                widget.action = WidgetAction(kind: new, target: "")
                testStatus = nil
            }
        )
    }

    @ViewBuilder private var actionControls: some View {
        Picker("Action", selection: kindBinding) {
            ForEach(ActionKind.allCases) { kind in
                Label(kind.title, systemImage: kind.symbol).tag(kind)
            }
        }
        switch widget.action.kind {
        case .none:
            Text("Until you choose an action, clicking the widget opens this editor.")
                .font(.caption).foregroundStyle(.secondary)
        case .app:
            chosenItem("App", button: "Choose App…", choose: chooseApp)
        case .url:
            TextField("Address", text: $widget.action.target, prompt: Text("claude.ai"))
        case .file:
            chosenItem("Item", button: "Choose…", choose: chooseFile)
        case .shortcut:
            TextField("Shortcut", text: $widget.action.target, prompt: Text("Its name in the Shortcuts app"))
        case .shell:
            TextField("Command", text: $widget.action.target, prompt: Text("open -a Claude"), axis: .vertical)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1...4)
        }
        if widget.action.kind != .none {
            HStack {
                Button("Test Action") { test() }
                if let status = testStatus {
                    Label(status, systemImage: testFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(testFailed ? Color.orange : Color.green)
                        .font(.caption)
                        .lineLimit(3)
                }
            }
        }
    }

    private var chosenItemName: String? {
        let target = widget.action.target
        return target.isEmpty ? nil : FileManager.default.displayName(atPath: target)
    }

    /// The app or item a click opens, with a button to choose it.
    private func chosenItem(_ title: String, button: String, choose: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            HStack {
                Text(chosenItemName ?? "None chosen").foregroundStyle(chosenItemName == nil ? .secondary : .primary)
                Button(button, action: choose)
            }
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.message = "Choose the app this widget opens"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var updated = widget
        updated.action.target = url.path
        if updated.name.hasPrefix("Widget ") || updated.name == "New Widget" {
            updated.name = url.deletingPathExtension().lastPathComponent
        }
        widget = updated
        testStatus = nil
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose the file or folder this widget opens"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        widget.action.target = url.path
        testStatus = nil
    }

    private func test() {
        testFailed = false
        testStatus = "Running…"
        ActionRunner.run(widget.action) { error in
            testFailed = error != nil
            testStatus = error ?? "Worked"
        }
    }

    // MARK: Text

    private static let countdownPattern = try! NSRegularExpression(
        pattern: #"\{\s*days\s+(until|since)\s+(\d{4})-(\d{1,2})-(\d{1,2})\s*\}"#, options: [.caseInsensitive])

    /// The date in the first "{days until …}" word, as something a date picker can change.
    private var countdownDate: Binding<Date>? {
        let content = widget.text.content
        let text = content as NSString
        guard let match = Self.countdownPattern.firstMatch(in: content, range: NSRange(location: 0, length: text.length)) else { return nil }
        func number(_ group: Int) -> Int { Int(text.substring(with: match.range(at: group))) ?? 1 }
        let calendar = Calendar(identifier: .gregorian)
        guard let date = calendar.date(from: DateComponents(year: number(2), month: number(3), day: number(4))) else { return nil }
        let direction = text.substring(with: match.range(at: 1)).lowercased()
        return Binding(
            get: { date },
            set: { new in
                let parts = calendar.dateComponents([.year, .month, .day], from: new)
                let day = String(format: "%04d-%02d-%02d", parts.year ?? 2000, parts.month ?? 1, parts.day ?? 1)
                widget.text.content = text.replacingCharacters(in: match.range, with: "{days \(direction) \(day)}")
            })
    }

    private func insert(_ token: String) {
        var content = widget.text.content
        if let last = content.last, !last.isWhitespace { content += " " }
        widget.text.content = content + token
    }

    private var fitsWidget: Binding<Bool> {
        Binding(get: { widget.text.size == 0 }, set: { fit in widget.text.size = fit ? 0 : 48 })
    }

    private var automaticColor: Binding<Bool> {
        Binding(get: { widget.text.color == nil }, set: { automatic in widget.text.color = automatic ? nil : "#FFFFFF" })
    }

    private var textColor: Binding<Color> {
        Binding(
            get: { Color(nsColor: widget.text.color.flatMap(TextOverlayView.color(hex:)) ?? .white) },
            set: { widget.text.color = TextOverlayView.hex(NSColor($0)) })
    }

    @ViewBuilder private var textControls: some View {
        TextField("Text", text: $widget.text.content, prompt: Text("Words to show, such as {time}"), axis: .vertical)
            .lineLimit(1...5)
            .labelsHidden()
        HStack {
            Menu("Insert Live Word") {
                ForEach(LiveText.menu, id: \.token) { item in
                    Button(item.title) { insert(item.token) }
                }
                Divider()
                Button("Days Until a Date") {
                    let inAMonth = Calendar(identifier: .gregorian).date(byAdding: .day, value: 30, to: Date()) ?? Date()
                    insert(LiveText.daysUntilToken(inAMonth))
                }
            }
            .fixedSize()
            Spacer()
            if !widget.text.isEmpty {
                Text("Shows: " + plainLine(widget)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        if let date = countdownDate {
            DatePicker("Count to", selection: date, displayedComponents: .date)
        }
        if !widget.text.isEmpty {
            Picker("Font", selection: $widget.text.face) {
                ForEach(TextFace.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Weight", selection: $widget.text.weight) {
                ForEach(TextWeight.allCases) { Text($0.title).tag($0) }
            }
            LabeledContent("Size") {
                HStack {
                    Toggle("Fit the widget", isOn: fitsWidget).toggleStyle(.checkbox).fixedSize()
                    if widget.text.size != 0 {
                        Slider(value: $widget.text.size, in: 6...300)
                        TextField("Size", value: $widget.text.size, format: .number.precision(.fractionLength(0)))
                            .labelsHidden()
                            .frame(width: 52)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
            LabeledContent("Color") {
                HStack {
                    if widget.text.color != nil {
                        ColorPicker("Color", selection: textColor, supportsOpacity: true).labelsHidden()
                    }
                    Toggle("Automatic", isOn: automaticColor).toggleStyle(.checkbox).fixedSize()
                }
            }
            Picker("Alignment", selection: $widget.text.alignment) {
                ForEach(TextAlign.allCases) { Image(systemName: $0.symbol).help($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Position", selection: $widget.text.position) {
                ForEach(TextPosition.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Shadow behind the text", isOn: $widget.text.shadow)
        }
        Text("Words in braces fill themselves in and stay current: {time}, {weekday}, {battery} and more. Start a line with ^ to make it a small caption.")
            .font(.caption).foregroundStyle(.secondary)
    }

    // MARK: Size and position (mostly done on the desktop)

    /// Changes one side, optionally scaling the other with it, and grows the widget around its center.
    private func sideBinding(_ side: WritableKeyPath<Widget, Double>,
                             other: WritableKeyPath<Widget, Double>) -> Binding<Double> {
        Binding(
            get: { widget[keyPath: side] },
            set: { requested in
                func clamp(_ v: Double) -> Double { min(max(v.rounded(), Widget.minSide), Widget.maxSide) }
                var updated = widget
                let oldWidth = updated.width, oldHeight = updated.height
                let oldSide = updated[keyPath: side]
                let newSide = clamp(requested)
                if keepProportions, oldSide > 0 {
                    updated[keyPath: other] = clamp(updated[keyPath: other] * newSide / oldSide)
                }
                updated[keyPath: side] = newSide
                updated.x -= (updated.width - oldWidth) / 2
                updated.y -= (updated.height - oldHeight) / 2
                widget = updated
            }
        )
    }

    private func adjustOnDesktop() {
        store.selection = [widget.id]
        store.isArranging = true
    }

    @ViewBuilder private var placementControls: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Int(widget.width)) × \(Int(widget.height)) points").monospacedDigit()
                Text(widget.rotation == 0 ? "Upright" : "Turned \(Int(widget.rotation))°")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: adjustOnDesktop) { Label("Adjust on Desktop", systemImage: "hand.point.up.left") }
                .buttonStyle(.borderedProminent)
                .help("Move, resize and rotate it right on your desktop (⌘E)")
        }
        Text("On the desktop: drag to move, pull a corner to resize, swing the round handle below it to rotate. Guides show when it lines up with something.")
            .font(.caption).foregroundStyle(.secondary)
        if NSScreen.screens.count > 1 {
            let screens = NSScreen.screens
            let here = WidgetStore.visibleFrame(around: widget.boundingBox)
            LabeledContent("Display") {
                Menu(screens.first { $0.visibleFrame == here }?.localizedName ?? "Display") {
                    ForEach(screens.indices, id: \.self) { index in
                        Button(screens[index].localizedName) { store.move([widget.id], toScreen: screens[index].visibleFrame) }
                    }
                }
                .fixedSize()
                .help("Move it to another display, keeping its place on the screen")
            }
        }
        LabeledContent("Apple widget sizes") {
            HStack {
                ForEach(Widget.appleSizes, id: \.name) { size in
                    Button(size.name) { resize(to: size.width, size.height) }
                        .help("\(Int(size.width)) × \(Int(size.height)) points, like Apple's \(size.name.lowercased()) widget")
                }
            }
        }
        HStack {
            Button { widget.rotation -= 90 } label: { Label("Rotate Left", systemImage: "rotate.left") }
            Button { widget.rotation += 90 } label: { Label("Rotate Right", systemImage: "rotate.right") }
            Toggle(isOn: $widget.mirrored) { Label("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                .toggleStyle(.button)
                .disabled(widget.imageFile == nil || isAnimated)
                .help("Show the picture as in a mirror")
            Spacer()
            Button("Match Picture Shape") { store.matchImageProportions(widget.id) }
                .disabled(store.image(for: widget) == nil)
                .help("Reshape the widget so its picture fills it")
        }
        DisclosureGroup("Exact numbers", isExpanded: $showExactNumbers) {
            numberRow("Width", sideBinding(\.width, other: \.height), unit: "pt")
            numberRow("Height", sideBinding(\.height, other: \.width), unit: "pt")
            Toggle("Keep proportions", isOn: $keepProportions)
            HStack {
                numberRow("Angle", $widget.rotation, unit: "°")
                Button("Upright") { widget.rotation = 0 }
                    .disabled(widget.rotation == 0)
            }
        }
    }

    private func numberRow(_ title: String, _ value: Binding<Double>, unit: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, value: value, format: .number.precision(.fractionLength(0)))
                    .labelsHidden()
                    .frame(width: 70)
                    .multilineTextAlignment(.trailing)
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }

    /// Sets an exact size, growing or shrinking around the widget's center.
    private func resize(to width: Double, _ height: Double) {
        var updated = widget
        updated.x -= (width - updated.width) / 2
        updated.y -= (height - updated.height) / 2
        updated.width = width
        updated.height = height
        widget = updated
    }

    // MARK: Look

    /// Choosing a tile for the first time also gives it Apple's widget corners, unless the corners were changed already.
    private var styleBinding: Binding<WidgetStyle> {
        Binding(
            get: { widget.style },
            set: { new in
                var updated = widget
                if !updated.style.isTile && new.isTile && updated.cornerRadius == Widget().cornerRadius {
                    updated.cornerRadius = Widget.appleCornerRadius
                }
                updated.style = new
                widget = updated
            }
        )
    }

    private var glassCaption: String {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let system = SystemWidgetStyle.current(darkMode: dark).title.lowercased()
        return "Liquid Glass looks like Apple's own widgets as this Mac shows them (yours are set to \(system) in "
            + "System Settings › Appearance › Icon & widget style). Clear Glass is always clear. Frosted is a plain blur."
    }

    @ViewBuilder private var lookControls: some View {
        Picker("Style", selection: styleBinding) {
            ForEach(WidgetStyle.allCases) { Text($0.title).tag($0) }
        }
        if widget.style.isTile {
            LabeledContent("Padding") { Slider(value: $widget.padding, in: 0...60) }
            Text(glassCaption).font(.caption).foregroundStyle(.secondary)
        }
        Picker("Placement", selection: $widget.layer) {
            ForEach(WidgetLayer.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        Picker("Image scaling", selection: $widget.fit) {
            ForEach(ImageFit.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        LabeledContent("Rounded corners") {
            HStack {
                Slider(value: $widget.cornerRadius, in: 0...120)
                Button("Apple") { widget.cornerRadius = Widget.appleCornerRadius }
                    .help("Use the corner radius of Apple's widgets (28 points)")
            }
        }
        LabeledContent("Opacity") { Slider(value: $widget.opacity, in: 0.15...1) }
        Toggle("Shadow", isOn: $widget.shadow)
    }

    // MARK: Arrange

    @ViewBuilder private var arrangeControls: some View {
        HStack {
            Button("Bring to Front") { store.bringToFront([widget.id]) }
            Button("Send to Back") { store.sendToBack([widget.id]) }
            Spacer()
            Button("Center on Screen") {
                store.beginStep("Center on Screen")
                store.align([widget.id], .centerX)
                store.align([widget.id], .centerY)
                store.endStep()
            }
        }
        LabeledContent("Move to the screen's") {
            HStack(spacing: 4) {
                ForEach(AlignEdge.allCases) { edge in
                    Button { store.align([widget.id], edge) } label: { Image(systemName: edge.symbol) }
                        .help(edge.title)
                }
            }
        }
    }
}
