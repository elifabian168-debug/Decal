import AppKit
import Combine
import CryptoKit

/// Keeps the screen saver's copy of what's playing current while the screen saver shows: `now-playing.json`
/// and the album art, in Decal's ScreenSaver folder. Nothing is written while it isn't showing.
final class SaverFeed {
    let folder: URL
    private let center: NowPlayingCenter
    private var subscription: AnyCancellable?
    private var listening = false
    private var writeQueued = false
    /// How many times the snapshot was written (for the self-test).
    private(set) var writes = 0

    init(center: NowPlayingCenter, folder: URL) {
        self.center = center
        self.folder = folder
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    /// Starts listening for the screen saver.
    func start() {
        guard !listening else { return }
        listening = true
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(heard), name: ScreenSaverLink.showingNotification,
                                                            object: nil, suspensionBehavior: .deliverImmediately)
        subscription = center.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.writeSoon() }
        center.onPollFinished = { [weak self] in self?.writeSoon() }
    }

    @objc private func heard(_ notification: Notification) { screenSaverIsShowing() }

    /// The screen saver says it's showing.
    func screenSaverIsShowing() {
        let already = center.saverWatching
        center.screenSaverIsShowing()
        if !already { write() } // what's known now, at once; fresher news follows from Spotify
    }

    private func writeSoon() {
        guard center.saverWatching, !writeQueued else { return }
        writeQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.writeQueued = false
            self?.write()
        }
    }

    func write() {
        guard center.saverWatching else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let state: NowPlayingSnapshot.State
        switch center.status {
        case .playing: state = .playing
        case .offline: state = .offline
        case .nothingPlaying: state = .nothing
        default: state = .notConnected
        }
        var lyrics: Lyrics?
        if case .ready(let found) = center.lyrics { lyrics = found }
        let snapshot = NowPlayingSnapshot(writtenAt: Date(), state: state, playback: center.playback,
                                          artworkFile: writeArtwork(), lyrics: lyrics)
        guard let data = try? snapshot.encoded() else { return }
        try? data.write(to: folder.appendingPathComponent(NowPlayingSnapshot.fileName), options: .atomic)
        writes += 1
    }

    /// The album art as a file beside the snapshot (written once per picture); other pictures are removed.
    private func writeArtwork() -> String? {
        guard let image = center.artwork, let source = center.playback?.artworkURL else {
            removeArtwork(except: nil)
            return nil
        }
        let digest = SHA256.hash(data: Data(source.absoluteString.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let name = "art-\(digest).jpg"
        let url = folder.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let data = NSBitmapImageRep(cgImage: picture).representation(using: .jpeg, properties: [.compressionFactor: 0.9])
            else { return nil }
            try? data.write(to: url, options: .atomic)
        }
        removeArtwork(except: name)
        return name
    }

    private func removeArtwork(except keep: String?) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("art-") && name.hasSuffix(".jpg") && name != keep {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}

/// Puts Decal's screen saver where macOS looks for screen savers (~/Library/Screen Savers), from the copy
/// inside Decal.
enum ScreenSaverInstaller {
    static let bundleName = "Decal Now Playing.saver"
    /// Replaceable, for the self-test.
    static var folder = ScreenSaverLink.realHome().appendingPathComponent("Library/Screen Savers", isDirectory: true)
    static var bundled: URL? = Bundle.main.resourceURL?.appendingPathComponent(bundleName, isDirectory: true)
    static var installed: URL { folder.appendingPathComponent(bundleName, isDirectory: true) }

    enum State: Equatable {
        /// This copy of Decal has no screen saver inside (a self-test build).
        case unavailable
        case notInstalled
        case installed
        /// An older version is installed.
        case outdated
    }

    static func state() -> State {
        guard let bundled = bundled, FileManager.default.fileExists(atPath: bundled.path) else { return .unavailable }
        guard FileManager.default.fileExists(atPath: installed.path) else { return .notInstalled }
        return version(of: installed) == version(of: bundled) ? .installed : .outdated
    }

    static func version(of bundle: URL) -> String? {
        let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        return info?["CFBundleVersion"] as? String
    }

    /// Copies the screen saver in, replacing an older one.
    static func install() throws {
        guard let bundled = bundled, FileManager.default.fileExists(atPath: bundled.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try remove()
        try FileManager.default.copyItem(at: bundled, to: installed)
    }

    /// Removes the installed screen saver (only ever the one bundle Decal puts there).
    static func remove() throws {
        guard installed.lastPathComponent == bundleName, FileManager.default.fileExists(atPath: installed.path) else { return }
        try FileManager.default.removeItem(at: installed)
    }

    /// At launch: brings an installed screen saver up to this version of Decal.
    static func updateIfOutdated() {
        if state() == .outdated { try? install() }
    }

    /// Opens System Settings where screen savers are chosen: the Wallpaper page (its Screen Saver… button) on
    /// macOS 26, which folded the Screen Saver page into it; the Screen Saver page before that.
    static func openSettings() {
        let page: String
        if #available(macOS 26, *) {
            page = "com.apple.Wallpaper-Settings.extension"
        } else {
            page = "com.apple.ScreenSaver-Settings.extension"
        }
        if let address = URL(string: "x-apple.systempreferences:" + page) { NSWorkspace.shared.open(address) }
    }

    /// Where to choose it, in words.
    static var whereToChoose: String {
        if #available(macOS 26, *) { return "System Settings › Wallpaper › Screen Saver… (under Other)" }
        return "System Settings › Screen Saver (under Other)"
    }
}
