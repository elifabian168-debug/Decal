import AppKit
import CoreServices

/// What the player's buttons ask for.
enum PlayerCommand: Equatable {
    case playPause, next, previous
    /// Jump to this many seconds into the song.
    case seek(TimeInterval)
}

enum PlayerCommandFailure: Error, Equatable {
    /// The Spotify app isn't open on this Mac.
    case notRunning
    /// The user said no when macOS asked whether Decal may control Spotify.
    case notAllowed
    case failed(Int)

    var message: String {
        switch self {
        case .notRunning: return "Open Spotify on this Mac to use these buttons."
        case .notAllowed: return "Decal isn't allowed to control Spotify. Allow it in System Settings › Privacy & Security › Automation."
        case .failed(let code): return "Spotify didn't respond (\(code)). Try again."
        }
    }
}

/// Sends the player's commands somewhere. Replaceable, so the self-test needs no Spotify.
protocol SpotifyRemoteControl: AnyObject {
    /// Whether commands can be sent now.
    var isAvailable: Bool { get }
    /// Sends `command`; `completion` runs on the main queue with nil on success.
    func send(_ command: PlayerCommand, completion: @escaping (PlayerCommandFailure?) -> Void)
}

/// Plays, pauses, skips and seeks through the Spotify app on this Mac, with the Apple Events its
/// scripting dictionary offers. macOS asks once whether Decal may control Spotify. It never opens
/// Spotify: with Spotify closed, the buttons say so instead.
final class SpotifyAppRemote: SpotifyRemoteControl {
    static let bundleID = "com.spotify.client"
    private let queue = DispatchQueue(label: "dev.decal.spotify-remote")

    var isAvailable: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty }

    func send(_ command: PlayerCommand, completion: @escaping (PlayerCommandFailure?) -> Void) {
        guard isAvailable else { return completion(.notRunning) }
        queue.async {
            let failure = Self.deliver(command)
            DispatchQueue.main.async { completion(failure) }
        }
    }

    /// A four-letter Apple Event code ("spfy").
    static func code(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }

    /// The Apple Event for `command`, addressed to Spotify (from Spotify.sdef: "spfy" plus "PlPs", "Next" or
    /// "Prev"; seeking sets the application's "player position" property, "pPos", in seconds).
    static func appleEvent(for command: PlayerCommand) -> NSAppleEventDescriptor {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        func event(_ eventClass: String, _ id: String) -> NSAppleEventDescriptor {
            NSAppleEventDescriptor(eventClass: code(eventClass), eventID: code(id), targetDescriptor: target,
                                   returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        }
        switch command {
        case .playPause: return event("spfy", "PlPs")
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

    private static func deliver(_ command: PlayerCommand) -> PlayerCommandFailure? {
        let event = appleEvent(for: command)
        // Asks the user the first time (this waits for the answer, off the main thread).
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        if let address = target.aeDesc {
            let permission = AEDeterminePermissionToAutomateTarget(address, event.eventClass, event.eventID, true)
            switch permission {
            case noErr: break
            case OSStatus(procNotFound): return .notRunning
            case OSStatus(errAEEventNotPermitted): return .notAllowed
            default: break // let the event itself report anything else
            }
        }
        do {
            _ = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 5)
            return nil
        } catch let error as NSError {
            switch error.code {
            case Int(procNotFound): return .notRunning
            case Int(errAEEventNotPermitted): return .notAllowed
            default: return .failed(error.code)
            }
        }
    }
}
