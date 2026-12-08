import Foundation

enum PlayerReply: Equatable {
    /// Something is loaded, playing or paused.
    case playing(Playback)
    /// Nothing is playing, on any device.
    case nothing
}

enum SpotifyError: Error, Equatable {
    case notSignedIn
    /// The sign-in can't be renewed: sign in again.
    case signInEnded(String)
    case rateLimited(TimeInterval)
    case offline
    /// Spotify refused, typically because the account isn't on the app's user list.
    case forbidden(String)
    case server(Int)
}

/// Talks to the Spotify Web API for one signed-in account: renews the access token when it runs out,
/// reads what is playing, and puts songs in Liked Songs (or takes them out).
actor SpotifyClient {
    static let playerEndpoint = URL(string: "https://api.spotify.com/v1/me/player?additional_types=episode")!
    /// The user's library (Liked Songs, for tracks). Since February 2026 it takes Spotify URIs, up to 40 at once.
    static let libraryEndpoint = URL(string: "https://api.spotify.com/v1/me/library")!

    private let transport: HTTPTransport
    private let vault: TokenVault
    private(set) var tokens: SpotifyTokens?
    private var clientID: String

    init(transport: HTTPTransport, vault: TokenVault, tokens: SpotifyTokens?, clientID: String) {
        self.transport = transport
        self.vault = vault
        self.tokens = tokens
        self.clientID = clientID
    }

    func setClientID(_ id: String) { clientID = id }

    func store(_ new: SpotifyTokens) {
        tokens = new
        if let data = try? JSONEncoder().encode(new) { vault.save(data) }
    }

    func signOut() {
        tokens = nil
        vault.delete()
    }

    /// Whether the sign-in includes all of `scopes`.
    func allows(_ scopes: [String]) -> Bool {
        guard let granted = tokens?.scope.split(separator: " ").map(String.init) else { return false }
        return scopes.allSatisfy(granted.contains)
    }

    /// What is playing now. Throws a SpotifyError.
    func currentPlayback() async throws -> PlayerReply {
        var request = URLRequest(url: Self.playerEndpoint)
        request.timeoutInterval = 15
        let (data, response) = try await authorized(request)
        try Self.check(response, data)
        return response.statusCode == 200 ? Self.parse(data, fetchedAt: Date()) : .nothing // 202 or 204: nothing playing
    }

    /// Whether each of `uris` ("spotify:track:…") is in the user's library, in the same order. Throws a SpotifyError.
    func areSaved(_ uris: [String]) async throws -> [Bool] {
        let (data, response) = try await authorized(Self.libraryRequest("GET", uris, path: "contains"))
        try Self.check(response, data)
        return (try? JSONSerialization.jsonObject(with: data)) as? [Bool] ?? []
    }

    /// Puts `uris` in the user's library (a song: in Liked Songs), or takes them out. Throws a SpotifyError.
    func setSaved(_ uris: [String], _ saved: Bool) async throws {
        let (data, response) = try await authorized(Self.libraryRequest(saved ? "PUT" : "DELETE", uris))
        try Self.check(response, data)
    }

    private static func libraryRequest(_ method: String, _ uris: [String], path: String? = nil) -> URLRequest {
        var parts = URLComponents(url: path.map { libraryEndpoint.appendingPathComponent($0) } ?? libraryEndpoint,
                                  resolvingAgainstBaseURL: false)!
        // As in Spotify's own examples: each URI's colons encoded (spotify%3Atrack%3A…), the commas between them not.
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        parts.percentEncodedQuery = "uris=" + uris.map { $0.addingPercentEncoding(withAllowedCharacters: plain) ?? $0 }.joined(separator: ",")
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.timeoutInterval = 15
        return request
    }

    /// Throws the SpotifyError for an answer that isn't a success.
    private static func check(_ response: HTTPURLResponse, _ data: Data) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401: throw SpotifyError.signInEnded("Spotify didn't accept the sign-in. Sign in again.")
        case 403: throw SpotifyError.forbidden(errorMessage(data) ?? "")
        case 429: throw SpotifyError.rateLimited(retryAfter(response))
        default: throw SpotifyError.server(response.statusCode)
        }
    }

    /// Sends a request with a valid access token, renewing it first if it has run out, and once more
    /// if Spotify says it is no longer good.
    private func authorized(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let current = tokens else { throw SpotifyError.notSignedIn }
        if current.isExpired() { try await renew() }
        let first = try await send(request, token: tokens?.accessToken)
        guard first.1.statusCode == 401 else { return first }
        try await renew()
        return try await send(request, token: tokens?.accessToken)
    }

    private func renew() async throws {
        guard let current = tokens else { throw SpotifyError.notSignedIn }
        guard !clientID.isEmpty else { throw SpotifyError.signInEnded("Enter the Client ID again, then sign in.") }
        do {
            store(try await SpotifyAuth.refresh(current, clientID: clientID, transport: transport))
        } catch SpotifyAuthError.invalidGrant {
            signOut()
            throw SpotifyError.signInEnded("Spotify ended the sign-in (sign-ins last about six months). Sign in again.")
        } catch SpotifyAuthError.offline {
            throw SpotifyError.offline
        } catch SpotifyAuthError.badResponse(let status) {
            if status == 400 || status == 401 {
                signOut()
                throw SpotifyError.signInEnded("Spotify didn't accept the sign-in. Check the Client ID and sign in again.")
            }
            throw SpotifyError.server(status)
        }
    }

    private func send(_ request: URLRequest, token: String?) async throws -> (Data, HTTPURLResponse) {
        var signed = request
        if let token = token { signed.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        do {
            return try await transport.send(signed)
        } catch {
            throw SpotifyError.offline
        }
    }

    // MARK: Reading Spotify's answer

    static func parse(_ data: Data, fetchedAt: Date) -> PlayerReply {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .nothing }
        let type = json["currently_playing_type"] as? String ?? "unknown"
        let isPlaying = json["is_playing"] as? Bool ?? false
        let progress = (json["progress_ms"] as? NSNumber)?.intValue ?? 0
        let item = json["item"] as? [String: Any]
        let duration = (item?["duration_ms"] as? NSNumber)?.intValue ?? 0

        func names(_ list: Any?) -> [String] {
            (list as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
        }

        switch (type, item) {
        case ("track", let item?):
            let album = item["album"] as? [String: Any]
            return .playing(Playback(kind: .track, id: item["id"] as? String, title: item["name"] as? String ?? "",
                                     artists: names(item["artists"]), album: album?["name"] as? String ?? "",
                                     artworkURL: largestImage(album?["images"]), durationMs: duration, progressMs: progress,
                                     isPlaying: isPlaying, fetchedAt: fetchedAt))
        case ("episode", let item?):
            let show = item["show"] as? [String: Any]
            let showName = show?["name"] as? String ?? ""
            return .playing(Playback(kind: .episode, id: item["id"] as? String, title: item["name"] as? String ?? "",
                                     artists: showName.isEmpty ? [] : [showName], album: show?["publisher"] as? String ?? "",
                                     artworkURL: largestImage(item["images"]) ?? largestImage(show?["images"]),
                                     durationMs: duration, progressMs: progress, isPlaying: isPlaying, fetchedAt: fetchedAt))
        case ("ad", _):
            return .playing(Playback(kind: .ad, id: nil, title: "Advertisement", artists: ["Spotify"], album: "",
                                     artworkURL: nil, durationMs: duration, progressMs: progress, isPlaying: isPlaying, fetchedAt: fetchedAt))
        default:
            // Something Spotify won't describe (a private session, say), or nothing at all.
            guard isPlaying else { return .nothing }
            return .playing(Playback(kind: .unknown, id: nil, title: "Playing on Spotify", artists: [], album: "",
                                     artworkURL: nil, durationMs: 0, progressMs: 0, isPlaying: true, fetchedAt: fetchedAt))
        }
    }

    private static func largestImage(_ list: Any?) -> URL? {
        let images = list as? [[String: Any]] ?? []
        let best = images.max { (($0["width"] as? NSNumber)?.intValue ?? 0) < (($1["width"] as? NSNumber)?.intValue ?? 0) }
        return (best?["url"] as? String).flatMap(URL.init(string:))
    }

    private static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval {
        let header = response.value(forHTTPHeaderField: "Retry-After") ?? ""
        return min(max(Double(header.trimmingCharacters(in: .whitespaces)) ?? 30, 1), 3600)
    }

    private static func errorMessage(_ data: Data) -> String? {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (json?["error"] as? [String: Any])?["message"] as? String ?? json?["error_description"] as? String
    }
}
