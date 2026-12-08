import AppKit
import Combine
import os

enum LyricsState: Equatable {
    case none
    case loading
    case ready(Lyrics)
}

/// Keeps track of what Spotify is playing, for the Now Playing widgets and the full view: signing in,
/// asking Spotify every few seconds (sooner when the Spotify app on this Mac says something changed),
/// and fetching the album art, its colors and the lyrics.
final class NowPlayingCenter: NSObject, ObservableObject {
    enum Status: Equatable {
        /// No Client ID yet.
        case needsSetup
        /// Not signed in, perhaps with a reason (the sign-in ended, or failed).
        case signedOut(String?)
        /// Waiting for the browser to come back from Spotify.
        case signingIn
        case nothingPlaying
        /// `playback` says what (playing or paused).
        case playing
        /// Spotify can't be reached; `playback` may still hold the last song.
        case offline
        /// Spotify refused, with what to do about it.
        case problem(String)
    }

    @Published private(set) var status: Status
    @Published private(set) var playback: Playback?
    @Published private(set) var artwork: NSImage?
    /// A soft wash of the art's colors, for the full view's background.
    @Published private(set) var wash: NSImage?
    @Published private(set) var palette = ArtPalette.fallback
    @Published private(set) var lyrics = LyricsState.none
    /// The Client ID of the user's own Spotify app (not a secret).
    @Published var clientID: String {
        didSet { clientIDChanged(from: oldValue) }
    }

    /// Where Spotify sends the browser back after signing in: Decal listening on this Mac, or a decal:// link.
    /// It has to be the redirect URI registered with the Spotify app.
    enum ReturnAddress: String, Codable, CaseIterable, Identifiable {
        case loopback, appLink
        var id: String { rawValue }
        var redirectURI: String { self == .loopback ? SpotifyAuth.dashboardRedirectURI : SpotifyAuth.appLinkRedirectURI }
    }
    @Published var returnAddress: ReturnAddress {
        didSet { if returnAddress != oldValue { saveSettings() } }
    }

    /// Set by the window manager: whether any Now Playing widget exists.
    var widgetsPresent = false {
        didSet { if widgetsPresent != oldValue { activityChanged() } }
    }
    /// Set while the full view is open.
    var viewerOpen = false {
        didSet {
            guard viewerOpen != oldValue else { return }
            activityChanged()
            if viewerOpen { checkLiked(force: true) }
        }
    }
    /// Set by the window manager while the widgets are hidden (Hide Widgets).
    var widgetsHidden = false {
        didSet { if widgetsHidden != oldValue { activityChanged() } }
    }
    /// Whether the screens are asleep or locked: nothing of Decal's can be seen (but the screen saver).
    private(set) var screensAway = false {
        didSet { if screensAway != oldValue { activityChanged() } }
    }
    private var screensAsleep = false { didSet { screensAway = screensAsleep || screenLocked } }
    private var screenLocked = false { didSet { screensAway = screensAsleep || screenLocked } }
    /// Set while Decal's screen saver is showing (it says so every few seconds; see `screenSaverIsShowing`).
    private(set) var saverWatching = false {
        didSet { if saverWatching != oldValue { activityChanged() } }
    }
    /// How long the screen saver counts as showing after it last said so.
    var saverWatchWindow = ScreenSaverLink.watchFor
    /// Called after every answer from Spotify (or failure to get one), for the screen saver's copy.
    var onPollFinished: (() -> Void)?

    /// Play, pause, skip and seek go to the Spotify app on this Mac. Replaceable for the self-test.
    var remote: SpotifyRemoteControl = SpotifyAppRemote() {
        didSet { refreshControlAvailability() }
    }
    /// Whether the buttons can work now (Spotify is open on this Mac).
    @Published private(set) var canControl = false
    /// A short note when a button couldn't do its job, cleared after a few seconds.
    @Published private(set) var controlNote: String?
    /// Whether the song showing is in Liked Songs: nil while that isn't known (not asked yet, or Decal may not ask).
    @Published private(set) var liked: Bool?
    /// The song last asked about, and when: a song is asked about again after half a minute.
    private var likedChecked: (id: String, at: Date)?
    private var checkingLiked = false
    /// A check asked for while one was under way: made once that one is done (the song may have changed).
    private var checkLikedAgain = false
    /// Counts likes and unlikes: an answer asked for before the latest one is out of date.
    private var likeChanges = 0
    private static let log = Logger(subsystem: "dev.decal.Decal", category: "liked-songs")
    /// A like or unlike on its way to Spotify (presses meanwhile are ignored).
    private(set) var liking = false
    /// Signing in again only to be allowed to like songs: the player keeps showing meanwhile.
    private var addingPermission = false
    /// The song to like (or unlike) once that sign-in is done.
    private var pendingLike: (id: String, saved: Bool)?
    private var noteTimer: Timer?
    private var saverTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var sleepObservers: [NSObjectProtocol] = []
    /// Asks of Spotify wait until this, so its servers have caught up with a button.
    private var settleUntil = Date.distantPast
    /// Counts button presses: an answer asked for before the latest press is out of date.
    private var presses = 0

    /// Opens Spotify's sign-in page. Replaceable, so the self-test can play the browser.
    var openBrowser: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// The port Spotify's answer comes back to; it must match the redirect URI registered with Spotify.
    /// (The self-test uses any free port, so it never gets in the way of a real sign-in.)
    var callbackPort: UInt16? = SpotifyAuth.callbackPort
    /// Seconds between asks: while playing, while paused, while nothing plays. Three times as long while
    /// the Spotify app on this Mac is announcing changes itself (they come at once anyway).
    var cadence = (playing: 4.0, paused: 10.0, nothing: 15.0)
    /// When the Spotify app on this Mac last announced a change.
    private var lastAnnouncement = Date.distantPast
    /// After a skip: the song Decal is waiting for Spotify's servers to confirm, before taking their word.
    private struct AwaitedSong {
        /// The new song, when known (from the Spotify app's announcement).
        var id: String?
        /// The song skipped away from.
        var notID: String?
        var until: Date
    }
    private var awaited: AwaitedSong?
    /// When the next ask will be (for the self-test).
    private(set) var nextPollDelay: TimeInterval = 0

    let lyricsService: LyricsService
    private let client: SpotifyClient
    private let transport: HTTPTransport
    private let settingsURL: URL
    private(set) var isSignedIn: Bool
    private var receiver: LoopbackReceiver?
    private var timer: Timer?
    private var polling = false
    private var pollAgain = false
    private var failures = 0
    private var artworkShown: URL?
    private var lyricsKey: String?
    private let artCache = NSCache<NSURL, NSImage>()

    private struct Settings: Codable {
        var clientID: String
        var returnAddress: ReturnAddress?
        var keepsLastSong: Bool?
    }

    /// When nothing plays, the widget keeps showing the last song (paused, ready to play again) rather
    /// than leaving the desktop.
    @Published var keepsLastSong: Bool {
        didSet { if keepsLastSong != oldValue { saveSettings() } }
    }
    /// How long a freshly opened Spotify gets before a button press is passed on (tried a few times).
    var launchWait: TimeInterval = 1.5
    private let lastSongURL: URL
    private let lastArtURL: URL

    /// A sign-in waiting for its decal:// link.
    private struct PendingLink {
        var state: String
        var verifier: String
        var clientID: String
        var timeout: DispatchWorkItem
    }
    private var pendingLink: PendingLink?

    init(folder: URL, vault: TokenVault, transport: HTTPTransport) {
        self.transport = transport
        settingsURL = folder.appendingPathComponent("spotify.json")
        let saved = (try? Data(contentsOf: settingsURL)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        let savedID = saved?.clientID ?? ""
        let tokens = vault.load().flatMap { try? JSONDecoder().decode(SpotifyTokens.self, from: $0) }
        client = SpotifyClient(transport: transport, vault: vault, tokens: tokens, clientID: savedID)
        lyricsService = LyricsService(transport: transport, cacheFolder: folder.appendingPathComponent("LyricsCache", isDirectory: true))
        isSignedIn = tokens != nil
        _clientID = Published(initialValue: savedID)
        _returnAddress = Published(initialValue: saved?.returnAddress ?? .loopback)
        _keepsLastSong = Published(initialValue: saved?.keepsLastSong ?? true)
        lastSongURL = folder.appendingPathComponent("last-song.json")
        lastArtURL = folder.appendingPathComponent("last-song-art.jpg")
        if savedID.isEmpty {
            status = .needsSetup
        } else {
            status = tokens == nil ? .signedOut(nil) : .nothingPlaying
        }
        super.init()
        // The Spotify app on this Mac announces every change of song or play state.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(spotifyAnnounced),
                                                            name: Notification.Name("com.spotify.client.PlaybackStateChanged"),
                                                            object: nil, suspensionBehavior: .deliverImmediately)
        // The buttons work while the Spotify app is open.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == SpotifyAppRemote.bundleID { self?.refreshControlAvailability() }
            })
        }
        refreshControlAvailability()
        // Nothing is asked of Spotify while the screens sleep or are locked (unless the screen saver shows).
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            sleepObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.screensSleepChanged(asleep: asleep)
            })
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(screenLockAnnounced(_:)),
                                                            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(screenLockAnnounced(_:)),
                                                            name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        if isSignedIn { restoreLastSong() }
    }

    @objc private func screenLockAnnounced(_ notification: Notification) {
        screenLockChanged(locked: notification.name.rawValue == "com.apple.screenIsLocked")
    }

    /// (Also called by the self-test, which mustn't announce a lock to the whole Mac.)
    func screenLockChanged(locked: Bool) { screenLocked = locked }

    /// (Also called by the self-test, which plays the screens going to sleep and waking.)
    func screensSleepChanged(asleep: Bool) { screensAsleep = asleep }

    /// Stops listening to the real screens' sleep and lock (the self-test, which plays them itself, so the
    /// Mac's display dozing off during a run doesn't pause it).
    func stopFollowingScreens() {
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            DistributedNotificationCenter.default().removeObserver(self, name: Notification.Name(name), object: nil)
        }
        sleepObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        sleepObservers = []
        screensAsleep = false
        screenLocked = false
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        (workspaceObservers + sleepObservers).forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        timer?.invalidate()
        noteTimer?.invalidate()
        saverTimer?.invalidate()
    }

    /// Whether Now Playing widgets belong on the desktop: not while nothing is playing.
    var showsPlayer: Bool {
        switch status {
        case .nothingPlaying: return keepsLastSong
        case .offline: return playback != nil
        default: return true
        }
    }

    /// Whether the account is set up and signed in, so tiles show music rather than asking to connect.
    var isConnected: Bool {
        switch status {
        case .nothingPlaying, .playing, .offline: return true
        default: return false
        }
    }

    // MARK: Signing in

    func signIn() { startSignIn(quietly: false) }

    /// `quietly`: signing in again while signed in, to let Decal like songs (and then like or unlike `liking`). The
    /// player keeps showing, and only a failure is mentioned, in a note.
    private func startSignIn(quietly: Bool, then liking: (id: String, saved: Bool)? = nil) {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            status = .needsSetup
            return
        }
        // (A sign-in under way ends here, at once, with "cancelled".)
        receiver?.cancel()
        dropPendingLink()
        addingPermission = quietly
        pendingLike = liking
        let verifier = PKCE.makeVerifier(), state = PKCE.makeState()
        if !quietly { status = .signingIn }
        if returnAddress == .appLink {
            // Spotify sends the browser to decal://spotify-callback, which macOS hands to Decal (receiveLink).
            let timeout = DispatchWorkItem { [weak self] in
                guard let self = self, self.pendingLink?.state == state else { return }
                self.pendingLink = nil
                self.finishSignIn(.failure(.timedOut))
            }
            pendingLink = PendingLink(state: state, verifier: verifier, clientID: id, timeout: timeout)
            DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: timeout)
            openBrowser(SpotifyAuth.authorizeURL(clientID: id, redirectURI: SpotifyAuth.appLinkRedirectURI,
                                                 challenge: PKCE.challenge(for: verifier), state: state))
            return
        }
        let receiver = LoopbackReceiver()
        self.receiver = receiver
        var redirect = ""
        receiver.start(port: callbackPort, ready: { [weak self] port in
            guard let self = self, let port = port else { return }
            redirect = SpotifyAuth.redirectURI(port: port)
            self.openBrowser(SpotifyAuth.authorizeURL(clientID: id, redirectURI: redirect,
                                                      challenge: PKCE.challenge(for: verifier), state: state))
        }, result: { [weak self] result in
            guard let self = self, self.receiver === receiver else { return }
            self.receiver = nil
            switch result {
            case .failure(let error):
                self.finishSignIn(.failure(error))
            case .success(let fields):
                self.complete(fields, state: state, verifier: verifier, redirect: redirect, clientID: id)
            }
        })
    }

    /// A decal://spotify-callback link, as Spotify sends the browser back. False if Decal isn't waiting for one.
    @discardableResult
    func receiveLink(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "decal", url.host?.lowercased() == "spotify-callback", let waiting = pendingLink else { return false }
        dropPendingLink()
        var fields: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { fields[item.name] = item.value ?? "" }
        complete(fields, state: waiting.state, verifier: waiting.verifier, redirect: SpotifyAuth.appLinkRedirectURI, clientID: waiting.clientID)
        return true
    }

    /// Checks Spotify's answer belongs to this sign-in, and turns its code into tokens.
    private func complete(_ fields: [String: String], state: String, verifier: String, redirect: String, clientID id: String) {
        guard fields["state"] == state else { return finishSignIn(.failure(.stateMismatch)) }
        if let error = fields["error"] { return finishSignIn(.failure(.denied(error))) }
        guard let code = fields["code"], !code.isEmpty else { return finishSignIn(.failure(.denied("no code"))) }
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let tokens = try await SpotifyAuth.exchange(code: code, verifier: verifier, redirectURI: redirect,
                                                            clientID: id, transport: self.transport)
                await self.client.setClientID(id)
                await self.client.store(tokens)
                self.finishSignIn(.success(()))
            } catch let error as SpotifyAuthError {
                self.finishSignIn(.failure(error))
            } catch {
                self.finishSignIn(.failure(.offline))
            }
        }
    }

    private func dropPendingLink() {
        pendingLink?.timeout.cancel()
        pendingLink = nil
    }

    func cancelSignIn() {
        receiver?.cancel()
        if pendingLink != nil {
            dropPendingLink()
            finishSignIn(.failure(.cancelled))
        }
    }

    private func finishSignIn(_ result: Result<Void, SpotifyAuthError>) {
        let quietly = addingPermission, song = pendingLike
        addingPermission = false
        pendingLike = nil
        if quietly {
            switch result {
            case .success:
                likedChecked = nil
                if let like = song, playback?.id == like.id { setLiked(like.saved, song: like.id, afterAsking: true) }
                refreshNow()
            case .failure(.cancelled):
                break
            case .failure(let error):
                note(error.message)
            }
            return
        }
        switch result {
        case .success:
            isSignedIn = true
            failures = 0
            status = .nothingPlaying
            refreshNow()
        case .failure(.cancelled):
            status = isSignedIn ? .nothingPlaying : .signedOut(nil)
        case .failure(let error):
            status = isSignedIn ? .nothingPlaying : .signedOut(error.message)
        }
    }

    func signOut() {
        receiver?.cancel()
        receiver = nil
        dropPendingLink()
        timer?.invalidate()
        timer = nil
        isSignedIn = false
        Task { await client.signOut() }
        show(nil)
        forgetLastSong()
        status = clientID.trimmingCharacters(in: .whitespaces).isEmpty ? .needsSetup : .signedOut(nil)
    }

    private func clientIDChanged(from old: String) {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id != old.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        saveSettings()
        Task { await client.setClientID(id) }
        if isSignedIn {
            signOut() // a sign-in belongs to one Spotify app
        } else if status != .signingIn {
            status = id.isEmpty ? .needsSetup : .signedOut(nil)
        }
    }

    private func saveSettings() {
        let settings = Settings(clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines), returnAddress: returnAddress,
                                keepsLastSong: keepsLastSong)
        if let data = try? JSONEncoder().encode(settings) { try? data.write(to: settingsURL, options: .atomic) }
    }

    // MARK: Asking Spotify

    /// Whether anything can show what plays: a widget on screen, the full view or the screen saver.
    var isWanted: Bool {
        saverWatching || (!screensAway && (viewerOpen || (widgetsPresent && !widgetsHidden)))
    }

    /// Whether the Spotify app on this Mac has announced changes lately, so asking less often loses nothing.
    private var announcing: Bool { Date().timeIntervalSince(lastAnnouncement) < 600 }

    private func activityChanged() {
        if isWanted {
            refreshNow()
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    /// Asks Spotify now (or as soon as the ask under way has finished).
    func refreshNow() {
        guard isSignedIn, isWanted else { return }
        let wait = settleUntil.timeIntervalSinceNow
        if wait > 0 {
            // Just after a button: give Spotify's servers a moment, so the answer includes it.
            timer?.invalidate()
            let later = Timer(timeInterval: wait, repeats: false) { [weak self] _ in self?.refreshNow() }
            RunLoop.main.add(later, forMode: .common)
            timer = later
            return
        }
        if polling {
            pollAgain = true
            return
        }
        poll()
    }

    /// The Spotify app on this Mac says what changed. Its news shows at once: the play state and position of
    /// the song showing, or a new song's name (Spotify's servers fill in the rest, and the art, a moment later).
    @objc func spotifyAnnounced(_ notification: Notification) {
        lastAnnouncement = Date()
        let info = notification.userInfo ?? [:]
        let track = info["Track ID"] as? String ?? ""
        let state = info["Player State"] as? String
        var position = (info["Playback Position"] as? NSNumber)?.doubleValue
        if let shown = playback, let id = shown.id, track.hasSuffix(":" + id) {
            if let seconds = position, shown.durationMs > 0, seconds > shown.duration + 5 { position = nil } // not seconds after all
            if state == "Playing" || state == "Paused" {
                let moved = shown.moved(to: position ?? shown.progress(at: Date()), playing: state == "Playing")
                if moved != shown { playback = moved }
            }
        } else if isSignedIn, track.hasPrefix("spotify:track:"), state != "Stopped",
                  let name = info["Name"] as? String, !name.isEmpty {
            let id = String(track.dropFirst("spotify:track:".count))
            var length = (info["Duration"] as? NSNumber)?.doubleValue ?? 0 // milliseconds
            if length > 0 && length < 10_000 { length *= 1000 } // given in seconds after all
            if let seconds = position, length > 0, seconds > length / 1000 + 5 { position = nil }
            let song = Playback(kind: .track, id: id, title: name, artists: (info["Artist"] as? String).map { [$0] } ?? [],
                                album: info["Album"] as? String ?? "", artworkURL: nil, durationMs: Int(length),
                                progressMs: Int(((position ?? 0) * 1000).rounded()), isPlaying: state != "Paused", fetchedAt: Date())
            awaited = AwaitedSong(id: id, notID: nil, until: Date().addingTimeInterval(5))
            playback = song // the art stays until the new art arrives
            if liked != nil { liked = nil }
            checkLiked()
            if status != .playing && status != .offline { status = .playing }
            loadLyrics(for: song)
        }
        // Give Spotify's servers a moment to catch up with the app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refreshNow() }
    }

    // MARK: The buttons

    func refreshControlAvailability() {
        let available = remote.isAvailable
        if canControl != available { canControl = available }
    }

    /// A player button pressed: on a widget, in the full view, or in a menu.
    func press(_ button: PlayerButton) {
        switch button {
        case .previous: previous()
        case .playPause: playPause()
        case .next: next()
        case .like: toggleLike()
        }
    }

    /// What a player button is called now ("Pause", "Add to Liked Songs"…), and its symbol.
    func label(for button: PlayerButton) -> String { button.label(playing: playback?.isPlaying ?? false, liked: liked == true) }
    func symbol(for button: PlayerButton) -> String { button.symbol(playing: playback?.isPlaying ?? false, liked: liked == true) }
    /// The buttons a menu offers now, in order: the heart only for a song that can be liked.
    var menuButtons: [PlayerButton] { PlayerButton.menuOrder.filter { $0 != .like || canLike } }

    func playPause() { perform(.playPause) }
    func next() { perform(.next) }
    /// Back to the start of the song, or (in its first few seconds) to the one before, as Spotify does.
    func previous() { perform(.previous) }
    func seek(to seconds: TimeInterval) { perform(.seek(seconds)) }
    func seek(toFraction fraction: Double) {
        guard let shown = playback, shown.durationMs > 0 else { return }
        perform(.seek(min(max(fraction, 0), 1) * shown.duration))
    }

    func perform(_ wanted: PlayerCommand) {
        guard isConnected else { return }
        var command = wanted
        let now = Date()
        let idle = status == .nothingPlaying
        // Nothing playing: any button starts it up again (with nothing remembered, from wherever Spotify left off).
        if idle && (command == .playPause || playback == nil) { command = .play }
        if command == .previous, let shown = playback, shown.progress(at: now) > 3 { command = .seek(0) }
        refreshControlAvailability()
        guard remote.isAvailable else { return openSpotifyThenSend(command) }
        // Show the change at once; Spotify confirms it in a moment.
        if let shown = playback {
            switch command {
            case .playPause: playback = shown.moved(to: shown.progress(at: now), playing: !shown.isPlaying, at: now)
            case .play: playback = shown.moved(to: shown.progress(at: now), playing: true, at: now)
            case .seek(let seconds): playback = shown.moved(to: seconds, playing: shown.isPlaying, at: now)
            case .next, .previous: break // the new song shows when Spotify says what it is
            }
        }
        if command == .play && idle && playback != nil { status = .playing }
        presses += 1
        switch command {
        case .next, .previous:
            // Ask again soon, and keep asking until Spotify's servers have the new song.
            settleUntil = now.addingTimeInterval(0.3)
            awaited = AwaitedSong(id: nil, notID: playback?.id, until: now.addingTimeInterval(4))
        default:
            settleUntil = now.addingTimeInterval(1.0)
        }
        // Runs twice when macOS asks the user first: with `.asking`, then with their answer's outcome.
        remote.send(command) { [weak self] failure in
            guard let self = self else { return }
            if let failure = failure {
                self.note(failure.message)
                self.settleUntil = .distantPast // put back what's true straight away
            } else if self.controlNote == PlayerCommandFailure.asking.message {
                self.clearNote()
            }
            self.refreshNow()
        }
    }

    /// Opens the Spotify app and brings it forward (from the widget, when it has nothing to show yet).
    func openSpotify() {
        remote.openApp(activate: true) { [weak self] opened in
            if opened { self?.refreshControlAvailability() } else { self?.note("Spotify isn't installed on this Mac.") }
        }
    }

    /// A button pressed while the Spotify app is closed: open it (in the background) and, once it has
    /// started, pass the press on. A just-opened Spotify needs a moment, so it's tried a few times.
    private func openSpotifyThenSend(_ command: PlayerCommand) {
        note("Opening Spotify…")
        remote.openApp(activate: false) { [weak self] opened in
            guard let self = self else { return }
            guard opened else { return self.note("Spotify isn't installed on this Mac.") }
            self.refreshControlAvailability()
            DispatchQueue.main.asyncAfter(deadline: .now() + self.launchWait) { self.sendAfterOpening(command, triesLeft: 4) }
        }
    }

    private func sendAfterOpening(_ command: PlayerCommand, triesLeft: Int) {
        remote.send(command) { [weak self] failure in
            guard let self = self else { return }
            if let failure = failure, failure.isWorthRetrying, triesLeft > 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + self.launchWait) { self.sendAfterOpening(command, triesLeft: triesLeft - 1) }
                return
            }
            if let failure = failure {
                self.note(failure.message)
            } else {
                self.clearNote()
            }
            self.refreshControlAvailability()
            self.settleUntil = Date().addingTimeInterval(0.6)
            self.refreshNow()
        }
    }

    // MARK: Liked Songs

    /// Whether the song showing can go in Liked Songs: a Spotify song, not an episode, an ad or a file of your own.
    var canLike: Bool { isConnected && playback?.kind == .track && playback?.id != nil }

    /// The heart: puts the song showing in Liked Songs, or takes it out. With a sign-in from before Decal could like
    /// songs, the user is first asked (in the browser) to let Decal do it.
    func toggleLike() {
        guard canLike, let id = playback?.id, !liking else { return }
        liking = true
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let allowed = await self.client.allows(SpotifyAuth.libraryScopes)
            self.liking = false
            guard self.playback?.id == id else { return } // the song changed meanwhile
            let wanted = !(self.liked ?? false)
            if allowed { self.setLiked(wanted, song: id) } else { self.askToLike(id, saved: wanted) }
        }
    }

    /// Sign in again, which asks for Liked Songs too, then like (or unlike) the song. Pressing the heart again opens
    /// the page again.
    private func askToLike(_ id: String, saved: Bool) {
        note("To like songs, allow it on the Spotify page that opened.")
        startSignIn(quietly: true, then: (id, saved))
    }

    /// Shows the change at once, and puts it back if Spotify says no. `afterAsking`: the user has just allowed Liked
    /// Songs, so Spotify still saying the sign-in can't is reported, not asked about again (round and round).
    private func setLiked(_ saved: Bool, song id: String, afterAsking: Bool = false) {
        liking = true
        likeChanges += 1
        let before = liked
        if playback?.id == id { liked = saved }
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                try await self.client.setSaved(["spotify:track:\(id)"], saved)
                self.likedChecked = (id, Date())
                self.liking = false
            } catch {
                self.liking = false
                Self.log.error("Spotify didn't change Liked Songs: \(String(describing: error), privacy: .public)")
                if self.playback?.id == id { self.liked = before }
                if !afterAsking, case .forbidden(let reason)? = error as? SpotifyError, reason.lowercased().contains("scope") {
                    self.askToLike(id, saved: saved) // Spotify says the sign-in can't do this after all
                } else {
                    self.note(Self.likeTrouble(error))
                }
            }
        }
    }

    /// Asks Spotify whether the song showing is in Liked Songs: when it starts, then every half minute while it
    /// shows (it may be liked in Spotify itself), or now when `force`.
    private func checkLiked(force: Bool = false) {
        guard canLike, let id = playback?.id, !liking, isSignedIn else { return }
        if checkingLiked {
            // Skipping quickly: ask about the song showing once the answer on its way is in.
            checkLikedAgain = true
            return
        }
        if !force, let last = likedChecked, last.id == id, Date().timeIntervalSince(last.at) < 30 { return }
        checkingLiked = true
        let changesBefore = likeChanges
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer {
                self.checkingLiked = false
                if self.checkLikedAgain {
                    self.checkLikedAgain = false
                    self.checkLiked()
                }
            }
            guard await self.client.allows(SpotifyAuth.libraryScopes) else { return } // the heart stays unknown
            self.likedChecked = (id, Date())
            let saved: Bool?
            do {
                saved = try await self.client.areSaved(["spotify:track:\(id)"]).first
            } catch {
                Self.log.error("Couldn't ask Spotify about Liked Songs: \(String(describing: error), privacy: .public)")
                return
            }
            if saved == nil { Self.log.error("Spotify's answer about Liked Songs wasn't a list of yes or no") }
            // (Not after a like or unlike made meanwhile: this answer would undo it.)
            guard let saved = saved, self.playback?.id == id, !self.liking, self.likeChanges == changesBefore,
                  self.liked != saved else { return }
            self.liked = saved
        }
    }

    private static func likeTrouble(_ error: Error) -> String {
        switch error as? SpotifyError {
        case .forbidden(let reason)?: return reason.isEmpty ? "Spotify didn't let Decal change Liked Songs." : "Spotify refused: \(reason)"
        case .rateLimited?: return "Spotify is busy. Try again in a moment."
        case .signInEnded(let reason)?: return reason
        case .server(let code)?: return "Spotify didn't respond (\(code)). Try again."
        case .notSignedIn?: return "Sign in to Spotify first."
        case .offline?, nil: return "Couldn't reach Spotify. Try again."
        }
    }

    private func note(_ text: String) {
        controlNote = text
        noteTimer?.invalidate()
        noteTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in self?.controlNote = nil }
    }

    private func clearNote() {
        noteTimer?.invalidate()
        if controlNote != nil { controlNote = nil }
    }

    // MARK: The screen saver

    /// Decal's screen saver says it's showing: keep asking Spotify, and keep its copy current, until it stops saying so.
    func screenSaverIsShowing() {
        saverTimer?.invalidate()
        saverTimer = Timer.scheduledTimer(withTimeInterval: saverWatchWindow, repeats: false) { [weak self] _ in
            self?.saverWatching = false
        }
        if !saverWatching { saverWatching = true }
    }

    private func poll() {
        timer?.invalidate()
        timer = nil
        polling = true
        let pressesBefore = presses
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let outcome: Result<PlayerReply, Error>
            do {
                outcome = .success(try await self.client.currentPlayback())
            } catch {
                outcome = .failure(error)
            }
            self.polling = false
            guard self.isSignedIn else { return } // signed out meanwhile
            if self.presses != pressesBefore {
                // A button was pressed while this answer was on its way: it's out of date. Ask again.
                self.pollAgain = false
                self.refreshNow()
                return
            }
            if let wait = self.awaited, Date() < wait.until, Self.isStale(outcome, awaiting: wait) {
                // Spotify's servers haven't caught up with a skip yet: keep what's showing, and ask again shortly.
                self.pollAgain = false
                self.ask(after: 0.5)
                return
            }
            self.awaited = nil
            self.handle(outcome)
            self.onPollFinished?()
            if self.pollAgain {
                self.pollAgain = false
                self.refreshNow()
            } else {
                self.scheduleNext()
            }
        }
    }

    /// Whether an answer still shows the song before a skip.
    private static func isStale(_ outcome: Result<PlayerReply, Error>, awaiting wait: AwaitedSong) -> Bool {
        switch outcome {
        case .success(.playing(let now)):
            if let id = wait.id { return now.id != id }
            return now.id == wait.notID
        case .success(.nothing):
            return true
        case .failure:
            return false
        }
    }

    private func ask(after delay: TimeInterval) {
        timer?.invalidate()
        let later = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.refreshNow() }
        RunLoop.main.add(later, forMode: .common)
        timer = later
    }

    private func handle(_ outcome: Result<PlayerReply, Error>) {
        switch outcome {
        case .success(.nothing):
            failures = 0
            // The last song stays (paused) for the widget to show; an ad or a private session doesn't.
            if let last = playback, last.kind == .track || last.kind == .episode {
                if last.isPlaying { playback = last.moved(to: last.progress(at: Date()), playing: false) }
                rememberLastSong()
            } else {
                show(nil)
            }
            status = .nothingPlaying
            nextPollDelay = cadence.nothing * (announcing ? 3 : 1)
        case .success(.playing(let now)):
            failures = 0
            show(now)
            status = .playing
            nextPollDelay = (now.isPlaying ? cadence.playing : cadence.paused) * (announcing ? 3 : 1)
        case .failure(let error):
            switch error as? SpotifyError {
            case .notSignedIn?:
                isSignedIn = false
                show(nil)
                status = clientID.isEmpty ? .needsSetup : .signedOut(nil)
            case .signInEnded(let reason)?:
                isSignedIn = false
                show(nil)
                status = .signedOut(reason)
            case .rateLimited(let wait)?:
                nextPollDelay = max(wait, cadence.playing)
            case .forbidden(let message)?:
                show(nil)
                status = .problem(Self.explain(forbidden: message))
                nextPollDelay = 60
            case .server?, .offline?, nil:
                failures += 1
                nextPollDelay = min(60, 5 * pow(2, Double(failures - 1)))
                if var last = playback, last.isPlaying {
                    // Hold the last song where it got to, rather than let it run on unseen.
                    last.progressMs = Int(last.progress(at: Date()) * 1000)
                    last.isPlaying = false
                    last.fetchedAt = Date()
                    playback = last
                }
                status = .offline
            }
        }
    }

    private static func explain(forbidden message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("not registered") || lower.contains("user") {
            return "Spotify says this account isn't on your app's user list. Add it under User Management in the Spotify Developer Dashboard."
        }
        if lower.contains("premium") {
            return "Spotify says the app needs its owner to have Premium."
        }
        return message.isEmpty ? "Spotify refused (403). Check your app in the Spotify Developer Dashboard." : "Spotify refused: \(message)"
    }

    private func scheduleNext() {
        timer?.invalidate()
        timer = nil
        guard isSignedIn, isWanted else { return }
        let next = Timer(timeInterval: max(1, nextPollDelay), repeats: false) { [weak self] _ in self?.refreshNow() }
        next.tolerance = 0.5
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    // MARK: What is shown

    private func show(_ new: Playback?) {
        let old = playback
        if new != playback { playback = new }
        let sameSong = Self.sameSong(new, old)
        // A song first shown from the Spotify app's announcement gets its art once the servers name it.
        if !sameSong || new?.artworkURL != artworkShown { loadArtwork(new?.artworkURL, sameSong: sameSong) }
        if !sameSong {
            loadLyrics(for: new)
            if liked != nil { liked = nil }
        }
        checkLiked()
    }

    /// The same song or episode, by Spotify's id when both have one.
    private static func sameSong(_ a: Playback?, _ b: Playback?) -> Bool {
        guard let a = a, let b = b else { return a == nil && b == nil }
        if let first = a.id, let second = b.id { return a.kind == b.kind && first == second }
        return a.isSameItem(as: b)
    }

    /// Shows the art at `url`. The art showing stays up until the new art has arrived, so a skip cross-fades
    /// from one to the other instead of flashing an empty square.
    private func loadArtwork(_ url: URL?, sameSong: Bool = false) {
        guard let url = url else {
            // No art for this one (an ad, say); a song named early keeps the old art until its own arrives.
            if sameSong && artwork != nil { return }
            artworkShown = nil
            setArtwork(nil)
            return
        }
        artworkShown = url
        if let cached = artCache.object(forKey: url as NSURL) { return setArtwork(cached) }
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            let reply = try? await self.transport.send(request)
            guard self.artworkShown == url else { return } // the song changed meanwhile
            guard let reply = reply, reply.1.statusCode == 200, let image = NSImage(data: reply.0), image.isValid else {
                return self.setArtwork(nil)
            }
            self.artCache.setObject(image, forKey: url as NSURL)
            self.setArtwork(image)
        }
    }

    /// Shows `image` as the art, with its colors. New art is also kept on disk with the song, unless `remember` is off.
    private func setArtwork(_ image: NSImage?, remember: Bool = true) {
        artwork = image
        wash = ArtPalette.wash(image)
        palette = image.map { ArtPalette.from($0) } ?? .fallback
        if image != nil && remember { rememberLastSong() }
    }

    // MARK: The last song

    /// Keeps the song showing (and its art) on disk, so after a restart the widget can show it while
    /// nothing plays.
    private func rememberLastSong() {
        guard let song = playback, song.kind == .track || song.kind == .episode,
              let data = try? JSONEncoder().encode(song.moved(to: song.progress(at: Date()), playing: false)) else { return }
        try? data.write(to: lastSongURL, options: .atomic)
        if let jpeg = artwork?.jpegData(quality: 0.88) { try? jpeg.write(to: lastArtURL, options: .atomic) }
    }

    private func forgetLastSong() {
        try? FileManager.default.removeItem(at: lastSongURL)
        try? FileManager.default.removeItem(at: lastArtURL)
    }

    /// At launch: the last song, paused, until Spotify says what's playing.
    private func restoreLastSong() {
        guard let data = try? Data(contentsOf: lastSongURL), let song = try? JSONDecoder().decode(Playback.self, from: data) else { return }
        playback = song.moved(to: song.progress(at: Date()), playing: false)
        if let picture = NSImage(contentsOf: lastArtURL), picture.isValid {
            artworkShown = song.artworkURL
            setArtwork(picture, remember: false) // it's the copy on disk
        }
        loadLyrics(for: playback)
    }

    private func loadLyrics(for playback: Playback?) {
        guard let song = playback, song.kind == .track, !song.title.isEmpty else {
            lyricsKey = nil
            lyrics = .none
            return
        }
        let key = song.id ?? "\(song.title)|\(song.artist)|\(song.durationMs / 1000)"
        guard key != lyricsKey else { return } // already found, or on the way
        lyricsKey = key
        lyrics = .loading
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let found = await self.lyricsService.lyrics(key: key, title: song.title, artists: song.artists,
                                                        album: song.album, duration: song.duration)
            guard self.lyricsKey == key else { return }
            self.lyrics = .ready(found)
        }
    }
}
