import Foundation

/// What Decal tells its screen saver: the song, where it has got to, and the lyrics. While the screen saver
/// shows, Decal writes this file (and the album art beside it) after each update from Spotify; the screen
/// saver reads it. (The screen saver may read any file on the Mac, but can't sign in to Spotify itself.)
struct NowPlayingSnapshot: Codable, Equatable {
    static let fileName = "now-playing.json"
    /// Written longer ago than this, Decal has stopped writing (it quit, say), and nothing is shown.
    static let freshFor: TimeInterval = 75

    enum State: String, Codable {
        /// `playback` holds the song, playing or paused.
        case playing
        case nothing
        /// Spotify isn't set up or signed in.
        case notConnected
        /// Spotify can't be reached; `playback` may hold the last song.
        case offline
    }

    var version = 1
    var writtenAt: Date
    var state: State
    var playback: Playback?
    /// The album art's file, in the same folder.
    var artworkFile: String?
    /// Nil while there are none (yet).
    var lyrics: Lyrics?

    func isFresh(at date: Date = Date()) -> Bool {
        let age = date.timeIntervalSince(writtenAt)
        return age > -30 && age < Self.freshFor
    }

    /// The song to show, if there is one and the snapshot is fresh.
    func showing(at date: Date = Date()) -> Playback? {
        guard isFresh(at: date), state == .playing || state == .offline else { return nil }
        return playback
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) -> NowPlayingSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(NowPlayingSnapshot.self, from: data)
    }
}

/// How Decal and its screen saver find each other.
enum ScreenSaverLink {
    /// The screen saver posts this every few seconds while it shows, so Decal keeps the snapshot current.
    static var showingNotification: Notification.Name {
        Notification.Name("dev.decal.Decal.screenSaverShowing" + (tag.map { "." + $0 } ?? ""))
    }
    static let heartbeat: TimeInterval = 5
    /// How long Decal keeps writing after the last word from the screen saver.
    static let watchFor: TimeInterval = 15

    /// Set by the self-test, so its stand-in screen saver and the real Decal never hear each other.
    static var tag: String? {
        let value = ProcessInfo.processInfo.environment["DECAL_SAVER_TAG"] ?? ""
        return value.isEmpty ? nil : value
    }

    /// Where the screen saver looks: Decal's folder in the user's real home. (Inside the screen saver's
    /// sandbox the home folder is a stand-in, so it's looked up rather than asked for.)
    static func saverFolder() -> URL {
        if let override = ProcessInfo.processInfo.environment["DECAL_SAVER_FOLDER"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return realHome()
            .appendingPathComponent("Library/Application Support/Decal/ScreenSaver", isDirectory: true)
    }

    static func realHome() -> URL {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        // A sandboxed home looks like /Users/name/Library/Containers/<id>/Data.
        let home = NSHomeDirectory()
        if let range = home.range(of: "/Library/Containers/") {
            return URL(fileURLWithPath: String(home[..<range.lowerBound]), isDirectory: true)
        }
        return URL(fileURLWithPath: home, isDirectory: true)
    }
}
