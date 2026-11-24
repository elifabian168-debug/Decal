import AppKit
import SwiftUI

/// The borderless window of the full view. Esc and ⌘W close it; Space plays or pauses, → and ← skip.
private final class NowPlayingWindow: NSWindow {
    var onClose: (() -> Void)?
    /// Gets each plain key press first; true when it was used.
    var onKey: ((UInt16) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) { onClose?() }

    // Handled here, before SwiftUI sees them (it would use Space to press a focused button).
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           onKey?(event.keyCode) == true {
            return
        }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose?() } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "w" {
            onClose?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Opens the full Now Playing view over a whole screen, the album art growing out of the widget's.
final class NowPlayingWindowController {
    private let center: NowPlayingCenter
    private let presenter = NowPlayingPresenter()
    private var window: NowPlayingWindow?
    private var closing = false
    /// Whether opening brings Decal to the front (and closing hands the keyboard back). Off in the self-test.
    var activates = true

    var isOpen: Bool { window?.isVisible == true && !closing }
    /// Whether the lyrics column shows (or the art sits alone in the middle), for the self-test.
    var showsLyrics: Bool { presenter.showsLyrics }
    /// The window, for the self-test.
    var currentWindow: NSWindow? { window }

    init(center: NowPlayingCenter) {
        self.center = center
    }

    /// `art` is where the widget's album art is, in screen coordinates; without it the art grows from the middle.
    func open(from art: CGRect?, on screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main else { return }
        if let window = window, !closing {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let frame = screen.frame
        presenter.startFrame = art.map { CGRect(x: $0.minX - frame.minX, y: frame.maxY - $0.maxY, width: $0.width, height: $0.height) }
            ?? CGRect(x: frame.width / 2 - 40, y: frame.height / 2 - 40, width: 80, height: 80)
        presenter.expanded = false
        let window = NowPlayingWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .statusBar // over the menu bar and the Dock
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.onClose = { [weak self] in self?.close() }
        window.onKey = { [weak center] code in
            guard let center = center else { return false }
            switch code {
            case 49: center.playPause() // Space
            case 124: center.next()     // →
            case 123: center.previous() // ←
            default: return false
            }
            return true
        }
        // Takes the first click even while Decal isn't the active app, so a button or the bar never needs two.
        let host = FirstMouseHostingView(rootView: NowPlayingFullView(center: center, presenter: presenter) { [weak self] in self?.close() })
        host.sizingOptions = []
        window.contentView = host
        window.setFrame(frame, display: false)
        self.window = window
        closing = false
        center.viewerOpen = true
        if activates { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [presenter] in
            withAnimation(.spring(response: 0.55, dampingFraction: 0.86)) { presenter.expanded = true }
        }
    }

    func close() {
        guard let window = window, !closing else { return }
        closing = true
        withAnimation(.easeInOut(duration: 0.28)) { presenter.expanded = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self = self else { return }
            window.orderOut(nil)
            if self.window === window { self.window = nil }
            self.closing = false
            self.center.viewerOpen = false
            // Hand the keyboard back to the app that had it, unless a Decal window is still in use.
            if self.activates, !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain && $0.styleMask.contains(.titled) }) {
                NSApp.hide(nil)
            }
        }
    }
}
