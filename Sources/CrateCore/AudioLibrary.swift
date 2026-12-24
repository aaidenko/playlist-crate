import AVFoundation
import CryptoKit
import Foundation

public actor AudioIndex {
    public static let extensions: Set<String> = ["mp3", "wav", "aiff", "aif", "aifc", "flac", "m4a", "aac", "alac"]

    private struct Stamp: Equatable {
        let modified: Date
        let size: Int
    }

    private struct Entry {
        let stamp: Stamp
        let audio: AudioFile?
    }

    private var cache: [URL: Entry] = [:]

    public init() {}

    public func scan(folders: [URL]) async -> [AudioFile] {
        let files = Self.files(in: folders)
        for (url, stamp) in files where cache[url]?.stamp != stamp {
            let audio = try? await Self.inspect(url)
            cache[url] = Entry(stamp: stamp, audio: audio)
        }
        cache = cache.filter { files[$0.key] != nil }
        return cache.values.compactMap(\.audio).sorted { $0.url.path < $1.url.path }
    }

    private static func files(in folders: [URL]) -> [URL: Stamp] {
        var found: [URL: Stamp] = [:]
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
        for folder in folders {
            guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { continue }
            for case let item as URL in items {
                guard let values = try? item.resourceValues(forKeys: keys) else { continue }
                if values.isSymbolicLink == true {
                    items.skipDescendants()
                    continue
                }
                guard values.isRegularFile == true, extensions.contains(item.pathExtension.lowercased()),
                      let modified = values.contentModificationDate, let size = values.fileSize,
                      size > 0, Date().timeIntervalSince(modified) >= 3
                else { continue }
                found[item.standardizedFileURL] = Stamp(modified: modified, size: size)
            }
        }
        return found
    }

    public static func inspect(_ url: URL) async throws -> AudioFile {
        guard readableFile(url), extensions.contains(url.pathExtension.lowercased()) else {
            throw CrateError("Choose a readable MP3, WAV, AIFF, FLAC, AAC, or Apple Lossless file.")
        }

        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw CrateError("The file does not contain a readable audio track.") }
        let duration = (try? await asset.load(.duration))?.seconds
        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        let title = await tag(.commonIdentifierTitle, in: metadata)
        let artist = await tag(.commonIdentifierArtist, in: metadata)
        let id3 = (try? await asset.loadMetadata(for: .id3Metadata)) ?? []
        let isrc = await tag(.id3MetadataInternationalStandardRecordingCode, in: id3)
        let stem = url.deletingPathExtension().lastPathComponent
        let parts = stem.components(separatedBy: " - ")
        return AudioFile(url: url.standardizedFileURL, title: title ?? (parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : stem),
                         artist: artist ?? (parts.count > 1 ? parts[0] : ""),
                         duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }, isrc: isrc)
    }

    private static func tag(_ id: AVMetadataIdentifier, in metadata: [AVMetadataItem]) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: id).first else { return nil }
        let value = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.flatMap { $0.isEmpty ? nil : $0 }
    }
}

public struct Matcher: Sendable {
    private struct Candidate: Sendable {
        let audio: AudioFile
        let title: String
        let artist: String
    }

    private let byTitle: [String: [Candidate]]
    private let byBaseTitle: [String: [Candidate]]
    private let byISRC: [String: [Candidate]]

    public init(files: [AudioFile]) {
        let candidates = files.map { Candidate(audio: $0, title: normalized($0.title), artist: normalized($0.artist)) }
        byTitle = Dictionary(grouping: candidates, by: \.title)
        byBaseTitle = Dictionary(grouping: candidates) { Self.baseTitle($0.audio.title) }
        byISRC = Dictionary(grouping: candidates.filter { Self.recordingCode($0.audio.isrc) != nil }) {
            Self.recordingCode($0.audio.isrc) ?? ""
        }
    }

    public func match(_ track: Track, library: Library) -> Match {
        if let manual = library.manualMatches[track.id], readableFile(manual) { return .ready(manual) }
        if let saved = library.exportedFiles[track.id]?.first(where: readableFile) { return .ready(saved) }

        let title = normalized(track.title)
        let artist = normalized(track.artist)
        let isrc = Self.recordingCode(track.isrc)
        func sameLength(_ candidate: Candidate) -> Bool {
            guard let expected = track.duration, let actual = candidate.audio.duration else { return true }
            return abs(expected - actual) <= 4
        }
        let recordingMatches = isrc.map { byISRC[$0] ?? [] } ?? []
        let confirmed = recordingMatches.filter(sameLength)
        if confirmed.count == 1, let candidate = confirmed.first { return .ready(candidate.audio.url) }
        if !confirmed.isEmpty { return .review(confirmed.map(\.audio)) }

        let exact = byTitle[title] ?? []
        let compatible = exact.filter { candidate in
            guard !artist.isEmpty, candidate.artist == artist else { return false }
            if let isrc, let local = Self.recordingCode(candidate.audio.isrc), isrc != local { return false }
            return sameLength(candidate)
        }
        if compatible.count == 1, let candidate = compatible.first {
            return .ready(candidate.audio.url)
        }
        let alternate = (byBaseTitle[Self.baseTitle(track.title)] ?? []).filter { $0.title != title && !artist.isEmpty && $0.artist == artist }
        let review = compatible.isEmpty ? exact + alternate + recordingMatches : compatible
        var included = Set<URL>()
        let choices = review.map(\.audio).filter { included.insert($0.url).inserted }
        return choices.isEmpty ? .missing : .review(choices)
    }

    private static func recordingCode(_ value: String?) -> String? {
        guard let value else { return nil }
        let code = normalized(value).replacingOccurrences(of: " ", with: "")
        return code.range(of: #"^[a-z]{2}[a-z0-9]{3}[0-9]{7}$"#, options: .regularExpression) == nil ? nil : code
    }

    private static func baseTitle(_ value: String) -> String {
        let pattern = #"(?i)\s*(?:[-–—]\s*)?(?:[\[(][^\])]*(?:edit|mix|version|remaster|dub)[^\])]*[\])]|[-–—]\s+.*(?:edit|mix|version|remaster|dub).*)$"#
        let stripped = value.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        return normalized(stripped)
    }
}

public struct ExportItem: Sendable {
    public let track: Track
    public let source: URL?
    public init(track: Track, source: URL?) {
        self.track = track
        self.source = source
    }
}

public struct ExportReport: Sendable {
    public let playlist: URL?
    public let copied: Int
    public let reused: Int
    public let missing: Int
    public let files: [String: URL]
    public let failures: [String]
}

public enum CrateExporter {
    public static func export(playlist: Playlist, items: [ExportItem], folder: URL, selection: Bool) throws -> ExportReport {
        let manager = FileManager.default
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        guard root.path.rangeOfCharacter(from: .newlines) == nil else {
            throw CrateError("Choose an export location without line breaks in its folder names.")
        }
        let audio = root.appendingPathComponent("Playlist Crate Audio", isDirectory: true)
        try manager.createDirectory(at: audio, withIntermediateDirectories: true)
        if try audio.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            throw CrateError("Choose an export folder with a regular Playlist Crate Audio subfolder.")
        }

        var exportedByDigest: [String: [URL]] = [:]
        for file in try manager.contentsOfDirectory(at: audio, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            let stem = file.deletingPathExtension().lastPathComponent
            if let range = stem.range(of: #"\[[a-f0-9]{64}\]$"#, options: .regularExpression), readableFile(file) {
                let path = file.resolvingSymlinksInPath().standardizedFileURL
                exportedByDigest[String(stem[range].dropFirst().dropLast()), default: []].append(path)
            }
        }

        var cachedDigests: [URL: String] = [:]
        var verifiedOutputs = Set<URL>()
        var lines = ["#EXTM3U"]
        var files: [String: URL] = [:]
        var copied = 0
        var reused = 0
        var missing = 0
        var failures: [String] = []

        for item in items {
            guard let source = item.source, readableFile(source) else {
                missing += 1
                continue
            }
            do {
                let digest = try cachedDigests[source] ?? hashFile(source)
                cachedDigests[source] = digest
                var target: URL?
                for existing in exportedByDigest[digest, default: []] {
                    if verifiedOutputs.contains(existing) || (try? hashFile(existing)) == digest {
                        target = existing
                        break
                    }
                }
                if let existing = target {
                    reused += 1
                    verifiedOutputs.insert(existing)
                } else {
                    let name = cleanName("\(item.track.artist) - \(item.track.title)")
                    let ext = source.pathExtension.lowercased()
                    var counter = 1
                    var destination = audio.appendingPathComponent("\(name) [\(digest)].\(ext)")
                    while manager.fileExists(atPath: destination.path) {
                        counter += 1
                        destination = audio.appendingPathComponent("\(name) \(counter) [\(digest)].\(ext)")
                    }
                    let staging = audio.appendingPathComponent(".\(UUID().uuidString).partial")
                    defer { try? manager.removeItem(at: staging) }
                    try manager.copyItem(at: source, to: staging)
                    guard try hashFile(staging) == digest else {
                        throw CrateError("The source file changed during export. Try again when it finishes copying.")
                    }
                    try manager.moveItem(at: staging, to: destination)
                    copied += 1
                    let path = destination.resolvingSymlinksInPath().standardizedFileURL
                    verifiedOutputs.insert(path)
                    exportedByDigest[digest, default: []].append(path)
                    target = path
                }
                if let destination = target {
                    let duration = item.track.duration.flatMap { $0.isFinite && $0 > 0 && $0 < 1_000_000 ? Int($0) : nil } ?? -1
                    let title = "\(item.track.artist) - \(item.track.title)".components(separatedBy: .newlines).joined(separator: " ")
                    lines.append("#EXTINF:\(duration),\(title)")
                    lines.append(destination.path)
                    files[item.track.id] = destination
                }
            } catch {
                failures.append("\(item.track.title): \(error.localizedDescription)")
            }
        }

        let output: URL?
        if files.isEmpty {
            output = nil
        } else {
            let id = String(checksum(Data(playlist.id.utf8)).prefix(10))
            let suffix = selection ? " — Selection" : ""
            let name = "\(cleanName(playlist.name))\(suffix) [\(id)].m3u8"
            let path = root.appendingPathComponent(name)
            try (lines.joined(separator: "\n") + "\n").write(to: path, atomically: true, encoding: .utf8)
            output = path
        }
        return ExportReport(playlist: output, copied: copied, reused: reused, missing: missing, files: files, failures: failures)
    }

    private static func hashFile(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1_048_576), !data.isEmpty {
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func cleanName(_ value: String) -> String {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let name = value.components(separatedBy: invalid).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var prefix = ""
        for character in name {
            guard prefix.utf8.count + String(character).utf8.count <= 90 else { break }
            prefix.append(character)
        }
        return prefix.isEmpty ? "Playlist" : prefix
    }
}
