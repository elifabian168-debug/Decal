import Foundation

/// What Spotify says is playing. (Shared with the screen saver, which shows the same.)
struct Playback: Equatable, Codable {
    enum Kind: String, Codable { case track, episode, ad, unknown }

    var kind: Kind
    var id: String?
    var title: String
    /// Every artist (a podcast: its show), for finding lyrics.
    var artists: [String]
    var album: String
    var artworkURL: URL?
    var durationMs: Int
    var progressMs: Int
    var isPlaying: Bool
    /// When Spotify said so: progress counts on from here while playing.
    var fetchedAt: Date

    /// The artists as one line ("Artist One, Artist Two").
    var artist: String { artists.joined(separator: ", ") }
    var duration: TimeInterval { Double(durationMs) / 1000 }

    /// Where playback is at `date`, counting on from the last reading while it plays.
    func progress(at date: Date) -> TimeInterval {
        var ms = Double(progressMs)
        if isPlaying { ms += date.timeIntervalSince(fetchedAt) * 1000 }
        if durationMs > 0 { ms = min(ms, Double(durationMs)) }
        return max(0, ms) / 1000
    }

    /// The same item, `playing` or paused at `position` (seconds) as of `date`.
    func moved(to position: TimeInterval, playing: Bool, at date: Date = Date()) -> Playback {
        var copy = self
        let limit = durationMs > 0 ? duration : .greatestFiniteMagnitude
        copy.progressMs = Int((min(max(0, position), limit) * 1000).rounded())
        copy.isPlaying = playing
        copy.fetchedAt = date
        return copy
    }

    /// The same song or episode as `other`, wherever each has got to.
    func isSameItem(as other: Playback?) -> Bool {
        guard let other = other else { return false }
        return kind == other.kind && id == other.id && title == other.title && artists == other.artists
    }
}
