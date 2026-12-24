import Foundation

public enum Importer {
    public static func file(_ url: URL) throws -> [Playlist] {
        let data = try Data(contentsOf: url)
        switch url.pathExtension.lowercased() {
        case "csv": return [try csv(data, url: url)]
        case "json": return try spotifyExport(data)
        default: throw CrateError("Choose a playlist CSV or a Spotify Playlist JSON file.")
        }
    }

    public static func spotifyID(from input: String) throws -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("spotify:playlist:") {
            let id = String(text.dropFirst("spotify:playlist:".count))
            if validSpotifyID(id) { return id }
        }
        if let url = URLComponents(string: text), url.scheme == "https", url.host == "open.spotify.com" {
            let path = url.path.split(separator: "/")
            if path.count >= 2, path[path.count - 2] == "playlist", let last = path.last, validSpotifyID(String(last)) {
                return String(last)
            }
        }
        throw CrateError("Paste an open.spotify.com playlist link or a spotify:playlist URI.")
    }

    private static func csv(_ data: Data, url: URL) throws -> Playlist {
        guard let text = String(data: data, encoding: .utf8) else { throw CrateError("Save the CSV as UTF-8 and try again.") }
        let rows = try csvRows(text)
        guard let header = rows.first else { throw CrateError("The CSV is empty.") }
        let names = header.map(normalized)
        func column(_ aliases: [String]) -> Int? { names.firstIndex { aliases.contains($0) } }
        guard let title = column(["title", "track name", "track title", "name", "track"]),
              let artist = column(["artist", "artist name", "artist name s", "artists"])
        else { throw CrateError("The CSV needs Title and Artist columns.") }

        let ms = column(["duration ms", "duration milliseconds"])
        let seconds = column(["duration", "duration seconds", "duration s"])
        let spotify = column(["spotify id", "spotify uri", "track uri", "spotify track id", "spotify track uri"])
        let isrc = column(["isrc"])
        let tracks: [Track] = rows.dropFirst().compactMap { row in
            func get(_ index: Int?) -> String {
                guard let index, row.indices.contains(index) else { return "" }
                return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let name = get(title)
            guard !name.isEmpty else { return nil }
            let uri = get(spotify)
            let id = uri.hasPrefix("spotify:track:") ? String(uri.dropFirst(14)) : uri
            let length = Double(get(ms)).map { $0 / 1000 } ?? Double(get(seconds))
            return Track(title: name, artist: get(artist), duration: length.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                         spotifyID: validSpotifyID(id) ? id : nil, isrc: get(isrc).isEmpty ? nil : get(isrc))
        }
        guard !tracks.isEmpty else { throw CrateError("The CSV has no track rows.") }
        return Playlist(id: "csv:" + checksum(Data(url.standardizedFileURL.path.utf8)),
                        name: url.deletingPathExtension().lastPathComponent, tracks: tracks)
    }

    private static func csvRows(_ input: String) throws -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        let text = input.hasPrefix("\u{FEFF}") ? String(input.dropFirst()) : input
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            index = text.index(after: index)
            if character == "\"" {
                if quoted, index < text.endIndex, text[index] == "\"" {
                    field.append(character)
                    index = text.index(after: index)
                } else if quoted || field.isEmpty {
                    quoted.toggle()
                } else {
                    field.append(character)
                }
            } else if !quoted, character == "," {
                row.append(field)
                field = ""
            } else if !quoted, character.isNewline {
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            } else {
                field.append(character)
            }
        }
        guard !quoted else { throw CrateError("The CSV contains an unclosed quote.") }
        if !row.isEmpty || !field.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    private struct SpotifyArchive: Decodable {
        struct SavedPlaylist: Decodable {
            struct Entry: Decodable {
                struct Recording: Decodable {
                    let trackName: String?
                    let artistName: String?
                    let trackUri: String?
                }
                let track: Recording?
                let localTrack: String?
            }
            let name: String
            let items: [Entry]
        }
        let playlists: [SavedPlaylist]
    }

    private static func spotifyExport(_ data: Data) throws -> [Playlist] {
        guard let archive = try? JSONDecoder().decode(SpotifyArchive.self, from: data), !archive.playlists.isEmpty else {
            throw CrateError("Choose a Playlist JSON file from your Spotify account-data export.")
        }
        var occurrences: [String: Int] = [:]
        return archive.playlists.map { playlist in
            let occurrence = occurrences[playlist.name, default: 0]
            occurrences[playlist.name] = occurrence + 1
            let tracks = playlist.items.compactMap { entry -> Track? in
                guard let track = entry.track, let title = track.trackName, !title.isEmpty else {
                    return entry.localTrack.flatMap { $0.isEmpty ? nil : Track(title: $0, artist: "") }
                }
                let id = track.trackUri.flatMap { $0.hasPrefix("spotify:track:") ? String($0.dropFirst(14)) : nil }
                return Track(title: title, artist: track.artistName ?? "",
                             spotifyID: id.flatMap { validSpotifyID($0) ? $0 : nil })
            }
            return Playlist(id: "spotify-export:\(playlist.name):\(occurrence)", name: playlist.name, tracks: tracks)
        }
    }
}
