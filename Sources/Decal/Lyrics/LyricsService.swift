import CryptoKit
import Foundation

/// Finds lyrics on LRCLIB (lrclib.net, free, no account): first an exact match by title, artist, album
/// and length, then a search. Found lyrics are kept on disk, so a song is looked up once.
actor LyricsService {
    static let base = URL(string: "https://lrclib.net")!

    private let transport: HTTPTransport
    private let cacheFolder: URL?
    private var memory: [String: Lyrics] = [:]

    init(transport: HTTPTransport, cacheFolder: URL?) {
        self.transport = transport
        self.cacheFolder = cacheFolder
    }

    /// Lyrics for a song, by any stable `key` (Spotify's track id). Never fails: trouble reaching LRCLIB
    /// counts as "not available" for now, and isn't remembered, so the song is tried again next time.
    func lyrics(key: String, title: String, artists: [String], album: String, duration: TimeInterval) async -> Lyrics {
        if let known = memory[key] { return known }
        if let saved = loadSaved(key) {
            memory[key] = saved
            return saved
        }
        let (found, settled) = await fetch(title: title, artists: artists, album: album, duration: duration)
        if settled {
            memory[key] = found
            if found != .notFound { save(found, key) }
        }
        return found
    }

    // MARK: LRCLIB

    private enum Reply {
        case json(Any)
        case missing
        case trouble
    }

    /// The lyrics, and whether that answer is settled (rather than a passing problem).
    private func fetch(title: String, artists: [String], album: String, duration: TimeInterval) async -> (Lyrics, Bool) {
        let artist = artists.joined(separator: ", ")
        var items = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        if !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        if duration >= 1 { items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        switch await get("api/get", items) {
        case .json(let value):
            let lyrics = Self.lyrics(from: value as? [String: Any] ?? [:])
            if lyrics != .notFound { return (lyrics, true) }
        case .missing:
            break
        case .trouble:
            return (.notFound, false)
        }
        // Not matched exactly (often a "feat." or "- Remastered" in the title, or several artists):
        // search with a plainer title and the main artist, and take a result of the same length.
        let search = [URLQueryItem(name: "track_name", value: Self.plainTitle(title)),
                      URLQueryItem(name: "artist_name", value: artists.first ?? artist)]
        switch await get("api/search", search) {
        case .json(let value):
            let results = value as? [[String: Any]] ?? []
            let near = results.filter { result in
                guard duration >= 1 else { return true }
                let length = (result["duration"] as? NSNumber)?.doubleValue ?? -100
                return abs(length - duration) <= 2
            }
            for wanted in [true, false] { // timed lyrics first, then plain ones
                for result in near {
                    let lyrics = Self.lyrics(from: result)
                    if case .synced = lyrics, wanted { return (lyrics, true) }
                    if case .plain = lyrics, !wanted { return (lyrics, true) }
                }
            }
            if near.contains(where: { $0["instrumental"] as? Bool == true }) { return (.instrumental, true) }
            return (.notFound, true)
        case .missing:
            return (.notFound, true)
        case .trouble:
            return (.notFound, false)
        }
    }

    private func get(_ path: String, _ items: [URLQueryItem]) async -> Reply {
        var components = URLComponents(url: Self.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = items
        guard let url = components.url else { return .trouble }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(DecalInfo.userAgent, forHTTPHeaderField: "User-Agent")
        guard let reply = try? await transport.send(request) else { return .trouble }
        switch reply.1.statusCode {
        case 200:
            guard let value = try? JSONSerialization.jsonObject(with: reply.0) else { return .trouble }
            return .json(value)
        case 404:
            return .missing
        default:
            return .trouble // busy (429) or a server problem: try again another time
        }
    }

    static func lyrics(from result: [String: Any]) -> Lyrics {
        if let synced = result["syncedLyrics"] as? String {
            let lines = LRC.parse(synced)
            if lines.contains(where: { !$0.text.isEmpty }) { return .synced(lines) }
        }
        if let plain = result["plainLyrics"] as? String {
            let lines = plain.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            if lines.contains(where: { !$0.isEmpty }) { return .plain(lines) }
        }
        if result["instrumental"] as? Bool == true { return .instrumental }
        return .notFound
    }

    /// "Song (feat. Someone) - Remastered 2011" → "Song".
    static func plainTitle(_ title: String) -> String {
        var plain = title
        if let dash = plain.range(of: " - ") { plain = String(plain[..<dash.lowerBound]) }
        for marker in [" (feat.", " (with ", " (ft.", " [feat."] {
            if let range = plain.range(of: marker, options: .caseInsensitive) { plain = String(plain[..<range.lowerBound]) }
        }
        let trimmed = plain.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? title : trimmed
    }

    // MARK: Kept on disk

    private struct Saved: Codable {
        var times: [Double]?
        var lines: [String]
        var instrumental = false
        /// Word timings, for the lines that had them.
        var words: [[LyricWord]?]?
    }

    private func file(for key: String) -> URL? {
        guard let folder = cacheFolder else { return nil }
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".json")
    }

    private func loadSaved(_ key: String) -> Lyrics? {
        guard let url = file(for: key), let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        if saved.instrumental { return .instrumental }
        if let times = saved.times, times.count == saved.lines.count {
            let words = saved.words?.count == times.count ? saved.words! : Array(repeating: nil, count: times.count)
            return .synced(times.indices.map { LyricLine(time: times[$0], text: saved.lines[$0], words: words[$0]) })
        }
        return .plain(saved.lines)
    }

    private func save(_ lyrics: Lyrics, _ key: String) {
        guard let url = file(for: key) else { return }
        let saved: Saved
        switch lyrics {
        case .synced(let lines):
            saved = Saved(times: lines.map { $0.time }, lines: lines.map { $0.text },
                          words: lines.contains { $0.words != nil } ? lines.map { $0.words } : nil)
        case .plain(let lines): saved = Saved(times: nil, lines: lines)
        case .instrumental: saved = Saved(times: nil, lines: [], instrumental: true)
        case .notFound: return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: url, options: .atomic) }
    }
}
