import SwiftUI

// Pieces of the player shared by the widget, the full view and the screen saver.

/// "3:07", or "1:02:03" past an hour.
func playbackClock(_ seconds: TimeInterval) -> String {
    let whole = max(0, Int(seconds.rounded(.down)))
    return whole >= 3600
        ? String(format: "%d:%02d:%02d", whole / 3600, (whole / 60) % 60, whole % 60)
        : String(format: "%d:%02d", whole / 60, whole % 60)
}

/// The album art, or a stand-in while there is none.
struct ArtworkView: View {
    let image: NSImage?
    let kind: Playback.Kind?
    let ink: Color

    var body: some View {
        ZStack {
            if let image = image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                ink.opacity(0.14)
                GeometryReader { geo in
                    Image(systemName: kind == .episode ? "mic.fill" : kind == .ad ? "megaphone.fill" : "music.note")
                        .font(.system(size: min(geo.size.width, geo.size.height) * 0.36, weight: .medium))
                        .foregroundStyle(ink.opacity(0.55))
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
    }
}

/// The player's buttons, left to right.
enum PlayerButton: CaseIterable, Hashable {
    case previous, playPause, next
    /// The heart: Liked Songs.
    case like

    /// Back, play/pause and next: the row of buttons (the heart sits at the end of the song's name).
    static let transport: [PlayerButton] = [.previous, .playPause, .next]
    /// The order menus list them in: play or pause first.
    static let menuOrder: [PlayerButton] = [.playPause, .next, .previous, .like]

    func symbol(playing: Bool, liked: Bool) -> String {
        switch self {
        case .previous: return "backward.fill"
        case .playPause: return playing ? "pause.fill" : "play.fill"
        case .next: return "forward.fill"
        case .like: return liked ? "heart.fill" : "heart"
        }
    }

    func label(playing: Bool, liked: Bool) -> String {
        switch self {
        case .previous: return "Previous"
        case .playPause: return playing ? "Pause" : "Play"
        case .next: return "Next"
        case .like: return liked ? "Remove from Liked Songs" : "Add to Liked Songs"
        }
    }
}

/// The progress bar, moving on its own between Spotify's updates, with the time played and the time left
/// under it. Given `seek`, it can be clicked or dragged to jump through the song; it thickens under the pointer.
struct ProgressRow: View {
    let playback: Playback
    let ink: Color
    var showsTimes: Bool
    var thickness: CGFloat = 4
    /// The height that takes clicks and holds the bar (centered in it); at least `thickness`.
    var barArea: CGFloat? = nil
    var timeSize: CGFloat? = nil
    /// Where a drag on the desktop widget has got the bar to (0...1), shown instead of the song's place.
    var scrub: Double? = nil
    /// Makes the bar clickable and draggable; gets the chosen spot (0...1) when the pointer lets go.
    var seek: ((Double) -> Void)? = nil
    /// How often it moves on by itself, in seconds.
    var tick: Double = 0.5
    /// Stops it moving (while it's off screen, say), to save power.
    var paused = false

    @State private var dragging: Double?
    @State private var hovering = false

    static func fraction(_ x: CGFloat, of width: CGFloat) -> Double {
        width > 0 ? Double(min(max(x / width, 0), 1)) : 0
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: tick, paused: paused || !playback.isPlaying)) { context in
            let chosen = dragging ?? scrub
            let duration = playback.duration
            let position = chosen.map { $0 * duration } ?? playback.progress(at: context.date)
            let fraction = duration > 0 ? min(max(position / duration, 0), 1) : 0
            let active = chosen != nil || hovering
            let area = max(barArea ?? thickness, thickness)
            let shown = active ? min(area, thickness * 1.75) : thickness
            VStack(spacing: 4) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(ink.opacity(0.22))
                        Capsule().fill(ink.opacity(0.92)).frame(width: max(shown, geo.size.width * fraction))
                    }
                    .frame(height: shown)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .animation(.easeOut(duration: 0.15), value: active)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in dragging = Self.fraction(value.location.x, of: geo.size.width) }
                        .onEnded { value in
                            let spot = Self.fraction(value.location.x, of: geo.size.width)
                            dragging = nil
                            seek?(spot)
                        }, including: seek == nil ? .subviews : .all)
                    .onHover { inside in hovering = seek != nil && inside }
                }
                .frame(height: area)
                if showsTimes {
                    HStack {
                        Text(playbackClock(position))
                        Spacer()
                        Text("-" + playbackClock(max(0, duration - position)))
                    }
                    .font(.system(size: timeSize ?? (thickness > 4 ? 13 : 10), weight: .medium).monospacedDigit())
                    .foregroundStyle(ink.opacity(chosen != nil ? 0.92 : 0.6))
                }
            }
        }
    }
}
