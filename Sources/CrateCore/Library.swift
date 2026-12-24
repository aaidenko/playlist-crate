import CSQLite
import CryptoKit
import Foundation

public struct Track: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var duration: Double?
    public var spotifyID: String?
    public var isrc: String?

    public init(title: String, artist: String, duration: Double? = nil, spotifyID: String? = nil, isrc: String? = nil) {
        self.title = title
        self.artist = artist
        self.duration = duration
        self.spotifyID = spotifyID
        self.isrc = isrc
        id = spotifyID.map { "spotify:" + $0 } ?? "track:" + normalized(artist) + "\u{1f}" + normalized(title)
    }

    public var spotifyURL: URL? {
        guard let spotifyID, validSpotifyID(spotifyID) else { return nil }
        return URL(string: "https://open.spotify.com/track/" + spotifyID)
    }

    public var searchURL: URL {
        var url = URLComponents(string: "https://www.youtube.com/results")!
        url.queryItems = [URLQueryItem(name: "search_query", value: "\(artist) \(title) official audio")]
        return url.url!
    }
}

public struct Playlist: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var spotifyID: String?
    public var tracks: [Track]

    public init(id: String, name: String, spotifyID: String? = nil, tracks: [Track]) {
        self.id = id
        self.name = name
        self.spotifyID = spotifyID
        self.tracks = tracks
    }
}

public struct AudioFile: Hashable, Identifiable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let title: String
    public let artist: String
    public let duration: Double?
    public let isrc: String?

    public init(url: URL, title: String, artist: String, duration: Double?, isrc: String? = nil) {
        self.url = url
        self.title = title
        self.artist = artist
        self.duration = duration
        self.isrc = isrc
    }
}

public enum Match: Sendable {
    case ready(URL)
    case review([AudioFile])
    case missing

    public var file: URL? {
        guard case .ready(let url) = self else { return nil }
        return url
    }

    public var label: String {
        switch self {
        case .ready: "Ready"
        case .review: "Review"
        case .missing: "Missing"
        }
    }
}

public struct Library: Codable, Sendable {
    public var playlists: [Playlist] = []
    public var folders: [URL] = []
    public var exportFolder: URL?
    public var manualMatches: [String: URL] = [:]
    public var exportedFiles: [String: [URL]] = [:]
    public var spotifyClientID = ""

    public init() {}

    public mutating func upsert(_ playlist: Playlist) {
        if let index = playlists.firstIndex(where: { $0.id == playlist.id }) {
            playlists[index] = playlist
        } else {
            playlists.append(playlist)
        }
    }
}

public struct CrateError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public final class LibraryStore {
    private let database: OpaquePointer

    public init(url: URL) throws {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard status == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw CrateError("Could not open the Playlist Crate database.")
        }
        database = handle
        sqlite3_busy_timeout(database, 5000)
        let result = sqlite3_exec(database, "CREATE TABLE IF NOT EXISTS library (id INTEGER PRIMARY KEY CHECK(id = 1), state BLOB NOT NULL)", nil, nil, nil)
        guard result == SQLITE_OK else {
            sqlite3_close(handle)
            throw CrateError("Could not initialize the Playlist Crate database.")
        }
    }

    deinit { sqlite3_close(database) }

    public func load() throws -> Library {
        let statement = try prepare("SELECT state FROM library WHERE id = 1")
        defer { sqlite3_finalize(statement) }
        switch sqlite3_step(statement) {
        case SQLITE_ROW:
            guard let data = sqlite3_column_blob(statement, 0) else { throw databaseError() }
            return try JSONDecoder().decode(Library.self, from: Data(bytes: data, count: Int(sqlite3_column_bytes(statement, 0))))
        case SQLITE_DONE:
            return Library()
        default:
            throw databaseError()
        }
    }

    public func save(_ library: Library) throws {
        let data = try JSONEncoder().encode(library)
        let statement = try prepare("INSERT INTO library VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET state = excluded.state")
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let status = data.withUnsafeBytes {
            sqlite3_bind_blob(statement, 1, $0.baseAddress, Int32($0.count), transient)
        }
        guard status == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw databaseError()
        }
        return statement
    }

    private func databaseError() -> CrateError {
        CrateError("Playlist Crate database: " + String(cString: sqlite3_errmsg(database)))
    }
}

public func normalized(_ value: String) -> String {
    value.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .components(separatedBy: CharacterSet.alphanumerics.inverted)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
}

func validSpotifyID(_ value: String) -> Bool {
    value.range(of: #"^[A-Za-z0-9]{22}$"#, options: .regularExpression) != nil
}

func checksum(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

public func readableFile(_ url: URL) -> Bool {
    guard url.isFileURL,
          let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
          values.isRegularFile == true, values.isSymbolicLink != true
    else { return false }
    return FileManager.default.isReadableFile(atPath: url.path)
}
