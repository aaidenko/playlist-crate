import AppKit
import CrateCore
import SwiftUI

@main
struct PlaylistCrateApp: App {
    @StateObject private var model = CrateModel()

    var body: some Scene {
        Window("Playlist Crate", id: "main") {
            WorkspaceView(model: model)
                .frame(minWidth: 940, minHeight: 570)
                .task { await model.monitor() }
        }
        .defaultSize(width: 1160, height: 720)
    }
}

private enum TrackFilter: String, CaseIterable {
    case all = "All"
    case ready = "Ready"
    case review = "Review"
    case missing = "Missing"

    func includes(_ match: Match) -> Bool { self == .all || match.label == rawValue }
}

struct WorkspaceView: View {
    @ObservedObject var model: CrateModel
    @State private var input = ""
    @State private var settings = false
    @State private var filter = TrackFilter.all
    @State private var search = ""
    @State private var chosen = Set<String>()
    @State private var focusedID: String?

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 205, ideal: 233, max: 292)
        } detail: {
            VStack(spacing: 0) {
                importBar
                Divider()
                if let playlist = model.selected {
                    playlistView(playlist)
                } else {
                    emptyView
                }
                Divider()
                footer
            }
            .background(.background)
        }
        .tint(Color(red: 0.24, green: 0.39, blue: 0.79))
        .sheet(isPresented: $settings) { CrateSettings(model: model) }
        .alert("Playlist Crate", isPresented: Binding(get: { !settings && model.error != nil }, set: { if !$0 && !settings { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
        .onChange(of: model.selectedID) { _, _ in
            chosen = []
            focusedID = nil
            filter = .all
            search = ""
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "square.stack.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 37, height: 37)
                    .background(Color(red: 0.24, green: 0.39, blue: 0.79), in: RoundedRectangle(cornerRadius: 10))
                Text("Playlist Crate").font(.system(size: 19, weight: .semibold))
            }
            .padding(16)

            List(selection: $model.selectedID) {
                Section("Playlists") {
                    ForEach(model.library.playlists) { playlist in
                        Label(playlist.name, systemImage: "music.note.list")
                            .lineLimit(1)
                            .tag(playlist.id)
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Label("\(model.indexedCount) audio files", systemImage: "waveform")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                Button { model.addFolder(downloads: true) } label: {
                    Label("Watch Downloads", systemImage: "tray.and.arrow.down")
                }
                Button { settings = true } label: { Label("Settings", systemImage: "gearshape") }
            }
            .buttonStyle(.plain)
            .padding(16)
        }
    }

    private var importBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "link").foregroundStyle(.secondary)
            TextField("Paste a Spotify playlist link", text: $input)
                .textFieldStyle(.plain)
                .accessibilityLabel("Spotify playlist link")
                .onSubmit { importLink() }
                .padding(.vertical, 7)
            Button("Import Link", action: importLink)
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
            Button { model.importFile() } label: { Label("Import File", systemImage: "doc.badge.plus") }
                .keyboardShortcut("o")
                .disabled(model.busy)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var emptyView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "music.note.list")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Color.accentColor)
            Text("Build a Rekordbox crate")
                .font(.system(size: 34, weight: .semibold))
            Text("Import a playlist, match it to the music on your Mac, and export the tracks you want to play.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 395, alignment: .leading)
            HStack {
                Button("Import Playlist File") { model.importFile() }.buttonStyle(.borderedProminent)
                if !model.connected {
                    Button("Connect Spotify") { settings = true }
                }
            }
            .padding(.top, 6)
            Text("CSV and Spotify playlist JSON")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(34)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func playlistView(_ playlist: Playlist) -> some View {
        let rows = playlist.tracks.enumerated().filter { _, track in
            filter.includes(model.matches[track.id] ?? .missing)
                && (search.isEmpty || "\(track.title) \(track.artist)".localizedCaseInsensitiveContains(search))
        }
        let ready = playlist.tracks.filter { model.matches[$0.id]?.file != nil }.count
        let readySelected = playlist.tracks.contains { chosen.contains($0.id) && model.matches[$0.id]?.file != nil }

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(playlist.name).font(.system(size: 29, weight: .semibold)).lineLimit(2)
                        Text("\(playlist.tracks.count) tracks · \(ready) ready")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if playlist.spotifyID != nil {
                        Button { model.refreshSpotify(playlist) } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                        .disabled(model.busy)
                    }
                    if model.hasYouTubeKey, ready < playlist.tracks.count {
                        Button { model.lookupMissing(in: playlist) } label: {
                            Label("Find YouTube Links", systemImage: "play.rectangle")
                        }
                        .disabled(model.lookingUp)
                    }
                    Menu {
                        Button("Export All Available") { model.export(playlist) }
                            .disabled(ready == 0)
                        Button("Export Selected Tracks") { model.export(playlist, selected: chosen) }
                            .disabled(!readySelected)
                    } label: {
                        Label("Export to Rekordbox", systemImage: "square.and.arrow.up")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                    .disabled(model.busy)
                }
                HStack(spacing: 12) {
                    Picker("Track status", selection: $filter) {
                        ForEach(TrackFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 244)
                    Spacer()
                    TextField("Find a track", text: $search).frame(maxWidth: 200)
                }
            }
            .padding(20)

            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Toggle("Select visible tracks", isOn: Binding(
                            get: { !rows.isEmpty && rows.allSatisfy { chosen.contains($0.element.id) } },
                            set: { checked in
                                let ids = Set(rows.map { $0.element.id })
                                if checked { chosen.formUnion(ids) } else { chosen.subtract(ids) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .help("Select all visible tracks")
                        .disabled(rows.isEmpty)
                        Text(chosen.isEmpty ? "Track" : "\(chosen.count) selected")
                        Spacer()
                        Text("Status").frame(width: 74, alignment: .leading)
                    }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(.quaternary.opacity(0.4))

                    if rows.isEmpty {
                        ContentUnavailableView(
                            "No tracks to show", systemImage: "music.note",
                            description: Text(playlist.tracks.isEmpty ? "This playlist contains no supported track entries." : "Try another filter or search.")
                        )
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(rows, id: \.offset) { _, track in
                                    trackRow(track)
                                    Divider().padding(.leading, 16)
                                }
                            }
                        }
                    }
                }
                if let focusedID, let track = playlist.tracks.first(where: { $0.id == focusedID }) {
                    Divider()
                    inspector(track)
                        .frame(width: 265)
                }
            }
        }
    }

    private func trackRow(_ track: Track) -> some View {
        let match = model.matches[track.id] ?? .missing
        return HStack(spacing: 11) {
            Toggle("Select \(track.title)", isOn: Binding(
                get: { chosen.contains(track.id) },
                set: { on in
                    if on { chosen.insert(track.id) } else { chosen.remove(track.id) }
                }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            Button {
                focusedID = track.id
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.body.weight(.medium)).lineLimit(1)
                        if !track.artist.isEmpty {
                            Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 3)
                    status(match).frame(width: 74, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show track details")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(focusedID == track.id ? Color.accentColor.opacity(0.10) : .clear)
        .contextMenu {
            if let file = match.file {
                Button("Show File in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
            Button("Match Local File…") { model.chooseFile(for: track) }.disabled(model.busy)
            if let link = track.spotifyURL { Link("Open in Spotify", destination: link) }
            if match.file == nil { Link("Search on YouTube", destination: track.searchURL) }
        }
    }

    private func status(_ match: Match) -> some View {
        let icon: String
        let color: Color
        switch match {
        case .ready: icon = "checkmark.circle.fill"; color = .green
        case .review: icon = "exclamationmark.circle.fill"; color = .orange
        case .missing: icon = "circle.dashed"; color = .secondary
        }
        return Label(match.label, systemImage: icon)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private func inspector(_ track: Track) -> some View {
        let match = model.matches[track.id] ?? .missing
        return ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .top) {
                    status(match)
                    Spacer()
                    Button { focusedID = nil } label: {
                        Image(systemName: "xmark").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close track details")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                    if !track.artist.isEmpty {
                        Text(track.artist).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }

                if let file = match.file {
                    Text(file.lastPathComponent).font(.callout).foregroundStyle(.secondary).lineLimit(3).help(file.path)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }

                if case .review(let files) = match {
                    Text("Choose the correct version").font(.subheadline.weight(.semibold))
                    ForEach(files) { file in
                        Button {
                            model.assign(file.url, to: track)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.url.lastPathComponent).lineLimit(2)
                                if let duration = file.duration {
                                    Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .help(file.url.path)
                        .disabled(model.busy)
                    }
                }

                Button("Match Local File…") { model.chooseFile(for: track) }.disabled(model.busy)
                if model.library.manualMatches[track.id] != nil {
                    Button("Clear Manual Match") { model.clearManualMatch(for: track) }
                }

                if let link = track.spotifyURL { Link("Open in Spotify", destination: link) }
                if match.file == nil {
                    Divider()
                    Link("Search on YouTube ↗", destination: track.searchURL)
                    if model.hasYouTubeKey {
                        Button("Find YouTube Matches") { model.lookup(track) }.disabled(model.lookingUp)
                        if model.lookupID == track.id { ProgressView().controlSize(.small) }
                        if let videos = model.candidates[track.id] {
                            if videos.isEmpty {
                                Text("No close matches found.").font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(videos) { video in
                                VStack(alignment: .leading, spacing: 2) {
                                    Link(video.title, destination: video.url).lineLimit(3)
                                    Text(video.channel).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.quaternary.opacity(0.25))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if model.scanning || model.busy || model.lookingUp { ProgressView().controlSize(.small) }
            if !model.notice.isEmpty {
                Text(model.notice).lineLimit(1)
            } else if model.scanning {
                Text("Checking watched folders…")
            } else if model.library.folders.isEmpty {
                Text("Choose a folder to find your local tracks.")
            } else {
                Text("Watching \(model.library.folders.count) folder\(model.library.folders.count == 1 ? "" : "s")")
            }
            Spacer()
            if let path = model.lastExport {
                Button("Show Rekordbox Playlist") { NSWorkspace.shared.activateFileViewerSelecting([path]) }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .frame(minHeight: 39)
    }

    private func importLink() {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !model.busy else { return }
        if model.connected { model.importSpotify(input) }
        else { settings = true }
    }
}

private struct CrateSettings: View {
    @ObservedObject var model: CrateModel
    @Environment(\.dismiss) private var dismiss
    @State private var clientID = ""
    @State private var youtubeKey = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Settings").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(17)
            Divider()
            Form {
                Section("Watched folders") {
                    ForEach(model.library.folders, id: \.self) { folder in
                        LabeledContent(folder.lastPathComponent) {
                            Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
                            Button { model.removeFolder(folder) } label: {
                                Image(systemName: "minus.circle")
                            }
                            .accessibilityLabel("Stop watching \(folder.lastPathComponent)")
                        }
                    }
                    HStack {
                        Button("Add Folder…") { model.addFolder() }
                        Button("Watch Downloads…") { model.addFolder(downloads: true) }
                        Button("Scan Now") { Task { await model.scan() } }.disabled(model.scanning)
                    }
                }

                Section("Rekordbox export") {
                    LabeledContent("Crate folder") {
                        Text(model.library.exportFolder?.path ?? "Choose when first exporting")
                            .lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { model.chooseExportFolder() }
                    }
                    Text("In Rekordbox, use File → Import → Import Playlist to open the exported M3U8.")
                        .font(.callout).foregroundStyle(.secondary)
                }

                Section("Spotify") {
                    TextField("Client ID", text: $clientID)
                        .textFieldStyle(.roundedBorder)
                        .disabled(model.signingIn)
                    LabeledContent("Redirect URI") {
                        Text(SpotifyAuthorization.redirect).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(SpotifyAuthorization.redirect, forType: .string)
                        }
                    }
                    HStack {
                        if model.signingIn {
                            ProgressView().controlSize(.small)
                            Button("Cancel Sign-in") { model.cancelSignIn() }
                        } else {
                            Button(model.connected ? "Reconnect" : "Connect Spotify") { model.connectSpotify(clientID: clientID) }
                            if model.connected { Button("Disconnect") { model.disconnectSpotify() } }
                        }
                        Spacer()
                        Link("Developer Dashboard ↗", destination: URL(string: "https://developer.spotify.com/dashboard")!)
                    }
                }

                Section("YouTube reference links") {
                    SecureField(model.hasYouTubeKey ? "API key saved" : "Optional API key", text: $youtubeKey)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Save Key") {
                            model.saveYouTubeKey(youtubeKey)
                            youtubeKey = ""
                        }
                        .disabled(youtubeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if model.hasYouTubeKey { Button("Remove Key") { model.saveYouTubeKey("") } }
                        Spacer()
                        Link("YouTube Data API setup ↗", destination: URL(string: "https://developers.google.com/youtube/data/getting-started")!)
                    }
                    .disabled(model.lookingUp)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 614, height: 560)
        .onAppear { clientID = model.library.spotifyClientID }
        .alert("Playlist Crate", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }
}
