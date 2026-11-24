import Foundation

/// A song's lyrics, as found. (Shared with the screen saver.)
enum Lyrics: Equatable, Codable {
    case synced([LyricLine])
    /// Words without timings: shown, but not followed along.
    case plain([String])
    case instrumental
    case notFound
}

/// One line of time-synced lyrics.
struct LyricLine: Equatable, Codable {
    /// Seconds from the start of the song.
    var time: TimeInterval
    /// Empty for a gap in the singing.
    var text: String
    /// When the lyrics time each word (or syllable) too ("enhanced" LRC): the pieces of the line in order,
    /// each with its start. Nil for the usual line-by-line lyrics.
    var words: [LyricWord]?

    init(time: TimeInterval, text: String, words: [LyricWord]? = nil) {
        self.time = time
        self.text = text
        self.words = words
    }
}

/// A timed piece of a line: a word, or part of one.
struct LyricWord: Equatable, Codable {
    var time: TimeInterval
    /// The piece as written, with the space after it if there is one (so "Hel" and "lo " make "Hello").
    var text: String
}

/// Reads LRC, the time-synced lyrics format: lines such as "[01:02.50]Words", with any number of
/// timestamps, an optional "[offset:+250]" (milliseconds), metadata tags, and word timings ("<01:03.10>").
enum LRC {
    static func parse(_ text: String) -> [LyricLine] {
        var offset: TimeInterval = 0
        var lines: [LyricLine] = []
        for raw in text.components(separatedBy: .newlines) {
            var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
            var times: [TimeInterval] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let time = timestamp(tag) {
                    times.append(time)
                } else if tag.lowercased().hasPrefix("offset:") {
                    offset = (Double(tag.dropFirst("offset:".count).trimmingCharacters(in: .whitespaces)) ?? 0) / 1000
                }
                rest = rest[rest.index(after: close)...]
            }
            guard let first = times.first else { continue }
            let (words, pieces) = wordTimes(String(rest), lineStart: first)
            for time in times {
                // A line sung more than once keeps its word timings, moved along with it.
                let shifted = pieces.map { $0.map { LyricWord(time: $0.time - first + time, text: $0.text) } }
                lines.append(LyricLine(time: time, text: words, words: shifted))
            }
        }
        // A positive offset makes the lyrics come sooner.
        return lines.map { line in
            LyricLine(time: max(0, line.time - offset), text: line.text,
                      words: line.words?.map { LyricWord(time: max(0, $0.time - offset), text: $0.text) })
        }
        .enumerated().sorted { $0.element.time != $1.element.time ? $0.element.time < $1.element.time : $0.offset < $1.offset }
        .map { $0.element }
    }

    /// "01:02.50", "01:02.500", "01:02" or the old "01:02:50" (hundredths) → seconds; nil for anything else.
    static func timestamp(_ tag: Substring) -> TimeInterval? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isNumber || $0 == "." } }),
              let minutes = Double(parts[0]), let seconds = Double(parts[1]) else { return nil }
        guard parts.count == 3 else { return minutes * 60 + seconds }
        guard let fraction = Double(parts[2]) else { return nil }
        return minutes * 60 + seconds + fraction / pow(10, Double(parts[2].count))
    }

    private static let wordTag = try! NSRegularExpression(pattern: #"<(\d+:\d+(?:[.:]\d+)?)>"#)

    /// The line's words without their timing tags, and (when it had tags) its timed pieces.
    private static func wordTimes(_ text: String, lineStart: TimeInterval) -> (String, [LyricWord]?) {
        let whole = NSRange(text.startIndex..., in: text)
        let tags = wordTag.matches(in: text, range: whole)
        let plain = wordTag.stringByReplacingMatches(in: text, range: whole, withTemplate: "")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !tags.isEmpty else { return (plain, nil) }
        var pieces: [LyricWord] = []
        func add(_ range: Range<String.Index>, at time: TimeInterval) {
            let piece = String(text[range])
            guard !piece.trimmingCharacters(in: .whitespaces).isEmpty else {
                // A bare space between two tags belongs to the piece before it.
                if !piece.isEmpty, let last = pieces.indices.last, !pieces[last].text.hasSuffix(" ") { pieces[last].text += " " }
                return
            }
            let lead = piece.prefix { $0 == " " }
            if !lead.isEmpty, let last = pieces.indices.last, !pieces[last].text.hasSuffix(" ") { pieces[last].text += " " }
            var trimmed = String(piece.drop { $0 == " " })
            if trimmed.hasSuffix(" ") { trimmed = trimmed.trimmingCharacters(in: .whitespaces) + " " }
            pieces.append(LyricWord(time: time, text: trimmed))
        }
        var cursor = text.startIndex
        var time = lineStart
        for tag in tags {
            guard let range = Range(tag.range, in: text), let stamp = Range(tag.range(at: 1), in: text) else { continue }
            if cursor < range.lowerBound { add(cursor..<range.lowerBound, at: time) }
            time = timestamp(text[stamp]) ?? time
            cursor = range.upperBound
        }
        if cursor < text.endIndex { add(cursor..<text.endIndex, at: time) }
        if let last = pieces.indices.last { pieces[last].text = pieces[last].text.trimmingCharacters(in: .whitespaces) }
        return (plain, pieces.isEmpty ? nil : pieces)
    }

    /// The line being sung at `time`: the last one that has started. Nil before the first.
    static func currentIndex(in lines: [LyricLine], at time: TimeInterval) -> Int? {
        currentIndex(starts: lines.map { $0.time }, at: time)
    }

    /// The same, for any list of start times in order.
    static func currentIndex(starts: [TimeInterval], at time: TimeInterval) -> Int? {
        guard let first = starts.first, time >= first else { return nil }
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= time { low = middle } else { high = middle - 1 }
        }
        return low
    }
}
