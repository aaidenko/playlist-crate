import CryptoKit
import Foundation

public struct SpotifyGrant: Codable, Sendable {
    private let access_token: String
    private let refresh_token: String?
    private let expires_in: Double
    public var accessToken: String { access_token }
    public var refreshToken: String? { refresh_token }
    public var lifetime: Double { expires_in }
}

public struct SpotifyAuthorization: Sendable {
    public static let redirect = "http://127.0.0.1:48731/callback"
    public let state = Self.randomToken()
    public let verifier = Self.randomToken()
    public let clientID: String

    public init(clientID: String) { self.clientID = clientID }

    public var url: URL {
        var url = URLComponents(string: "https://accounts.spotify.com/authorize")!
        url.queryItems = formItems([
            "client_id": clientID,
            "response_type": "code",
            "redirect_uri": Self.redirect,
            "state": state,
            "scope": "playlist-read-private playlist-read-collaborative",
            "code_challenge_method": "S256",
            "code_challenge": Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        ])
        return url.url!
    }

    public func exchange(code: String) async throws -> SpotifyGrant {
        try await SpotifyService.grant([
            "client_id": clientID, "code": code, "code_verifier": verifier,
            "grant_type": "authorization_code", "redirect_uri": Self.redirect
        ])
    }

    private static func randomToken() -> String {
        base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

public enum SpotifyService {
    private struct Heading: Decodable { let name: String }

    private struct Page: Decodable {
        struct Entry: Decodable {
            struct Recording: Decodable {
                struct Artist: Decodable { let name: String? }
                struct Identifiers: Decodable { let isrc: String? }
                struct Original: Decodable { let id: String? }
                let id: String?
                let name: String?
                let type: String?
                let artists: [Artist]?
                let duration_ms: Double?
                let external_ids: Identifiers?
                let linked_from: Original?

                var track: Track? {
                    guard type == "track", let name, !name.isEmpty else { return nil }
                    let identifier = linked_from?.id ?? id
                    return Track(title: name, artist: artists?.compactMap(\.name).joined(separator: ", ") ?? "",
                                 duration: duration_ms.flatMap { $0 > 0 ? $0 / 1000 : nil },
                                 spotifyID: identifier.flatMap { validSpotifyID($0) ? $0 : nil },
                                 isrc: external_ids?.isrc)
                }
            }
            let item: Recording?
            let track: Recording?
        }

        let items: [Entry]
        let next: URL?
    }

    public static func refresh(clientID: String, token: String) async throws -> SpotifyGrant {
        try await grant(["client_id": clientID, "grant_type": "refresh_token", "refresh_token": token])
    }

    static func grant(_ fields: [String: String]) async throws -> SpotifyGrant {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = formItems(fields)
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        return try await requestJSON(request, service: "Spotify sign-in")
    }

    public static func playlist(id: String, token: String, session: URLSession = .shared) async throws -> Playlist {
        guard validSpotifyID(id) else { throw CrateError("This Spotify playlist ID is invalid.") }
        let path = "/v1/playlists/\(id)"
        let root = "https://api.spotify.com" + path
        let title: Heading = try await get(URL(string: root + "?fields=name")!, token: token, session: session)
        var next = URL(string: root + "/items?limit=100")
        var visited = Set<URL>()
        var tracks: [Track] = []
        while let url = next {
            guard url.scheme == "https", url.host == "api.spotify.com", url.port == nil, url.path == path + "/items",
                  visited.insert(url).inserted
            else { throw CrateError("Spotify returned an invalid next page.") }
            let page: Page = try await get(url, token: token, session: session)
            tracks += page.items.compactMap { ($0.item ?? $0.track)?.track }
            next = page.next
        }
        return Playlist(id: "spotify:" + id, name: title.name, spotifyID: id, tracks: tracks)
    }

    private static func get<T: Decodable>(_ url: URL, token: String, session: URLSession) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return try await requestJSON(request, service: "Spotify", session: session)
    }
}

public struct YouTubeCandidate: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let channel: String
    public let matchesArtistChannel: Bool

    public var url: URL {
        var url = URLComponents(string: "https://www.youtube.com/watch")!
        url.queryItems = [URLQueryItem(name: "v", value: id)]
        return url.url!
    }
}

public enum YouTubeService {
    private struct Search: Decodable {
        struct Result: Decodable {
            struct ID: Decodable { let videoId: String? }
            struct Snippet: Decodable { let title: String; let channelTitle: String }
            let id: ID
            let snippet: Snippet
        }
        let items: [Result]
    }

    public static func find(_ track: Track, key: String) async throws -> [YouTubeCandidate] {
        let artist = normalized(track.artist)
        let title = normalized(track.title)
        guard !title.isEmpty else { return [] }
        var url = URLComponents(string: "https://www.googleapis.com/youtube/v3/search")!
        url.queryItems = formItems([
            "part": "snippet", "type": "video", "maxResults": "8",
            "q": "\(track.artist) \(track.title) official audio",
            "fields": "items(id/videoId,snippet(title,channelTitle))"
        ])
        var request = URLRequest(url: url.url!)
        request.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        let response: Search = try await requestJSON(request, service: "YouTube")
        return response.items.compactMap { result in
            guard let id = result.id.videoId,
                  id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil,
                  normalized(result.snippet.title).contains(title)
            else { return nil }
            let channel = normalized(result.snippet.channelTitle)
            let likely = !artist.isEmpty && [artist, artist + " topic", artist + " official", artist + " vevo"].contains(channel)
            let titleMatchesArtist = !artist.isEmpty && normalized(result.snippet.title).contains(artist)
            guard likely || titleMatchesArtist else { return nil }
            return YouTubeCandidate(id: id, title: result.snippet.title, channel: result.snippet.channelTitle, matchesArtistChannel: likely)
        }
        .sorted { $0.matchesArtistChannel && !$1.matchesArtistChannel }
    }
}

private func formItems(_ fields: [String: String]) -> [URLQueryItem] {
    fields.keys.sorted().map { URLQueryItem(name: $0, value: fields[$0]) }
}

private func requestJSON<T: Decodable>(_ request: URLRequest, service: String,
                                        session: URLSession = .shared) async throws -> T {
    var request = request
    request.timeoutInterval = 30
    let (data, response) = try await session.data(for: request)
    switch (response as? HTTPURLResponse)?.statusCode {
    case 200:
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw CrateError("\(service) returned a response Playlist Crate could not read.") }
    case 400, 401:
        throw CrateError("\(service) could not authorize this request. Check the setup or sign in again.")
    case 403:
        throw CrateError("\(service) denied access. Check playlist visibility, app access, or the API quota.")
    case 404:
        throw CrateError("\(service) could not find that playlist or resource.")
    case 429:
        throw CrateError("\(service) has temporarily limited requests. Try again later.")
    default:
        throw CrateError("\(service) is currently unavailable. Try again in a moment.")
    }
}
