import CrateCore
import Foundation
import XCTest

final class WorkflowTests: XCTestCase {
    func testImportRefreshAndExportOnlyNewAudio() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let csv = root.appendingPathComponent("Weekend.csv")
        try "Title,Artist,Duration ms\r\n\"Night, Again (Extended Mix)\",Example Artist,240000\r\n".write(to: csv, atomically: true, encoding: .utf8)
        let original = try XCTUnwrap(Importer.file(csv).first)
        let first = try XCTUnwrap(original.tracks.first)
        XCTAssertEqual(first.title, "Night, Again (Extended Mix)")
        XCTAssertEqual(first.duration, 240)

        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let source = downloads.appendingPathComponent("first.aiff")
        let duplicate = downloads.appendingPathComponent("first-copy.aiff")
        try Data("test file A".utf8).write(to: source)
        try FileManager.default.copyItem(at: source, to: duplicate)

        let crate = root.appendingPathComponent("Rekordbox", isDirectory: true)
        let report = try CrateExporter.export(playlist: original, items: [
            ExportItem(track: first, source: source),
            ExportItem(track: first, source: duplicate)
        ], folder: crate, selection: false)
        XCTAssertEqual(report.copied, 1)
        XCTAssertEqual(report.reused, 1)
        let firstOutput = try XCTUnwrap(report.files[first.id])
        XCTAssertTrue(readableFile(firstOutput))

        let databaseURL = root.appendingPathComponent("library.sqlite")
        let store = try LibraryStore(url: databaseURL)
        var state = Library()
        state.upsert(original)
        state.exportedFiles[first.id] = [firstOutput]
        try store.save(state)
        try FileManager.default.removeItem(at: source)

        var reopened = try LibraryStore(url: databaseURL).load()
        XCTAssertEqual(Matcher(files: []).match(first, library: reopened).file, firstOutput)

        try "Title,Artist\n\"Night, Again (Extended Mix)\",Example Artist\nMorning Cut,Example Artist\n".write(to: csv, atomically: true, encoding: .utf8)
        let updated = try XCTUnwrap(Importer.file(csv).first)
        reopened.upsert(updated)
        XCTAssertEqual(reopened.playlists.count, 1)
        XCTAssertEqual(reopened.playlists[0].tracks.count, 2)
        XCTAssertEqual(updated.tracks.first?.id, first.id)

        let newTrack = updated.tracks[1]
        let nextSource = downloads.appendingPathComponent("second.aiff")
        try Data("test file B".utf8).write(to: nextSource)
        let items = [ExportItem(track: first, source: firstOutput), ExportItem(track: newTrack, source: nextSource)]
        let refreshed = try CrateExporter.export(playlist: updated, items: items, folder: crate, selection: false)
        XCTAssertEqual(refreshed.copied, 1)
        XCTAssertEqual(refreshed.reused, 1)
        XCTAssertEqual(refreshed.playlist, report.playlist)
        let m3u = try String(contentsOf: XCTUnwrap(refreshed.playlist), encoding: .utf8)
        XCTAssertTrue(m3u.hasPrefix("#EXTM3U\n"))
        let paths = m3u.split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init)
        XCTAssertEqual(paths, [firstOutput.path, try XCTUnwrap(refreshed.files[newTrack.id]).path])

        let selection = try CrateExporter.export(playlist: updated, items: [items[1]], folder: crate, selection: true)
        XCTAssertEqual(selection.copied, 0)
        XCTAssertNotEqual(selection.playlist, refreshed.playlist)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(refreshed.playlist), encoding: .utf8), m3u)

        try FileManager.default.removeItem(at: XCTUnwrap(refreshed.files[newTrack.id]))
        let restored = try CrateExporter.export(playlist: updated, items: items, folder: crate, selection: false)
        XCTAssertEqual(restored.copied, 1)
        XCTAssertEqual(restored.reused, 1)
    }

    func testDifferentEditAndDuplicateCandidatesNeedReview() {
        let track = Track(title: "Night, Again (Extended Mix)", artist: "Example Artist", duration: 240)
        let radio = AudioFile(url: URL(fileURLWithPath: "/test/radio.wav"), title: "Night, Again (Radio Edit)",
                              artist: "Example Artist", duration: 180)
        let extended = AudioFile(url: URL(fileURLWithPath: "/test/extended.wav"), title: "Night, Again (Extended Mix)",
                                  artist: "Example Artist", duration: 240)
        let state = Library()
        XCTAssertEqual(Matcher(files: [radio]).match(track, library: state).label, "Review")
        XCTAssertEqual(Matcher(files: [radio, extended]).match(track, library: state).file, extended.url)
        XCTAssertEqual(Matcher(files: [extended, extended]).match(track, library: state).label, "Review")

        let taggedTrack = Track(title: "Night, Again (Extended Mix)", artist: "Example Artist", duration: 240, isrc: "US-AAA-26-00001")
        let taggedFile = AudioFile(url: extended.url, title: "Night Again", artist: "Different Credit",
                                   duration: 240, isrc: "USAAA2600001")
        XCTAssertEqual(Matcher(files: [radio, taggedFile]).match(taggedTrack, library: state).file, extended.url)
    }

    func testWatcherWaitsForSettledFilesAndFindsArrivals() async throws {
        let origin = URL(fileURLWithPath: "/System/Library/Sounds/Glass.aiff")
        guard FileManager.default.fileExists(atPath: origin.path) else { throw XCTSkip("macOS test sound is unavailable.") }
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = AudioIndex()
        let empty = await index.scan(folders: [folder])
        XCTAssertTrue(empty.isEmpty)
        let file = folder.appendingPathComponent("Example Artist - Night Again.aiff")
        try FileManager.default.copyItem(at: origin, to: file)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        let stillCopying = await index.scan(folders: [folder])
        XCTAssertTrue(stillCopying.isEmpty)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-10)], ofItemAtPath: file.path)
        let found = await index.scan(folders: [folder])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url, file)
        try FileManager.default.removeItem(at: file)
        let removed = await index.scan(folders: [folder])
        XCTAssertTrue(removed.isEmpty)
    }

    func testSpotifyPlaylistPaginationAndCanonicalTrackIDs() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SpotifyFixture.self]
        let id = "0123456789abcdefghijkl"
        let playlistID = try Importer.spotifyID(from: "https://open.spotify.com/playlist/\(id)?si=share")
        XCTAssertEqual(playlistID, id)
        XCTAssertThrowsError(try Importer.spotifyID(from: "https://example.com/playlist/\(id)"))
        let playlist = try await SpotifyService.playlist(id: playlistID, token: "fixture-token",
                                                          session: URLSession(configuration: configuration))
        XCTAssertEqual(playlist.name, "Weekend")
        XCTAssertEqual(playlist.tracks.map(\.title), ["Night", "Day"])
        XCTAssertEqual(playlist.tracks[0].spotifyID, "abcdefghijklmnopqrstuv")
        XCTAssertEqual(playlist.tracks[0].duration, 240)
    }

    func testSpotifyAccountDataImport() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Playlist1.json")
        let json = #"{"playlists":[{"name":"Weekend","items":[{"track":{"trackName":"Night","artistName":"Example","trackUri":"spotify:track:0123456789abcdefghijkl"}},{"episode":{"episodeName":"Podcast"}}]}]}"#
        try json.write(to: url, atomically: true, encoding: .utf8)
        let result = try XCTUnwrap(Importer.file(url).first)
        XCTAssertEqual(result.tracks.map(\.title), ["Night"])
        XCTAssertEqual(result.tracks.first?.spotifyID, "0123456789abcdefghijkl")
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.resolvingSymlinksInPath()
    }
}

private final class SpotifyFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "api.spotify.com", request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token"
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let value: String
        if !url.path.hasSuffix("/items") {
            value = #"{"name":"Weekend"}"#
        } else if url.query?.contains("offset=100") == true {
            value = #"{"items":[{"item":null},{"item":{"type":"episode","name":"Other"}},{"track":{"type":"track","name":"Day","artists":[{"name":"Example"}]}}],"next":null}"#
        } else {
            value = #"{"items":[{"item":{"type":"track","id":"0123456789abcdefghijkl","linked_from":{"id":"abcdefghijklmnopqrstuv"},"name":"Night","artists":[{"name":"Example"}],"duration_ms":240000}}],"next":"https://api.spotify.com/v1/playlists/0123456789abcdefghijkl/items?offset=100"}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(value.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
