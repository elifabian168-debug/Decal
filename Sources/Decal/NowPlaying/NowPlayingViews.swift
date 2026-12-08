import SwiftUI

/// What the pointer is doing to a widget's player. The widget's window takes the clicks (see WidgetView)
/// and sets this, so the player can show a pressed button or a bar being dragged.
final class TileInteraction: ObservableObject {
    @Published var pressed: PlayerButton?
    /// Where a drag along the progress bar has got to (0...1).
    @Published var scrub: Double?
    /// Whether the widget can be seen (not covered, nor on a sleeping screen); nothing moves while it can't.
    @Published var visible = true
}

/// Fades between songs: whatever is keyed by `key` cross-fades when the key changes.
private struct CrossFade<Content: View>: View {
    let key: AnyHashable
    var duration: Double = 0.45
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            content()
                .id(key)
                .transition(.opacity)
        }
        .animation(.easeInOut(duration: duration), value: key)
    }
}

/// The compact player on a Now Playing widget: big album art, the song (with a heart, for Liked Songs), a progress
/// bar, and back, play/pause and next buttons. While not connected it asks to connect Spotify instead.
struct NowPlayingTile: View {
    @ObservedObject var center: NowPlayingCenter
    @ObservedObject var interaction: TileInteraction
    /// White text (on glass or a dark tile) or the system's text color.
    var lightText: Bool
    /// A picture-only widget has no tile of its own, so the player brings a dark one.
    var ownBackground: Bool
    var cornerRadius: CGFloat

    /// Space between the player's own background and its contents.
    static func innerPadding(ownBackground: Bool) -> CGFloat { ownBackground ? 12 : 0 }

    /// Where everything sits in the player's contents (from the top left, as SwiftUI counts). The widget's
    /// window uses the same layout to tell which button a click lands on.
    struct Layout: Equatable {
        var wide: Bool
        var art: CGRect
        var text: CGRect
        var titleLines: Int
        var showsArtist: Bool
        /// The progress bar, with the times under it when `times`; nil when there's no room (or no length).
        var progress: CGRect?
        var times: Bool
        /// The row of buttons, and the heart at the end of the song's name (for a song that can be liked).
        var buttons: [PlayerButton: CGRect]

        /// The height of the bar's row, which takes clicks (the bar itself is thinner, in its middle).
        static let barArea: CGFloat = 10
        static let timesHeight: CGFloat = 16

        init(size: CGSize, hasLength: Bool, likeable: Bool) {
            let w = size.width, h = size.height
            wide = w >= h * 1.35
            buttons = [:]
            func row(_ left: CGFloat, _ width: CGFloat, top: CGFloat, height: CGFloat) -> [PlayerButton: CGRect] {
                let span = min(width, height * 5.2)
                let start = left + (width - span) / 2
                var rects: [PlayerButton: CGRect] = [:]
                for (index, button) in PlayerButton.transport.enumerated() {
                    rects[button] = CGRect(x: start + span * CGFloat(index) / 3, y: top, width: span / 3, height: height)
                }
                return rects
            }
            if wide {
                // Art on the left, as tall as the player; the song, the bar and the buttons beside it.
                art = CGRect(x: 0, y: 0, width: h, height: h)
                let left = h + 12, width = max(0, w - left)
                var bottom = h
                if width >= 96 && h >= 72 {
                    let height = min(32, max(22, h * 0.21))
                    buttons = row(left, width, top: h - height, height: height)
                    bottom = h - height - 6
                }
                times = hasLength && h >= 110 && width >= 120
                if hasLength && h >= 64 {
                    let height = Self.barArea + (times ? Self.timesHeight : 0)
                    progress = CGRect(x: left, y: bottom - height, width: width, height: height)
                    bottom -= height + 4
                } else {
                    progress = nil
                    times = false
                }
                text = CGRect(x: left, y: 0, width: width, height: max(0, bottom))
                titleLines = text.height >= 54 ? 2 : 1
                showsArtist = text.height >= 34
                if likeable && width >= 110 && text.height >= 20 {
                    // Level with the title's first line.
                    buttons[.like] = CGRect(x: left + width - 26, y: -3, width: 26, height: 26)
                    text.size.width -= 30
                }
            } else {
                // Square or tall: the art on top, as big as the room the rest leaves.
                let hasRow = w >= 96 && h >= 120
                let rowHeight: CGFloat = h >= 220 ? 30 : 24
                times = hasLength && h >= 230 && w >= 150
                showsArtist = h >= 180
                let textHeight: CGFloat = 18 + (showsArtist ? 16 : 0)
                let progressHeight = hasLength ? Self.barArea + (times ? Self.timesHeight : 0) : 0
                let below = textHeight + 6 + (hasLength ? progressHeight + 4 : 0) + (hasRow ? rowHeight + 4 : 0)
                let side = max(0, min(w, h - below - 8))
                art = CGRect(x: 0, y: 0, width: side, height: side)
                var y = side + 8
                text = CGRect(x: 0, y: y, width: w, height: textHeight)
                if likeable && w >= 110 {
                    buttons[.like] = CGRect(x: w - 22, y: y - 3, width: 22, height: 22)
                    text.size.width -= 26
                }
                y += textHeight + 6
                if hasLength {
                    progress = CGRect(x: 0, y: y, width: w, height: progressHeight)
                } else {
                    progress = nil
                }
                if hasRow { buttons = row(0, w, top: h - rowHeight, height: rowHeight) }
                titleLines = 1
            }
        }

        /// The bar's own row, where clicks and drags move through the song.
        var bar: CGRect? { progress.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: Self.barArea) } }

        func button(at point: CGPoint) -> PlayerButton? {
            PlayerButton.allCases.first { buttons[$0]?.insetBy(dx: -3, dy: -3).contains(point) == true }
        }

        /// The spot along the bar (0...1) under `point`, if it's on (or just by) the bar.
        func barFraction(at point: CGPoint) -> Double? {
            guard let bar = bar, bar.insetBy(dx: -4, dy: -7).contains(point) else { return nil }
            return ProgressRow.fraction(point.x - bar.minX, of: bar.width)
        }

        /// The spot along the bar for any point, once a drag has started there.
        func barFraction(following point: CGPoint) -> Double? {
            bar.map { ProgressRow.fraction(point.x - $0.minX, of: $0.width) }
        }
    }

    private var ink: Color { lightText ? .white : .primary }

    var body: some View {
        GeometryReader { geo in
            let inner = Self.innerPadding(ownBackground: ownBackground)
            let size = CGSize(width: max(0, geo.size.width - 2 * inner), height: max(0, geo.size.height - 2 * inner))
            content(size)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .padding(inner)
                .background(ownBackground ? RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.62)) : nil)
        }
    }

    @ViewBuilder private func content(_ size: CGSize) -> some View {
        switch center.status {
        case .playing, .offline:
            if let playback = center.playback {
                player(playback, size)
            } else {
                message("Spotify", "Can't reach Spotify right now.", symbol: "wifi.slash")
            }
        case .needsSetup:
            message("Connect Spotify", "Click to set it up.", symbol: "music.note")
        case .signedOut(let reason):
            message("Connect Spotify", reason ?? "Click to sign in.", symbol: "music.note")
        case .signingIn:
            message("Waiting for Spotify…", "Finish signing in in your browser.", symbol: "person.badge.key")
        case .problem(let text):
            message("Spotify", text, symbol: "exclamationmark.triangle")
        case .nothingPlaying:
            // The last song, paused and ready to play again; or, with none yet, the same player waiting to start Spotify.
            player(center.playback, size)
        }
    }

    private func message(_ title: String, _ detail: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(detail).font(.system(size: 12)).opacity(0.75).lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// The player: a song (playing or paused), or with `playback` nil the same look waiting for music, its
    /// play button starting Spotify.
    private func player(_ playback: Playback?, _ size: CGSize) -> some View {
        let layout = Layout(size: size, hasLength: (playback?.durationMs ?? 0) > 0, likeable: center.canLike)
        let note = center.controlNote ?? (center.status == .offline ? "Offline" : nil)
        let byline = playback?.artist ?? "Press play to start Spotify"
        return ZStack(alignment: .topLeading) {
            // A new song's art and name fade in over the last.
            CrossFade(key: playback == nil ? nil : center.artwork.map { ObjectIdentifier($0) }) {
                ArtworkView(image: playback == nil ? nil : center.artwork, kind: playback?.kind, ink: ink)
            }
            .frame(width: layout.art.width, height: layout.art.height)
            .clipShape(RoundedRectangle(cornerRadius: max(6, min(cornerRadius - 6, layout.art.width * 0.12)), style: .continuous))
            .offset(x: layout.art.minX, y: layout.art.minY)
            CrossFade(key: playback.map { $0.id ?? $0.title } ?? "waiting") {
                VStack(alignment: .leading, spacing: 2) {
                    Text(playback?.title ?? "Not playing")
                        .font(.system(size: layout.wide ? 15 : 13, weight: .semibold))
                        .lineLimit(layout.titleLines)
                    if let note = note {
                        Text(note).font(.system(size: 11, weight: .medium)).opacity(0.85).lineLimit(2)
                    } else if layout.showsArtist && !byline.isEmpty {
                        Text(byline).font(.system(size: layout.wide ? 13 : 11)).opacity(0.72).lineLimit(1)
                    }
                }
                .frame(width: layout.text.width, height: layout.text.height, alignment: .topLeading)
            }
            .frame(width: layout.text.width, height: layout.text.height, alignment: .topLeading)
            .offset(x: layout.text.minX, y: layout.text.minY)
            if let progress = layout.progress, let playback = playback {
                ProgressRow(playback: playback, ink: ink, showsTimes: layout.times, thickness: 4,
                            barArea: Layout.barArea, timeSize: 10, scrub: interaction.scrub, tick: 1, paused: !interaction.visible)
                    .frame(width: progress.width, height: progress.height, alignment: .top)
                    .offset(x: progress.minX, y: progress.minY)
            }
            ForEach(PlayerButton.allCases, id: \.self) { button in
                if let rect = layout.buttons[button] {
                    let pressed = interaction.pressed == button
                    // Waiting for music, only play means anything (back and next are faint).
                    let faint = playback == nil && button != .playPause
                    Image(systemName: center.symbol(for: button))
                        .font(.system(size: rect.height * (button == .previous || button == .next ? 0.48 : 0.62), weight: .semibold))
                        .modifier(HeartChange(liked: button == .like ? center.liked : nil))
                        .frame(width: rect.width, height: rect.height)
                        .scaleEffect(pressed ? 0.8 : 1)
                        .opacity(faint ? 0.3 : pressed ? 0.5 : 0.95)
                        .animation(.easeOut(duration: 0.12), value: pressed)
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
        }
        .foregroundStyle(ink)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

/// The heart filling or emptying: the symbol morphs (macOS 14 and later; before that it simply changes).
private struct HeartChange: ViewModifier {
    /// The heart's state; nil for the other buttons.
    var liked: Bool?

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *), liked != nil {
            content
                .contentTransition(.symbolEffect(.replace))
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: liked)
        } else {
            content
        }
    }
}

/// Opens and closes the full view; the album art moves between `startFrame` and its full size.
final class NowPlayingPresenter: ObservableObject {
    @Published var expanded = false
    /// Where the widget's art was, in the full view's coordinates (from the top left).
    var startFrame: CGRect = .zero
    /// Whether the lyrics column shows. It changes once a song's lyrics are known (not while they load),
    /// so the layout doesn't jump about between songs.
    @Published var showsLyrics = true
}

/// Pressed buttons shrink a little, like the system's media controls.
private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.84 : 1)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The full Now Playing view: large album art with a glow of its colors, over a background tinted from it;
/// the song; a progress bar to drag through it; the buttons; and lyrics that light up word by word. With
/// lyrics, the art and the lyrics sit together in the middle of the screen, the line being sung level with
/// the middle of the art. Without, the art sits alone in the middle, bigger.
struct NowPlayingFullView: View {
    @ObservedObject var center: NowPlayingCenter
    @ObservedObject var presenter: NowPlayingPresenter
    var close: () -> Void
    /// The keyboard hint shows for a few seconds after opening, then fades away.
    @State private var hintShowing = true
    /// A short note at the top ("Lyrics not available"), shown for a few seconds.
    @State private var notice: String?

    /// Where everything sits (from the top left). Public so the self-test can click the buttons.
    struct Layout {
        var art: CGRect
        var info: CGRect
        var lyrics: CGRect
        /// Where the line being sung sits in the lyrics, as a fraction of their height: level with the art's middle.
        var lyricsAnchor: CGFloat
        var withLyrics: Bool
        /// Whether the heart shows, at the end of the title's line.
        var likeable: Bool

        static let artGap: CGFloat = 26
        static let infoHeight: CGFloat = 196
        static let barArea: CGFloat = 18
        static let heartSide: CGFloat = 44

        init(size: CGSize, withLyrics: Bool, likeable: Bool) {
            self.withLyrics = withLyrics
            self.likeable = likeable
            let margin = max(40, size.width * 0.05)
            let gap = max(56, size.width * 0.055)
            let side = withLyrics
                ? max(140, min(size.height * 0.46, size.width * 0.3, 540))
                : max(160, min(size.height * 0.52, size.width * 0.42, 620))
            let lyricsWidth = withLyrics ? max(0, min(660, size.width - 2 * margin - side - gap)) : 0
            // The art and the lyrics as one group, in the middle of the screen.
            let groupWidth = side + (withLyrics ? gap + lyricsWidth : 0)
            let left = max(margin, (size.width - groupWidth) / 2)
            let top = max(margin * 0.5, (size.height - side - Self.artGap - Self.infoHeight) / 2)
            art = CGRect(x: left, y: top, width: side, height: side)
            info = CGRect(x: left, y: art.maxY + Self.artGap, width: side, height: Self.infoHeight)
            let lyricsTop = size.height * 0.04, lyricsHeight = size.height * 0.92
            lyrics = CGRect(x: art.maxX + gap, y: lyricsTop, width: lyricsWidth, height: lyricsHeight)
            lyricsAnchor = lyricsHeight > 0 ? min(max((art.midY - lyricsTop) / lyricsHeight, 0.2), 0.6) : 0.42
        }

        /// The title, with the artist and album on one line under it, leaving the heart room. Centered (no lyrics),
        /// the same room is left on the other side too, so the title stays in the middle.
        var text: CGRect {
            let room = likeable ? Self.heartSide + 8 : 0
            let before = withLyrics ? 0 : room
            return CGRect(x: info.minX + before, y: info.minY, width: max(0, info.width - room - before), height: 58)
        }
        /// The heart, level with the title.
        var heart: CGRect { CGRect(x: info.maxX - Self.heartSide, y: info.minY - 4, width: Self.heartSide, height: Self.heartSide) }
        /// The progress bar's row (it takes clicks and drags), with the times under it.
        var progress: CGRect { CGRect(x: info.minX, y: info.minY + 72, width: info.width, height: 38) }
        var controls: CGRect {
            let width = min(info.width, 300)
            return CGRect(x: info.midX - width / 2, y: info.minY + 118, width: width, height: 56)
        }
        func button(_ button: PlayerButton) -> CGRect {
            guard let index = PlayerButton.transport.firstIndex(of: button) else { return heart }
            return CGRect(x: controls.minX + controls.width * CGFloat(index) / 3, y: controls.minY,
                          width: controls.width / 3, height: controls.height)
        }
        /// A note, only when there's something to say (offline, or a button couldn't do its job).
        var status: CGRect { CGRect(x: info.minX, y: info.minY + 176, width: info.width, height: 20) }
    }

    /// Whether `state` calls for the lyrics column; nil while the lyrics are still being found.
    static func wantsLyrics(_ state: LyricsState, for playback: Playback?) -> Bool? {
        guard let song = playback, song.kind == .track else { return false }
        switch state {
        case .ready(.synced), .ready(.plain): return true
        case .ready(.notFound), .ready(.instrumental), .none: return false
        case .loading: return nil
        }
    }

    private var songKey: String { center.playback.map { $0.id ?? $0.title } ?? "" }
    private var artKey: AnyHashable { center.artwork.map { ObjectIdentifier($0) } }

    var body: some View {
        GeometryReader { geo in
            let layout = Layout(size: geo.size, withLyrics: presenter.showsLyrics, likeable: center.canLike)
            let artFrame = presenter.expanded ? layout.art : presenter.startFrame
            let paused = center.playback?.isPlaying == false
            ZStack(alignment: .topLeading) {
                // Clicks on the background (and on the art) close the view; the controls take their own.
                backdrop(geo.size)
                    .opacity(presenter.expanded ? 1 : 0)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                glow(around: artFrame, strong: !layout.withLyrics)
                    .opacity(presenter.expanded ? 1 : 0)
                Group {
                    details(layout)
                    if layout.withLyrics {
                        LyricsColumn(center: center, anchor: layout.lyricsAnchor, songKey: songKey)
                            .frame(width: layout.lyrics.width, height: layout.lyrics.height)
                            .offset(x: layout.lyrics.minX, y: layout.lyrics.minY)
                            .transition(.opacity)
                    }
                    closeHint.frame(width: geo.size.width - 28, alignment: .trailing).offset(y: 24)
                        .opacity(hintShowing ? 1 : 0)
                        .allowsHitTesting(false)
                    if let notice = notice {
                        Text(notice)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(Capsule().fill(Color.black.opacity(0.28)))
                            .frame(width: geo.size.width)
                            .offset(y: 22)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                }
                .opacity(presenter.expanded ? 1 : 0)
                CrossFade(key: artKey, duration: 0.5) {
                    ArtworkView(image: center.artwork, kind: center.playback?.kind, ink: .white)
                }
                .frame(width: artFrame.width, height: artFrame.height)
                .clipShape(RoundedRectangle(cornerRadius: presenter.expanded ? 16 : 10, style: .continuous))
                .shadow(color: .black.opacity(presenter.expanded ? 0.4 : 0), radius: 28, y: 14)
                // Paused, the art eases back a little, as in Apple's players.
                .scaleEffect(presenter.expanded && paused ? 0.93 : 1)
                .animation(.spring(response: 0.5, dampingFraction: 0.82), value: paused)
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
                .offset(x: artFrame.minX, y: artFrame.minY)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .onAppear {
            if let wanted = Self.wantsLyrics(center.lyrics, for: center.playback) { presenter.showsLyrics = wanted }
            noteMissingLyrics()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                withAnimation(.easeOut(duration: 1)) { hintShowing = false }
            }
        }
        .onChange(of: center.lyrics) { _ in
            // Glide between the layouts once a song's lyrics are known.
            if let wanted = Self.wantsLyrics(center.lyrics, for: center.playback), wanted != presenter.showsLyrics {
                withAnimation(.spring(response: 0.6, dampingFraction: 0.9)) { presenter.showsLyrics = wanted }
            }
            noteMissingLyrics()
        }
    }

    /// "Lyrics not available" (or "Instrumental") at the top for a few seconds, when a song has none.
    private func noteMissingLyrics() {
        guard center.playback?.kind == .track else { return }
        let text: String
        switch center.lyrics {
        case .ready(.notFound): text = "Lyrics not available"
        case .ready(.instrumental): text = "Instrumental"
        default: return
        }
        let song = songKey
        withAnimation(.easeOut(duration: 0.3)) { notice = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            guard songKey == song || notice == text else { return }
            withAnimation(.easeOut(duration: 0.8)) { notice = nil }
        }
    }

    private func backdrop(_ size: CGSize) -> some View {
        ZStack {
            CrossFade(key: artKey, duration: 0.9) {
                ZStack {
                    LinearGradient(colors: [Color(nsColor: center.palette.backgroundTop), Color(nsColor: center.palette.backgroundBottom)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    if let wash = center.wash {
                        // Already blurred once per song: nothing is blurred while drawing.
                        Image(nsImage: wash).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                            .frame(width: size.width, height: size.height)
                            .opacity(0.5)
                            .clipped()
                    }
                }
            }
            Color.black.opacity(0.18)
            // Darker toward the edges, so the eye rests on the middle.
            RadialGradient(colors: [.clear, .black.opacity(0.36)], center: .center,
                           startRadius: min(size.width, size.height) * 0.3, endRadius: max(size.width, size.height) * 0.75)
        }
        .frame(width: size.width, height: size.height)
    }

    /// A soft glow of the art's colors around it.
    @ViewBuilder private func glow(around art: CGRect, strong: Bool) -> some View {
        if let wash = center.wash {
            let reach = art.width * 0.5
            CrossFade(key: artKey, duration: 0.9) {
                Image(nsImage: wash).resizable().interpolation(.high)
            }
            .frame(width: art.width + 2 * reach, height: art.height + 2 * reach)
            .mask(RadialGradient(colors: [.white, .white.opacity(0)], center: .center,
                                 startRadius: art.width * 0.3, endRadius: art.width * 0.5 + reach))
            .opacity(strong ? 0.85 : 0.55)
            .offset(x: art.minX - reach, y: art.minY - reach)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func details(_ layout: Layout) -> some View {
        let alignment: HorizontalAlignment = layout.withLyrics ? .leading : .center
        if let playback = center.playback {
            CrossFade(key: songKey) {
                VStack(alignment: alignment, spacing: 4) {
                    Text(playback.title).font(.system(size: layout.withLyrics ? 26 : 28, weight: .bold)).lineLimit(1)
                    let byline = [playback.artist, playback.album].filter { !$0.isEmpty }.joined(separator: " — ")
                    if !byline.isEmpty {
                        Text(byline).font(.system(size: 18, weight: .medium)).opacity(0.72).lineLimit(1)
                    }
                }
                .foregroundStyle(.white)
                .frame(width: layout.text.width, height: layout.text.height, alignment: layout.withLyrics ? .topLeading : .top)
            }
            .frame(width: layout.text.width, height: layout.text.height)
            .offset(x: layout.text.minX, y: layout.text.minY)
            .allowsHitTesting(false)
            if playback.durationMs > 0 {
                ProgressRow(playback: playback, ink: .white, showsTimes: true, thickness: 6, barArea: Layout.barArea, timeSize: 12,
                            seek: { [weak center] spot in center?.seek(toFraction: spot) })
                    .frame(width: layout.progress.width, height: layout.progress.height, alignment: .top)
                    .offset(x: layout.progress.minX, y: layout.progress.minY)
            }
            HStack(spacing: 0) {
                ForEach(PlayerButton.transport, id: \.self) { button in
                    Button { center.press(button) } label: {
                        Image(systemName: center.symbol(for: button))
                            .font(.system(size: button == .playPause ? 38 : 26, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: layout.controls.width / 3, height: layout.controls.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .help(center.canControl ? center.label(for: button) : "\(center.label(for: button)) (opens Spotify)")
                    .accessibilityLabel(center.label(for: button))
                }
            }
            .frame(width: layout.controls.width, height: layout.controls.height)
            .offset(x: layout.controls.minX, y: layout.controls.minY)
            if layout.likeable {
                Button { center.press(.like) } label: {
                    Image(systemName: center.symbol(for: .like))
                        .font(.system(size: 26, weight: .semibold))
                        .modifier(HeartChange(liked: center.liked))
                        .foregroundStyle(.white)
                        .frame(width: layout.heart.width, height: layout.heart.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .help(center.label(for: .like))
                .accessibilityLabel(center.label(for: .like))
                .offset(x: layout.heart.minX, y: layout.heart.minY)
            }
            // The play/pause button already says which; a line appears only when there's more to say.
            if let note = center.controlNote ?? (center.status == .offline ? "Offline: showing where Spotify last was" : nil) {
                HStack(spacing: 6) {
                    Image(systemName: center.status == .offline && center.controlNote == nil ? "wifi.slash" : "exclamationmark.circle")
                    Text(note).lineLimit(1)
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
                .frame(width: layout.status.width, height: layout.status.height, alignment: .center)
                .offset(x: layout.status.minX, y: layout.status.minY)
                .allowsHitTesting(false)
            }
        } else {
            VStack(alignment: alignment, spacing: 6) {
                Text(center.isConnected ? "Nothing playing" : "Spotify isn't connected").font(.system(size: 26, weight: .bold))
                Text(center.isConnected ? "Play something in Spotify." : "Set it up in Decal's Studio.").font(.system(size: 18)).opacity(0.7)
            }
            .foregroundStyle(.white)
            .frame(width: layout.info.width, height: layout.info.height, alignment: layout.withLyrics ? .topLeading : .top)
            .offset(x: layout.info.minX, y: layout.info.minY)
            .allowsHitTesting(false)
        }
    }

    private var closeHint: some View {
        Text("Space to play or pause  ·  ← → to skip  ·  L to like  ·  Esc to close")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.5))
            .lineLimit(1)
            .fixedSize()
    }
}

/// Lyrics beside the art. Synced lyrics light up word by word and follow along; clicking a line jumps there.
/// A new song's lyrics fade in over the last song's.
private struct LyricsColumn: View {
    @ObservedObject var center: NowPlayingCenter
    /// Where the line being sung sits, as a fraction of the height (level with the art's middle).
    var anchor: CGFloat
    var songKey: String

    private static let fade = LinearGradient(stops: [Gradient.Stop(color: .clear, location: 0), Gradient.Stop(color: .white, location: 0.1),
                                                     Gradient.Stop(color: .white, location: 0.84), Gradient.Stop(color: .clear, location: 1)],
                                             startPoint: .top, endPoint: .bottom)

    /// What's showing: the lyrics, once found (nothing while they're being found, rather than a spinner).
    private var contentKey: String {
        if case .ready = center.lyrics { return songKey }
        return "waiting"
    }

    var body: some View {
        CrossFade(key: contentKey, duration: 0.5) {
            content
        }
    }

    @ViewBuilder private var content: some View {
        switch center.lyrics {
        case .loading, .none:
            Color.clear
        case .ready(.synced(let lines)):
            if let playback = center.playback {
                SyncedLyricsView(lines: lines, playback: playback, fontSize: 36, anchor: anchor,
                                 onSelect: { [weak center] start in center?.seek(to: start) })
                    .mask(Self.fade)
            }
        case .ready(.plain(let lines)):
            GeometryReader { geo in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line.isEmpty ? " " : line).font(.system(size: 26, weight: .bold)).foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    .padding(.top, max(40, geo.size.height * anchor - 16))
                    .padding(.bottom, 60)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .mask(Self.fade)
        case .ready(.instrumental), .ready(.notFound):
            Color.clear // the layout moves to the art alone; a note at the top says why
        }
    }
}
