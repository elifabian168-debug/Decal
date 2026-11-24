import SwiftUI

/// The screen saver: a big clock, and while Spotify plays, the album art, the song and lyrics that light up
/// word by word, over the art's colors. Everything drifts slowly, so nothing sits still on the screen.
struct SaverScreen: View {
    @ObservedObject var model: SaverModel
    var isPreview: Bool

    private static let idleTop = Color(red: 0.07, green: 0.08, blue: 0.13)
    private static let idleBottom = Color(red: 0.01, green: 0.01, blue: 0.03)
    private static let fade = LinearGradient(stops: [Gradient.Stop(color: .clear, location: 0), Gradient.Stop(color: .white, location: 0.12),
                                                     Gradient.Stop(color: .white, location: 0.82), Gradient.Stop(color: .clear, location: 1)],
                                             startPoint: .top, endPoint: .bottom)

    var body: some View {
        GeometryReader { geo in
            if model.dormant {
                Color.black // hidden by macOS: nothing to draw, nothing to spend
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let playing = model.showing(at: context.date)
                    scene(size: geo.size, date: context.date, playing: playing, lyrics: model.syncedLyrics(for: playing))
                }
            }
        }
        .ignoresSafeArea()
    }

    private func scene(size: CGSize, date: Date, playing: Playback?, lyrics: [LyricLine]?) -> some View {
        let scale = max(0.1, min(size.width / 1440, size.height / 900))
        let t = date.timeIntervalSinceReferenceDate
        let drift = CGSize(width: 14 * scale * sin(t / 37), height: 10 * scale * cos(t / 53))
        return ZStack {
            backdrop(size, playing: playing != nil, scale: scale)
            Group {
                if let song = playing, let lines = lyrics {
                    withLyrics(song, lines, size: size, date: date, scale: scale)
                } else if let song = playing {
                    centered(song, size: size, date: date, scale: scale)
                } else {
                    clock(date, big: 150 * scale, scale: scale, alignment: .center)
                        .frame(width: size.width, height: size.height)
                        .offset(y: -size.height * 0.05)
                }
            }
            .offset(drift)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.9), value: playing?.id ?? playing?.title ?? "")
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func backdrop(_ size: CGSize, playing: Bool, scale: CGFloat) -> some View {
        ZStack {
            LinearGradient(colors: playing ? [Color(nsColor: model.palette.backgroundTop), Color(nsColor: model.palette.backgroundBottom)]
                                           : [Self.idleTop, Self.idleBottom],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if playing, let wash = model.wash {
                // Already blurred once per song: nothing is blurred while drawing.
                Image(nsImage: wash).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .opacity(0.55)
                    .clipped()
            }
            Color.black.opacity(0.22)
        }
        .frame(width: size.width, height: size.height)
        .animation(.easeInOut(duration: 1.2), value: playing)
    }

    /// The date over the time, as on a lock screen.
    private func clock(_ date: Date, big: CGFloat, scale: CGFloat, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(Self.dayFormatter.string(from: date))
                .font(.system(size: max(6, big * 0.2), weight: .semibold))
                .foregroundStyle(.white.opacity(0.82))
            Text(Self.timeFormatter.string(from: date))
                .font(.system(size: big, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.94))
        }
        .lineLimit(1)
        .shadow(color: .black.opacity(0.25), radius: 12 * scale, y: 4 * scale)
    }

    private func art(_ song: Playback, side: CGFloat, scale: CGFloat) -> some View {
        ArtworkView(image: model.artwork, kind: song.kind, ink: .white)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 18 * scale, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 30 * scale, y: 14 * scale)
            .background(glow(side: side)) // a soft glow of the art's colors around it
    }

    @ViewBuilder private func glow(side: CGFloat) -> some View {
        if let wash = model.wash {
            Image(nsImage: wash).resizable().interpolation(.high)
                .frame(width: side * 2, height: side * 2)
                .mask(RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: side * 0.3, endRadius: side))
                .opacity(0.7)
        }
    }

    private func info(_ song: Playback, width: CGFloat, scale: CGFloat, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 5 * scale) {
            Text(song.title).font(.system(size: 30 * scale, weight: .bold)).lineLimit(1)
            if !song.artist.isEmpty {
                Text(song.artist).font(.system(size: 21 * scale, weight: .medium)).opacity(0.78).lineLimit(1)
            }
            if song.durationMs > 0 {
                ProgressRow(playback: song, ink: .white, showsTimes: true, thickness: 6 * scale, timeSize: 13 * scale)
                    .padding(.top, 10 * scale)
            }
        }
        .foregroundStyle(.white)
        .frame(width: width, alignment: alignment == .center ? .center : .leading)
    }

    /// Clock, art and song on the left; lyrics following along on the right.
    private func withLyrics(_ song: Playback, _ lines: [LyricLine], size: CGSize, date: Date, scale: CGFloat) -> some View {
        let margin = 72 * scale
        let side = min(size.height * 0.42, size.width * 0.32)
        return HStack(alignment: .center, spacing: margin) {
            VStack(alignment: .leading, spacing: 26 * scale) {
                clock(date, big: 92 * scale, scale: scale, alignment: .leading)
                art(song, side: side, scale: scale)
                info(song, width: side, scale: scale, alignment: .leading)
            }
            .frame(width: side)
            SyncedLyricsView(lines: lines, playback: song, fontSize: 40 * scale, anchor: 0.45)
                .frame(maxWidth: .infinity)
                .frame(height: size.height * 0.86)
                .mask(Self.fade)
        }
        .padding(.horizontal, margin)
        .frame(width: size.width, height: size.height)
    }

    /// No lyrics to follow (a podcast, an instrumental): everything down the middle.
    private func centered(_ song: Playback, size: CGSize, date: Date, scale: CGFloat) -> some View {
        let side = min(size.height * 0.4, size.width * 0.36)
        return VStack(alignment: .center, spacing: 28 * scale) {
            clock(date, big: 104 * scale, scale: scale, alignment: .center)
            art(song, side: side, scale: scale)
            info(song, width: max(side, 360 * scale), scale: scale, alignment: .center)
        }
        .frame(width: size.width, height: size.height)
    }

    /// "7:38", without AM or PM (in 24-hour regions, "19:38").
    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        let pattern = DateFormatter.dateFormat(fromTemplate: "jmm", options: 0, locale: .current) ?? "h:mm"
        formatter.dateFormat = pattern.replacingOccurrences(of: "a", with: "").trimmingCharacters(in: .whitespaces)
        return formatter
    }()

    /// "Monday, November 23".
    static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEMMMMd")
        return formatter
    }()
}
