import AppKit
import ScreenSaver
import SwiftUI

/// Decal's screen saver, "Decal Now Playing": what Spotify plays, with lyrics, under a big clock.
/// macOS runs it inside its own screen saver host, which may read Decal's files but can't sign in to
/// Spotify, so Decal writes what's playing for it (see NowPlayingSnapshot) while it shows.
@objc(DecalNowPlayingSaverView)
final class DecalNowPlayingSaverView: ScreenSaverView {
    let model: SaverModel
    private var stopObservers: [NSObjectProtocol] = []
    private var occlusionObserver: NSObjectProtocol?

    override init?(frame: NSRect, isPreview: Bool) {
        model = SaverModel()
        super.init(frame: frame, isPreview: isPreview)
        animationTimeInterval = 1 // the SwiftUI view animates itself; animateOneFrame has nothing to do
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        let host = NSHostingView(rootView: SaverScreen(model: model, isPreview: isPreview))
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        // Recent macOS doesn't always call stopAnimation when the screen saver ends; it hides the window and
        // keeps the screen saver loaded. So the screen saver also checks it can still be seen, every second,
        // and goes quiet when it can't (a preview, inside System Settings, only needs a window).
        let preview = isPreview
        model.isOnScreen = { [weak self] in
            guard let window = self?.window else { return false }
            return preview || (window.isVisible && window.occlusionState.contains(.visible))
        }
        for name in ["com.apple.screensaver.willstop", "com.apple.screensaver.didstop"] {
            stopObservers.append(DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(name), object: nil, queue: .main
            ) { [weak self] _ in self?.screenSaverWillStop() })
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer = occlusionObserver { NotificationCenter.default.removeObserver(observer) }
        occlusionObserver = nil
        guard let window = window else { return model.tick() }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in self?.model.tick() }
    }

    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        stopObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        if let observer = occlusionObserver { NotificationCenter.default.removeObserver(observer) }
    }

    override func startAnimation() {
        super.startAnimation()
        model.start()
    }

    override func stopAnimation() {
        super.stopAnimation()
        model.stop()
    }

    override func animateOneFrame() {}

    override var hasConfigureSheet: Bool { false }
    override var configureSheet: NSWindow? { nil }

    /// The song showing, and whether it's reading Decal's news, for the check of the built bundle (Tests/SaverLoad).
    @objc var currentTitle: String? { model.showing(at: Date())?.title }
    @objc var isReading: Bool { model.isRunning && !model.dormant }

    /// The screen saver is ending: stop reading and stop telling Decal it's showing.
    func screenSaverWillStop() {
        model.stop()
    }
}
