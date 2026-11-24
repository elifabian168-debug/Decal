import AppKit
import Combine

/// Reads what Decal writes for the screen saver: the song, its art and its lyrics. Looks once a second (the
/// file is small), and tells Decal every few seconds that the screen saver is showing, so Decal keeps
/// asking Spotify and writing.
final class SaverModel: ObservableObject {
    @Published private(set) var snapshot: NowPlayingSnapshot?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var palette = ArtPalette.fallback
    @Published private(set) var wash: NSImage?
    let folder: URL
    /// Replaceable, for the self-test.
    var now: () -> Date = { Date() }
    var announce: () -> Void = {
        DistributedNotificationCenter.default().postNotificationName(ScreenSaverLink.showingNotification, object: nil,
                                                                     userInfo: nil, deliverImmediately: true)
    }
    private(set) var isRunning = false
    /// Whether the screen saver can be seen. macOS doesn't always say when a screen saver ends (it hides the
    /// window and keeps the screen saver loaded), so this is checked every second; while it's false nothing
    /// is drawn, read, or said to Decal. Set by the view.
    var isOnScreen: () -> Bool = { true }
    /// True while the screen saver can't be seen: the screen shows nothing, and costs nothing.
    @Published private(set) var dormant = false
    private var timer: Timer?
    private var lastModified: Date?
    private var artworkFile: String?
    private var lastAnnounced = Date.distantPast

    init(folder: URL = ScreenSaverLink.saverFolder()) {
        self.folder = folder
    }

    deinit {
        timer?.invalidate()
    }

    /// The song to show at `date`, if Decal's news is fresh.
    func showing(at date: Date) -> Playback? { snapshot?.showing(at: date) }

    /// Synced lyrics for the song showing, if there are any.
    func syncedLyrics(for playback: Playback?) -> [LyricLine]? {
        guard playback?.kind == .track, case .synced(let lines)? = snapshot?.lyrics, !lines.isEmpty else { return nil }
        return lines
    }

    func start() {
        guard timer == nil else { return }
        isRunning = true
        tick()
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        isRunning = false
    }

    func tick() {
        guard isRunning else { return }
        let showing = isOnScreen()
        if dormant == showing { dormant = !showing }
        guard showing else { return }
        if now().timeIntervalSince(lastAnnounced) >= ScreenSaverLink.heartbeat - 0.5 {
            lastAnnounced = now()
            announce()
        }
        reload()
    }

    /// Reads the snapshot again if Decal has written it since.
    func reload() {
        let file = folder.appendingPathComponent(NowPlayingSnapshot.fileName)
        let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        guard modified != lastModified else { return }
        lastModified = modified
        let fresh = (try? Data(contentsOf: file)).flatMap(NowPlayingSnapshot.decode)
        if fresh != snapshot { snapshot = fresh }
        loadArtwork(fresh?.artworkFile)
    }

    private func loadArtwork(_ name: String?) {
        guard name != artworkFile else { return }
        // Only a plain file name, in this folder.
        guard let name = name, !name.contains("/"), !name.hasPrefix("."),
              let image = NSImage(contentsOf: folder.appendingPathComponent(name)), image.isValid else {
            artworkFile = nil // tried again with the next snapshot
            artwork = nil
            wash = nil
            palette = .fallback
            return
        }
        artworkFile = name
        artwork = image
        wash = ArtPalette.wash(image)
        palette = ArtPalette.from(image)
    }
}
