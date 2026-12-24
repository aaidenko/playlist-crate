import AppKit
import CrateCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class CrateModel: ObservableObject {
    @Published private(set) var library = Library()
    @Published private(set) var matches: [String: Match] = [:]
    @Published private(set) var indexedCount = 0
    @Published private(set) var scanning = false
    @Published private(set) var busy = false
    @Published private(set) var signingIn = false
    @Published private(set) var connected = false
    @Published private(set) var hasYouTubeKey = false
    @Published private(set) var candidates: [String: [YouTubeCandidate]] = [:]
    @Published private(set) var lookupID: String?
    @Published private(set) var lookingUp = false
    @Published private(set) var lastExport: URL?
    @Published var selectedID: String?
    @Published var notice = ""
    @Published var error: String?

    private var store: LibraryStore?
    private let index = AudioIndex()
    private var audio: [AudioFile] = []
    private var callback: SpotifyCallback?
    private var signInID: UUID?
    private var token: (value: String, expiry: Date)?
    private var youtubeKey: String?

    var selected: Playlist? { library.playlists.first { $0.id == selectedID } }

    init() {
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
            let path = support.appendingPathComponent("Playlist Crate/library.sqlite")
            let database = try LibraryStore(url: path)
            library = try database.load()
            store = database
            selectedID = library.playlists.first?.id
        } catch {
            self.error = "Could not load the saved library. " + error.localizedDescription
        }

        if !library.spotifyClientID.isEmpty {
            connected = Secrets.get(spotifyAccount) != nil
        }
        youtubeKey = Secrets.get("youtube")
        hasYouTubeKey = youtubeKey?.isEmpty == false
    }

    func monitor() async {
        while !Task.isCancelled {
            await scan()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        let folders = library.folders
        let files = await index.scan(folders: folders)
        if folders == library.folders {
            audio = files
            indexedCount = files.count
            updateMatches()
        }
    }

    func addFolder(downloads: Bool = false) {
        let start = downloads ? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first : nil
        guard let folder = chooseFolder(prompt: "Watch Folder", start: start) else { return }
        guard !library.folders.contains(folder) else { return }
        if change({ $0.folders.append(folder) }) { Task { await scan() } }
    }

    func removeFolder(_ folder: URL) {
        if change({ $0.folders.removeAll { $0 == folder } }) {
            audio.removeAll { $0.url.path.hasPrefix(folder.path + "/") }
            updateMatches()
            Task { await scan() }
        }
    }

    func chooseExportFolder() {
        guard let folder = chooseFolder(prompt: "Use Folder", start: library.exportFolder) else { return }
        _ = change { $0.exportFolder = folder }
    }

    func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .json]
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        Task {
            await operation {
                let playlists = try await Task.detached { try Importer.file(file) }.value
                self.importPlaylists(playlists)
            }
        }
    }

    func importSpotify(_ input: String) {
        Task {
            await operation {
                let id = try Importer.spotifyID(from: input)
                let access = try await self.accessToken()
                let playlist = try await SpotifyService.playlist(id: id, token: access)
                self.importPlaylists([playlist])
            }
        }
    }

    func refreshSpotify(_ playlist: Playlist) {
        guard let id = playlist.spotifyID else { return }
        importSpotify("spotify:playlist:" + id)
    }

    func assign(_ url: URL, to track: Track) {
        Task {
            await operation {
                let inspected = try await AudioIndex.inspect(url)
                if self.change({ $0.manualMatches[track.id] = inspected.url }) {
                    self.notice = "Matched \(track.title) to \(inspected.url.lastPathComponent)."
                }
            }
        }
    }

    func chooseFile(for track: Track) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Array(AudioIndex.extensions).sorted().compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = false
        panel.prompt = "Match File"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        assign(file, to: track)
    }

    func clearManualMatch(for track: Track) {
        _ = change { $0.manualMatches.removeValue(forKey: track.id) }
    }

    func export(_ playlist: Playlist, selected: Set<String>? = nil) {
        if library.exportFolder == nil { chooseExportFolder() }
        guard let folder = library.exportFolder else { return }
        lastExport = nil
        Task {
            await operation {
                await self.scan()
                let items = playlist.tracks.filter { selected?.contains($0.id) ?? true }.map {
                    ExportItem(track: $0, source: self.matches[$0.id]?.file)
                }
                guard items.contains(where: { $0.source != nil }) else {
                    throw CrateError("There are no matched files in this selection. Add a music folder or match a local file first.")
                }
                let report = try await Task.detached {
                    try CrateExporter.export(playlist: playlist, items: items, folder: folder, selection: selected != nil)
                }.value
                let saved = self.change { library in
                    for (track, file) in report.files {
                        var paths = library.exportedFiles[track, default: []].filter { $0 != file && readableFile($0) }
                        paths.insert(file, at: 0)
                        library.exportedFiles[track] = paths
                    }
                }
                self.lastExport = report.playlist
                if saved {
                    self.notice = "\(report.copied) copied · \(report.reused) reused · \(report.missing) missing"
                    if !report.failures.isEmpty {
                        self.error = report.failures.prefix(6).joined(separator: "\n")
                        if report.failures.count > 6 { self.error? += "\n\(report.failures.count - 6) more files could not be exported." }
                    }
                }
            }
        }
    }

    func lookup(_ track: Track) {
        lookUpLinks(for: [track])
    }

    func lookupMissing(in playlist: Playlist) {
        lookUpLinks(for: playlist.tracks.filter { matches[$0.id]?.file == nil && candidates[$0.id] == nil })
    }

    private func lookUpLinks(for tracks: [Track]) {
        guard !lookingUp, let youtubeKey else { return }
        guard !tracks.isEmpty else {
            notice = "The missing tracks have already been checked for YouTube matches."
            return
        }
        lookingUp = true
        Task {
            defer {
                lookupID = nil
                lookingUp = false
            }
            do {
                var checked = Set<String>()
                for track in tracks where checked.insert(track.id).inserted {
                    lookupID = track.id
                    candidates[track.id] = try await YouTubeService.find(track, key: youtubeKey)
                }
                notice = "Checked \(checked.count) track\(checked.count == 1 ? "" : "s") for YouTube matches."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func saveYouTubeKey(_ value: String) {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try Secrets.put(clean, account: "youtube")
            youtubeKey = clean.isEmpty ? nil : clean
            hasYouTubeKey = !clean.isEmpty
            candidates = [:]
        } catch {
            self.error = error.localizedDescription
        }
    }

    func connectSpotify(clientID: String) {
        let clean = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.range(of: #"^[A-Za-z0-9]{20,64}$"#, options: .regularExpression) != nil else {
            error = "Enter the Client ID from your Spotify Developer Dashboard."
            return
        }
        cancelSignIn()
        let previousID = library.spotifyClientID
        guard change({ $0.spotifyClientID = clean }) else { return }
        if previousID != clean {
            token = nil
            connected = false
        }
        let authorization = SpotifyAuthorization(clientID: clean)
        let id = UUID()
        do {
            let receiver = try SpotifyCallback()
            callback = receiver
            signInID = id
            signingIn = true
            receiver.start(state: authorization.state) { [weak self] in
                Task { @MainActor in
                    guard self?.signInID == id else { return }
                    NSWorkspace.shared.open(authorization.url)
                }
            } result: { [weak self] result in
                Task { @MainActor in
                    guard let self, self.signInID == id else { return }
                    do {
                        let grant = try await authorization.exchange(code: result.get())
                        guard self.signInID == id else { return }
                        guard let refresh = grant.refreshToken else { throw CrateError("Spotify did not issue a refresh token. Sign in again.") }
                        try self.accept(grant, refresh: refresh)
                        self.notice = "Spotify connected."
                    } catch {
                        guard self.signInID == id else { return }
                        self.error = error.localizedDescription
                    }
                    self.cancelSignIn()
                }
            }
        } catch {
            self.error = error.localizedDescription
            cancelSignIn()
        }
    }

    func cancelSignIn() {
        callback?.stop()
        callback = nil
        signInID = nil
        signingIn = false
    }

    func disconnectSpotify() {
        cancelSignIn()
        do {
            try Secrets.put("", account: spotifyAccount)
            token = nil
            connected = false
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var spotifyAccount: String { "spotify:" + library.spotifyClientID }

    private func accessToken() async throws -> String {
        if let token, Date() < token.expiry { return token.value }
        guard connected, let refresh = Secrets.get(spotifyAccount) else {
            throw CrateError("Connect Spotify in Settings to import or refresh a playlist link.")
        }
        let clientID = library.spotifyClientID
        let grant = try await SpotifyService.refresh(clientID: clientID, token: refresh)
        guard connected, library.spotifyClientID == clientID else { throw CrateError("The Spotify connection changed. Try again.") }
        try accept(grant, refresh: grant.refreshToken ?? refresh)
        return grant.accessToken
    }

    private func accept(_ grant: SpotifyGrant, refresh: String) throws {
        try Secrets.put(refresh, account: spotifyAccount)
        token = (grant.accessToken, Date().addingTimeInterval(max(0, grant.lifetime - 60)))
        connected = true
    }

    private func importPlaylists(_ playlists: [Playlist]) {
        let old = selected
        if change({ state in playlists.forEach { state.upsert($0) } }) {
            selectedID = playlists.first?.id
            if let first = playlists.first, old?.id == first.id {
                let previous = Set(old?.tracks.map(\.id) ?? [])
                let added = Set(first.tracks.map(\.id)).subtracting(previous).count
                notice = "Refreshed \(first.name) · \(added) new tracks."
            } else {
                notice = "Imported \(playlists.count) playlist\(playlists.count == 1 ? "" : "s")."
            }
        }
    }

    private func change(_ update: (inout Library) -> Void) -> Bool {
        do {
            guard let store else { throw CrateError("The library database is unavailable.") }
            var state = library
            update(&state)
            try store.save(state)
            library = state
            updateMatches()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func updateMatches() {
        let matcher = Matcher(files: audio)
        var result: [String: Match] = [:]
        for track in library.playlists.flatMap(\.tracks) where result[track.id] == nil {
            result[track.id] = matcher.match(track, library: library)
        }
        matches = result
    }

    private func operation(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { try await action() }
        catch { self.error = error.localizedDescription }
    }

    private func chooseFolder(prompt: String, start: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.directoryURL = start
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url?.standardizedFileURL : nil
    }
}
