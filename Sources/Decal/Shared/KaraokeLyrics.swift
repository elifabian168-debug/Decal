import SwiftUI

/// A lyric line split into the pieces that light up one after another as it is sung.
struct KaraokeLine: Equatable {
    struct Piece: Equatable {
        var text: String
        var start: TimeInterval
        var end: TimeInterval
    }

    /// A word: its pieces (one, or several syllables) stay together on one row.
    struct Word: Equatable {
        var pieces: [Piece]
        /// Whether a space follows (not between the characters of Chinese or Japanese).
        var spaced: Bool
    }

    var start: TimeInterval
    var words: [Word]
    /// A pause in the singing, shown as three dots that fill up until the next line.
    var isGap: Bool

    /// How far `piece` has lit up at `time`, from 0 to 1.
    func fill(_ piece: Piece, at time: TimeInterval) -> Double {
        let length = piece.end - piece.start
        guard length > 0 else { return time >= piece.start ? 1 : 0 }
        return min(max((time - piece.start) / length, 0), 1)
    }
}

enum Karaoke {
    /// Lyrics ready to light up word by word. Lines without word timings of their own get them estimated:
    /// the time until the next line (less, before a long pause) shared out by the length of each word.
    static func lines(_ lyrics: [LyricLine], songLength: TimeInterval) -> [KaraokeLine] {
        var source = lyrics
        // A long intro gets the waiting dots too.
        if let first = source.first, first.time >= 4 { source.insert(LyricLine(time: 0, text: ""), at: 0) }
        return source.indices.map { index in
            line(source[index], next: index + 1 < source.count ? source[index + 1].time : nil, songLength: songLength)
        }
    }

    static func line(_ line: LyricLine, next: TimeInterval?, songLength: TimeInterval) -> KaraokeLine {
        let start = line.time
        let limit = next ?? (songLength > start ? min(songLength, start + 8) : start + 6)
        let available = max(0.3, limit - start)
        let text = line.text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            let span = max(0.3, available - 0.25)
            let dots = (0..<3).map { i in
                KaraokeLine.Word(pieces: [KaraokeLine.Piece(text: "•", start: start + span * Double(i) / 3,
                                                             end: start + span * Double(i + 1) / 3)], spaced: true)
            }
            return KaraokeLine(start: start, words: dots, isGap: true)
        }
        if let timed = line.words, !timed.isEmpty {
            return KaraokeLine(start: start, words: timedWords(timed, limit: limit), isGap: false)
        }
        return KaraokeLine(start: start, words: estimatedWords(text, start: start, available: available), isGap: false)
    }

    private static func timedWords(_ timed: [LyricWord], limit: TimeInterval) -> [KaraokeLine.Word] {
        var words: [KaraokeLine.Word] = []
        var pieces: [KaraokeLine.Piece] = []
        for (index, piece) in timed.enumerated() {
            let following = index + 1 < timed.count ? timed[index + 1].time : nil
            let guess = piece.time + Double(max(1, piece.text.count)) * 0.09 + 0.25
            let end = max(piece.time, min(following ?? guess, max(piece.time + 0.05, limit)))
            let text = piece.text.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { pieces.append(KaraokeLine.Piece(text: text, start: piece.time, end: end)) }
            if (piece.text.hasSuffix(" ") || index == timed.count - 1) && !pieces.isEmpty {
                words.append(KaraokeLine.Word(pieces: pieces, spaced: true))
                pieces = []
            }
        }
        return words
    }

    private static func estimatedWords(_ text: String, start: TimeInterval, available: TimeInterval) -> [KaraokeLine.Word] {
        var tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var spaced = true
        // Writing without spaces between words (Chinese, Japanese) lights up a character at a time.
        if tokens.count == 1, tokens[0].count > 1, tokens[0].unicodeScalars.contains(where: isCJK) {
            tokens = tokens[0].map(String.init)
            spaced = false
        }
        let weights = tokens.map { Double($0.filter { $0.isLetter || $0.isNumber }.count) + 1.5 }
        let total = max(weights.reduce(0, +), 0.001)
        // Most lines are sung in about the time before the next; a long pause afterward isn't singing.
        let singing = max(min(available, 0.4), min(available * 0.92, Double(tokens.count) * 0.55 + 0.9))
        var words: [KaraokeLine.Word] = []
        var clock = start
        for index in tokens.indices {
            let length = singing * weights[index] / total
            words.append(KaraokeLine.Word(pieces: [KaraokeLine.Piece(text: tokens[index], start: clock, end: clock + length)],
                                          spaced: spaced))
            clock += length
        }
        return words
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F: return true
        default: return false
        }
    }
}

/// Time-synced lyrics that follow the music: the line being sung lights up word by word, and the lines
/// glide up into place.
struct SyncedLyricsView: View {
    /// Lines light up this much ahead of the music, so they start with the singing rather than after it.
    static let lead: TimeInterval = 0.2

    let playback: Playback
    var fontSize: CGFloat
    /// Where the line being sung sits, as a fraction of the height from the top.
    var anchor: CGFloat
    /// When set, clicking a line jumps there (gets the line's start, in seconds).
    var onSelect: ((TimeInterval) -> Void)?
    private let lines: [KaraokeLine]
    private let starts: [TimeInterval]
    private let identity: Int

    init(lines source: [LyricLine], playback: Playback, fontSize: CGFloat = 32, anchor: CGFloat = 0.4,
         onSelect: ((TimeInterval) -> Void)? = nil) {
        self.playback = playback
        self.fontSize = fontSize
        self.anchor = anchor
        self.onSelect = onSelect
        let made = Karaoke.lines(source, songLength: playback.duration)
        let firstStarts = made.map { $0.start }
        lines = made
        starts = firstStarts
        _clock = StateObject(wrappedValue: LineClock(starts: firstStarts, playback: playback))
        var hasher = Hasher()
        for line in source { hasher.combine(line.time); hasher.combine(line.text) }
        hasher.combine(playback.durationMs)
        identity = hasher.finalize()
    }

    /// The line being sung at `time` (nil before the first).
    func currentLine(at time: TimeInterval) -> Int? { LRC.currentIndex(starts: starts, at: time + Self.lead) }

    var body: some View {
        LyricsStack(lines: lines, identity: identity, current: clock.current,
                    playback: playback, fontSize: fontSize, anchor: anchor, onSelect: onSelect)
            .equatable()
            .onAppear { clock.follow(starts: starts, playback: playback) }
            .onChange(of: playback) { now in clock.follow(starts: starts, playback: now) }
    }

    @StateObject private var clock: LineClock
}

/// Knows which line is being sung, and moves on exactly when the next line starts (a timer for that
/// moment, set again whenever the song is paused, played or moved), so nothing runs in between.
private final class LineClock: ObservableObject {
    @Published private(set) var current: Int?
    private var starts: [TimeInterval]
    private var playback: Playback
    private var timer: Timer?

    init(starts: [TimeInterval], playback: Playback) {
        self.starts = starts
        self.playback = playback
        current = LRC.currentIndex(starts: starts, at: playback.progress(at: Date()) + SyncedLyricsView.lead)
    }

    deinit { timer?.invalidate() }

    func follow(starts: [TimeInterval], playback: Playback) {
        self.starts = starts
        self.playback = playback
        update()
    }

    private func update() {
        timer?.invalidate()
        timer = nil
        let progress = playback.progress(at: Date()) + SyncedLyricsView.lead
        let line = LRC.currentIndex(starts: starts, at: progress)
        if line != current { current = line }
        guard playback.isPlaying, let next = starts.first(where: { $0 > progress }) else { return }
        let wait = Timer(timeInterval: max(0.01, next - progress + 0.01), repeats: false) { [weak self] _ in self?.update() }
        RunLoop.main.add(wait, forMode: .common)
        timer = wait
    }
}

private struct LyricsStack: View, Equatable {
    let lines: [KaraokeLine]
    let identity: Int
    let current: Int?
    let playback: Playback
    let fontSize: CGFloat
    let anchor: CGFloat
    let onSelect: ((TimeInterval) -> Void)?

    static func == (a: LyricsStack, b: LyricsStack) -> Bool {
        a.identity == b.identity && a.current == b.current && a.playback == b.playback && a.fontSize == b.fontSize
            && a.anchor == b.anchor && (a.onSelect == nil) == (b.onSelect == nil)
    }

    /// One even glide to the next line: quick to start, settling gently (like Spotify's lyrics).
    static let glide = Animation.timingCurve(0.33, 1, 0.68, 1, duration: 0.6)

    var body: some View {
        LyricsLayout(current: current, anchor: anchor, spacing: fontSize * 0.7) {
            ForEach(lines.indices, id: \.self) { index in
                let place = current.map { index - $0 } ?? index + 1 // negative: already sung
                LyricLineView(line: lines[index], isCurrent: place == 0, playback: playback, fontSize: fontSize)
                    // Sung lines stay a little brighter than the ones to come; far-off lines aren't drawn.
                    .opacity(place == 0 ? 1 : abs(place) > 10 ? 0 : place < 0 ? 0.55 : 0.32)
                    .scaleEffect(place == 0 ? 1 : 0.97, anchor: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect?(lines[index].start) }
                    .allowsHitTesting(onSelect != nil)
            }
        }
        .animation(Self.glide, value: current)
    }
}

/// Redraws only while a line's words are lighting up: a few dozen times a second until the last word is
/// lit, then not at all (the rest of the line, a pause, and a paused song cost nothing).
struct KaraokeSchedule: TimelineSchedule {
    var until: Date
    var interval: TimeInterval

    func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var next = start
        let step = mode == .lowFrequency ? max(interval, 1) : interval
        return AnyIterator {
            guard next <= until else { return nil }
            defer { next = next.addingTimeInterval(step) }
            return next
        }
    }
}

/// One line. The line being sung redraws while its words light up; the others stay still. It's the same
/// view either way, so nothing flickers as the lines change.
private struct LyricLineView: View {
    let line: KaraokeLine
    let isCurrent: Bool
    let playback: Playback
    let fontSize: CGFloat

    /// Until when the line needs redrawing: when its last word (or a pause's last dot) is fully lit.
    private var schedule: KaraokeSchedule {
        let now = Date()
        guard isCurrent, playback.isPlaying, let last = line.words.last?.pieces.last else {
            return KaraokeSchedule(until: now, interval: 1)
        }
        let remaining = last.end - (playback.progress(at: now) + SyncedLyricsView.lead)
        // The dots of a pause fill slowly: a dozen frames a second is plenty for them.
        let interval = line.isGap ? 1.0 / 12 : PowerState.lyricsFrameInterval
        return KaraokeSchedule(until: now.addingTimeInterval(max(0, remaining) + 0.1), interval: interval)
    }

    var body: some View {
        TimelineView(schedule) { context in
            words(at: isCurrent ? playback.progress(at: context.date) + SyncedLyricsView.lead : nil)
        }
    }

    /// `time` nil: every word lit (other lines are dimmed as a whole instead).
    private func words(at time: TimeInterval?) -> some View {
        WordFlow(spacing: fontSize * 0.27, rowSpacing: fontSize * 0.14) {
            ForEach(line.words.indices, id: \.self) { w in
                HStack(spacing: 0) {
                    ForEach(line.words[w].pieces.indices, id: \.self) { p in
                        let piece = line.words[w].pieces[p]
                        LitPiece(text: piece.text, fill: time.map { line.fill(piece, at: $0) } ?? 1,
                                 fontSize: fontSize, isDot: line.isGap)
                    }
                }
                .layoutValue(key: SpaceAfter.self, value: line.words[w].spaced)
            }
        }
    }
}

/// A word (or syllable) that fills with light from left to right as it's sung, with a soft edge.
private struct LitPiece: View {
    let text: String
    let fill: Double
    let fontSize: CGFloat
    let isDot: Bool

    static let unlit = Color.white.opacity(0.32)

    var body: some View {
        if isDot {
            Circle().fill(Color.white)
                .frame(width: fontSize * 0.28, height: fontSize * 0.28)
                .opacity(0.32 + 0.68 * fill)
                .scaleEffect(0.8 + 0.3 * fill)
                .frame(width: fontSize * 0.36, height: fontSize * 1.2)
        } else {
            let font = Font.system(size: fontSize, weight: .bold)
            Text(text).font(font).foregroundStyle(Self.unlit)
                .overlay(alignment: .leading) {
                    Text(text).font(font).foregroundStyle(Color.white)
                        .mask(LinearGradient(stops: Self.stops(fill), startPoint: .leading, endPoint: .trailing))
                }
                .fixedSize()
        }
    }

    /// Lit up to `fill`, with a soft edge.
    static func stops(_ fill: Double) -> [Gradient.Stop] {
        let soft = 0.22
        let edge = fill * (1 + soft)
        let solid = CGFloat(min(max(edge - soft, 0), 1)), fade = CGFloat(min(max(edge, 0), 1))
        return [Gradient.Stop(color: .white, location: 0), Gradient.Stop(color: .white, location: solid),
                Gradient.Stop(color: .clear, location: max(solid, fade))]
    }
}

private struct SpaceAfter: LayoutValueKey {
    static let defaultValue = true
}

/// Words left to right, wrapping onto new rows as wide as given.
private struct WordFlow: SwiftUI.Layout {
    var spacing: CGFloat
    var rowSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for (index, origin) in rows.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                                  anchor: .topLeading, proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width
            widest = max(widest, x)
            rowHeight = max(rowHeight, size.height)
            if subview[SpaceAfter.self] { x += spacing }
        }
        return (origins, widest, y + rowHeight)
    }
}

/// The lines one under another, moved so the line being sung sits at `anchor` (a fraction of the height).
/// Changing `current` inside an animation glides them there.
private struct LyricsLayout: SwiftUI.Layout {
    var current: Int?
    var anchor: CGFloat
    var spacing: CGFloat

    struct Cache {
        var width: CGFloat = -1
        var sizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        CGSize(width: proposal.width ?? 480, height: proposal.height ?? 640)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if cache.width != bounds.width || cache.sizes.count != subviews.count {
            cache.sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)) }
            cache.width = bounds.width
        }
        var tops: [CGFloat] = []
        var y: CGFloat = 0
        for size in cache.sizes {
            tops.append(y)
            y += size.height + spacing
        }
        let focus: CGFloat
        if let line = current, line < tops.count {
            focus = tops[line] + cache.sizes[line].height / 2
        } else {
            focus = -spacing * 1.5 // before the first line: it waits just below the middle
        }
        let shift = bounds.minY + bounds.height * anchor - focus
        for index in subviews.indices {
            subviews[index].place(at: CGPoint(x: bounds.minX, y: tops[index] + shift), anchor: .topLeading,
                                  proposal: ProposedViewSize(width: bounds.width, height: cache.sizes[index].height))
        }
    }
}
