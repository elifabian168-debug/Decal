import AppKit
import CoreServices
import os

/// What the player's buttons ask for.
enum PlayerCommand: Equatable {
    case playPause, next, previous
    /// Play (picking up where Spotify left off), never pause.
    case play
    /// Jump to this many seconds into the song.
    case seek(TimeInterval)
}

enum PlayerCommandFailure: Error, Equatable {
    /// The Spotify app isn't open on this Mac.
    case notRunning
    /// The user said no when macOS asked whether Decal may control Spotify.
    case notAllowed
    /// macOS is asking the user whether Decal may control Spotify. The press that asked goes through once they allow it.
    case asking
    /// No answer came in time, from Spotify or from macOS on its behalf.
    case noAnswer
    case failed(Int)

    var message: String {
        switch self {
        case .notRunning: return "Spotify didn't open. Open it, then try again."
        case .notAllowed: return "Decal isn't allowed to control Spotify. Allow it in System Settings › Privacy & Security › Automation."
        case .asking: return "macOS is asking whether Decal may control Spotify. Click Allow."
        case .noAnswer: return "Spotify didn't answer. Try again."
        case .failed(let code): return "Spotify didn't respond (\(code)). Try again."
        }
    }

    /// Whether trying again in a moment could help, as with a Spotify that's still starting up.
    var isWorthRetrying: Bool {
        switch self {
        case .notRunning, .noAnswer, .failed: return true
        case .notAllowed, .asking: return false
        }
    }
}

/// Sends the player's commands somewhere. Replaceable, so the self-test needs no Spotify.
protocol SpotifyRemoteControl: AnyObject {
    /// Whether commands can be sent now.
    var isAvailable: Bool { get }
    /// Sends `command`; `completion` runs on the main queue with nil on success. When macOS first has to ask the
    /// user, it runs with `.asking` straight away, then once more with the result when they've answered.
    func send(_ command: PlayerCommand, completion: @escaping (PlayerCommandFailure?) -> Void)
    /// Opens the Spotify app (in the background unless `activate`); false when it isn't installed.
    func openApp(activate: Bool, completion: @escaping (Bool) -> Void)
}

/// Plays, pauses, skips and seeks through the Spotify app on this Mac, with the Apple Events its scripting
/// dictionary offers. macOS asks once whether Decal may control Spotify. Sending never opens Spotify by itself;
/// the player opens it on purpose (`openApp`) when a button is pressed while it's closed.
///
/// Spotify is addressed by its running process, not by its bundle ID: macOS can keep a record of a Spotify that
/// quit before it finished starting, and then waits forever on that one when asked for "com.spotify.client".
/// Nothing here waits forever anyway: an answer that doesn't come in time is reported, and later presses go
/// out on a fresh line instead of queueing behind it.
final class SpotifyAppRemote: SpotifyRemoteControl {
    static let bundleID = "com.spotify.client"
    private static let log = Logger(subsystem: "dev.decal.Decal", category: "spotify-remote")
    /// errAEEventWouldRequireUserConsent: macOS would have to ask the user first.
    static let needsConsent: OSStatus = -1744

    /// Seconds to wait for an answer to a press. The user's answer to macOS's question isn't timed this way.
    var answerWait: TimeInterval = 8
    /// After this long without the user's answer, a press asks macOS again.
    var askWait: TimeInterval = 60
    /// The running Spotify app's process. Replaceable, like the next two, for the self-test.
    var findSpotify: () -> pid_t? = {
        NSRunningApplication.runningApplications(withBundleIdentifier: SpotifyAppRemote.bundleID)
            .first { !$0.isTerminated }?.processIdentifier
    }
    /// macOS's answer to "may Decal send this to that process?", asking the user (and waiting for them) if `ask`.
    var permission: (_ pid: pid_t, _ command: PlayerCommand, _ ask: Bool) -> OSStatus = SpotifyAppRemote.permission
    /// Sends the command, waiting until Spotify has taken it.
    var post: (_ command: PlayerCommand, _ pid: pid_t) -> PlayerCommandFailure? = SpotifyAppRemote.post

    /// Presses go out one at a time, in order.
    private var line = DispatchQueue(label: "dev.decal.spotify-remote")
    /// While macOS is asking the user: since when, and which ask it is. Main queue only.
    private var asking: (since: Date, id: Int)?
    private var asks = 0

    var isAvailable: Bool { findSpotify() != nil }

    func openApp(activate: Bool, completion: @escaping (Bool) -> Void) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else { return completion(false) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { running, error in
            DispatchQueue.main.async { completion(running != nil && error == nil) }
        }
    }

    func send(_ command: PlayerCommand, completion: @escaping (PlayerCommandFailure?) -> Void) {
        guard let pid = findSpotify() else { return completion(.notRunning) }
        if let asking = asking, Date().timeIntervalSince(asking.since) < askWait {
            return completion(.asking) // the press that asked goes through once they answer; this one doesn't wait
        }
        let press = Press(completion)
        let line = self.line
        let permission = self.permission, post = self.post
        line.async {
            let failure = Self.deliver(command, to: pid, asking: false, permission: permission, post: post)
            DispatchQueue.main.async { [weak self] in
                guard press.stage == .onLine else { return } // given up on already
                if failure == .asking, let self = self { self.ask(command, of: pid, for: press) } else { press.finish(failure) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + answerWait) { [weak self] in
            guard press.stage == .onLine else { return }
            Self.log.error("No answer to \(String(describing: command), privacy: .public) in time; later presses go out on a fresh line")
            if let self = self, self.line === line { self.line = DispatchQueue(label: "dev.decal.spotify-remote") }
            press.finish(.noAnswer)
        }
    }

    /// macOS has to ask the user first: ask, and send the press once they allow it. That takes as long as they
    /// take, so it waits off the line, and presses in the meantime are told that macOS is asking.
    private func ask(_ command: PlayerCommand, of pid: pid_t, for press: Press) {
        asks += 1
        let id = asks
        asking = (Date(), id)
        press.tell(.asking)
        let permission = self.permission, post = self.post
        DispatchQueue.global(qos: .userInitiated).async {
            let failure = Self.deliver(command, to: pid, asking: true, permission: permission, post: post)
            DispatchQueue.main.async { [weak self] in
                if self?.asking?.id == id { self?.asking = nil }
                press.finish(failure)
            }
        }
    }

    /// Asks macOS whether Decal may send `command` (and the user too, if `asking`), then sends it.
    private static func deliver(_ command: PlayerCommand, to pid: pid_t, asking: Bool,
                                permission: (pid_t, PlayerCommand, Bool) -> OSStatus,
                                post: (PlayerCommand, pid_t) -> PlayerCommandFailure?) -> PlayerCommandFailure? {
        let answer = permission(pid, command, asking)
        switch answer {
        case noErr:
            return post(command, pid)
        case needsConsent:
            return .asking
        case OSStatus(errAEEventNotPermitted):
            log.notice("Not allowed to control Spotify")
            return .notAllowed
        case OSStatus(procNotFound):
            return .notRunning
        default:
            log.notice("macOS answered \(answer) about controlling Spotify; sending anyway")
            return post(command, pid) // let the event itself report anything else
        }
    }

    /// macOS's answer to whether Decal may send `command` to the process `pid`.
    static func permission(_ pid: pid_t, _ command: PlayerCommand, _ ask: Bool) -> OSStatus {
        let event = appleEvent(for: command, to: pid)
        guard let address = NSAppleEventDescriptor(processIdentifier: pid).aeDesc else { return OSStatus(procNotFound) }
        return AEDeterminePermissionToAutomateTarget(address, event.eventClass, event.eventID, ask)
    }

    /// Sends `command` to the process `pid` and waits for its reply.
    static func post(_ command: PlayerCommand, _ pid: pid_t) -> PlayerCommandFailure? {
        do {
            _ = try appleEvent(for: command, to: pid).sendEvent(options: [.waitForReply, .neverInteract], timeout: 5)
            return nil
        } catch let error as NSError {
            log.error("Spotify didn't take \(String(describing: command), privacy: .public): \(error.code)")
            switch error.code {
            case Int(procNotFound): return .notRunning
            case Int(errAEEventNotPermitted): return .notAllowed
            case Int(errAETimeout): return .noAnswer
            default: return .failed(error.code)
            }
        }
    }

    /// A four-letter Apple Event code ("spfy").
    static func code(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }

    /// The Apple Event for `command`, addressed to the process `pid` (from Spotify.sdef: "spfy" plus "PlPs",
    /// "Next" or "Prev"; seeking sets the application's "player position" property, "pPos", in seconds).
    static func appleEvent(for command: PlayerCommand, to pid: pid_t) -> NSAppleEventDescriptor {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        func event(_ eventClass: String, _ id: String) -> NSAppleEventDescriptor {
            NSAppleEventDescriptor(eventClass: code(eventClass), eventID: code(id), targetDescriptor: target,
                                   returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        }
        switch command {
        case .playPause: return event("spfy", "PlPs")
        case .play: return event("spfy", "Play")
        case .next: return event("spfy", "Next")
        case .previous: return event("spfy", "Prev")
        case .seek(let seconds):
            let set = event("core", "setd")
            let property = NSAppleEventDescriptor.record()
            property.setDescriptor(NSAppleEventDescriptor(typeCode: code("prop")), forKeyword: code("want"))
            property.setDescriptor(NSAppleEventDescriptor(enumCode: code("prop")), forKeyword: code("form"))
            property.setDescriptor(NSAppleEventDescriptor(typeCode: code("pPos")), forKeyword: code("seld"))
            property.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: code("from"))
            set.setParam(property.coerce(toDescriptorType: code("obj ")) ?? property, forKeyword: code("----"))
            set.setParam(NSAppleEventDescriptor(double: max(0, seconds)), forKeyword: code("data"))
            return set
        }
    }

    /// A press on its way. It finishes once; while macOS asks the user, it says so first. Main queue only.
    private final class Press {
        enum Stage { case onLine, asking, finished }
        private(set) var stage = Stage.onLine
        private let completion: (PlayerCommandFailure?) -> Void

        init(_ completion: @escaping (PlayerCommandFailure?) -> Void) { self.completion = completion }

        func tell(_ news: PlayerCommandFailure) {
            guard stage == .onLine else { return }
            stage = .asking
            completion(news)
        }

        func finish(_ failure: PlayerCommandFailure?) {
            guard stage != .finished else { return }
            stage = .finished
            completion(failure)
        }
    }
}
