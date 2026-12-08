import CryptoKit
import Foundation
import Network
import Security

/// A Spotify sign-in: a short-lived access token, and the refresh token that gets new ones.
struct SpotifyTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var scope: String

    func isExpired(at date: Date = Date()) -> Bool { date >= expiresAt }
}

enum SpotifyAuthError: Error, Equatable {
    case listenerFailed
    case timedOut
    case cancelled
    case stateMismatch
    case denied(String)
    case invalidGrant
    case badResponse(Int)
    case offline

    var message: String {
        switch self {
        case .listenerFailed:
            return "Decal couldn't listen for Spotify's reply on port \(SpotifyAuth.callbackPort): another app may be using it. Quit it, or try again in a minute."
        case .timedOut: return "Signing in took too long. Try again."
        case .cancelled: return "Signing in was cancelled."
        case .stateMismatch: return "Spotify's reply didn't belong to this sign-in. Try again."
        case .denied(let reason):
            return reason == "access_denied" ? "Spotify sign-in was declined." : "Spotify said: \(reason)."
        case .invalidGrant: return "Spotify ended the sign-in. Sign in again."
        case .badResponse(let status):
            return "Spotify refused the sign-in (\(status)). Check the Client ID, and that the Redirect URI chosen in Decal is saved in your Spotify app."
        case .offline: return "Couldn't reach Spotify. Check the internet connection."
        }
    }
}

/// Proof Key for Code Exchange: the sign-in carries a hash of a secret made up on the spot, and only
/// the holder of that secret can turn the answer into tokens. No client secret is needed.
enum PKCE {
    /// A fresh secret: 64 random bytes, as 86 URL-safe characters (the standard allows 43 to 128).
    static func makeVerifier() -> String { base64URL(randomBytes(64)) }

    /// A fresh value that ties Spotify's reply to this sign-in.
    static func makeState() -> String { base64URL(randomBytes(16)) }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        }
        return Data(bytes)
    }
}

enum SpotifyAuth {
    static let authorizeEndpoint = URL(string: "https://accounts.spotify.com/authorize")!
    static let tokenEndpoint = URL(string: "https://accounts.spotify.com/api/token")!
    /// What is playing and the state of playback (read only), and Liked Songs (`libraryScopes`).
    static let scopes = ["user-read-currently-playing", "user-read-playback-state"] + libraryScopes
    /// Whether a song is in Liked Songs, and putting it in or taking it out. Sign-ins from before Decal had the
    /// heart button lack these; liking a song asks for them then.
    static let libraryScopes = ["user-library-read", "user-library-modify"]
    /// The port Decal listens on for Spotify's answer. Spotify's dashboard wants the port spelled out, so it is
    /// fixed, and part of the redirect URI to register.
    static let callbackPort: UInt16 = 43821
    /// What to add as a redirect URI in the Spotify Developer Dashboard (exactly this).
    static let dashboardRedirectURI = "http://127.0.0.1:43821/callback"
    /// The other choice: a decal:// link, which the browser hands to Decal (as Spotify's own iOS guide does).
    static let appLinkRedirectURI = "decal://spotify-callback"

    static func redirectURI(port: UInt16) -> String { "http://127.0.0.1:\(port)/callback" }

    static func authorizeURL(clientID: String, redirectURI: String, challenge: String, state: String) -> URL {
        var components = URLComponents(url: authorizeEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
        ]
        return components.url!
    }

    /// Turns the code from Spotify's reply into tokens.
    static func exchange(code: String, verifier: String, redirectURI: String, clientID: String,
                         transport: HTTPTransport, now: Date = Date()) async throws -> SpotifyTokens {
        let fields = [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirectURI),
                      ("client_id", clientID), ("code_verifier", verifier)]
        return try await requestTokens(fields, renewing: nil, transport: transport, now: now)
    }

    /// Gets a new access token. Spotify may hand back a new refresh token too; otherwise the old one stays.
    static func refresh(_ tokens: SpotifyTokens, clientID: String, transport: HTTPTransport, now: Date = Date()) async throws -> SpotifyTokens {
        let fields = [("grant_type", "refresh_token"), ("refresh_token", tokens.refreshToken), ("client_id", clientID)]
        return try await requestTokens(fields, renewing: tokens, transport: transport, now: now)
    }

    /// `renewing`: the tokens being renewed. Their refresh token and permissions carry over when Spotify's answer
    /// doesn't name new ones (a new sign-in without them gets what it asked for).
    private static func requestTokens(_ fields: [(String, String)], renewing previous: SpotifyTokens?,
                                      transport: HTTPTransport, now: Date) async throws -> SpotifyTokens {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = HTTPForm.body(fields)
        let reply: (Data, HTTPURLResponse)
        do {
            reply = try await transport.send(request)
        } catch {
            throw SpotifyAuthError.offline
        }
        let json = (try? JSONSerialization.jsonObject(with: reply.0)) as? [String: Any] ?? [:]
        guard reply.1.statusCode == 200 else {
            if json["error"] as? String == "invalid_grant" { throw SpotifyAuthError.invalidGrant }
            throw SpotifyAuthError.badResponse(reply.1.statusCode)
        }
        guard let access = json["access_token"] as? String,
              let refresh = (json["refresh_token"] as? String) ?? previous?.refreshToken else {
            throw SpotifyAuthError.badResponse(reply.1.statusCode)
        }
        let lifetime = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        return SpotifyTokens(accessToken: access, refreshToken: refresh,
                             expiresAt: now.addingTimeInterval(max(60, lifetime - 60)), // renew a minute early
                             scope: json["scope"] as? String ?? previous?.scope ?? scopes.joined(separator: " "))
    }
}

/// Waits for the browser to come back from Spotify's sign-in page to http://127.0.0.1:PORT/callback.
/// Only this Mac can reach it, it takes one answer, and it gives up after five minutes.
final class LoopbackReceiver {
    private var listener: NWListener?
    private var finished = false
    private var onResult: ((Result<[String: String], SpotifyAuthError>) -> Void)?
    var timeout: TimeInterval = 300

    /// Listens on `port` (nil: any free port). `ready` gets the port being listened on (nil if listening
    /// failed); `result` gets the fields of Spotify's reply (code and state, or error and state).
    func start(port: UInt16? = nil, ready: @escaping (UInt16?) -> Void,
               result: @escaping (Result<[String: String], SpotifyAuthError>) -> Void) {
        onResult = result
        let parameters = NWParameters.tcp
        let local: NWEndpoint.Port = port.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: local)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true // a second try straight after the first still gets the port
        guard let listener = try? NWListener(using: parameters) else {
            ready(nil)
            finish(.failure(.listenerFailed))
            return
        }
        self.listener = listener
        var announced = false
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard !announced else { return }
                announced = true
                ready(listener.port?.rawValue)
            case .failed:
                if !announced {
                    announced = true
                    ready(nil)
                }
                self?.finish(.failure(.listenerFailed))
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        listener.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(.failure(.timedOut)) }
    }

    func cancel() { finish(.failure(.cancelled)) }

    private func finish(_ result: Result<[String: String], SpotifyAuthError>) {
        guard !finished else { return }
        finished = true
        listener?.cancel()
        listener = nil
        let callback = onResult
        onResult = nil
        callback?(result)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let target = request.components(separatedBy: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let parts = URLComponents(string: "http://127.0.0.1" + target)
            var fields: [String: String] = [:]
            for item in parts?.queryItems ?? [] { fields[item.name] = item.value ?? "" }
            let isAnswer = parts?.path == "/callback" && (fields["code"] != nil || fields["error"] != nil)
            Self.reply(connection, found: isAnswer, signedIn: fields["code"] != nil)
            if isAnswer { self?.finish(.success(fields)) }
        }
    }

    private static func reply(_ connection: NWConnection, found: Bool, signedIn: Bool) {
        let message = signedIn
            ? "You're signed in to Spotify. You can close this tab and go back to Decal."
            : "Signing in to Spotify didn't finish. Go back to Decal to try again."
        let body = found ? """
            <!doctype html><html><head><meta charset="utf-8"><title>Decal</title></head>
            <body style="font: 17px -apple-system, sans-serif; display: grid; place-items: center; height: 90vh; margin: 0">
            <p>\(message)</p></body></html>
            """ : "Not found"
        let head = "HTTP/1.1 \(found ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
