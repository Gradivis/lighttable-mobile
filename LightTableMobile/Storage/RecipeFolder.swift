import CryptoKit
import Darwin
import Foundation
import LightTableKit

/// The recipes the editor offers, where they came from, and anything the user should know about reading them.
struct RecipeListing: Equatable, Sendable {
    var presets: [EditPreset] = []
    var source = "Bundled"
    var error: String?
    /// Presets the Mac's index lists that have not arrived from iCloud yet ("N waiting for iCloud").
    var pending = 0
}

/// Recipes (`.lcpreset`) from the Mac. The Mac is their only editor: it keeps them in its own folder and copies them one
/// way into the iCloud Drive folder the user chose here (`Photos/LightTable/Recipes`), with an `index.json` listing
/// each by name and sha256, written last. On load (opening the editor or the Presets tool, launch, coming to the front;
/// never in the background) this app reads that index into its own local copy, `Application Support/Records/`, which is
/// replaced whole, in one rename, once every listed file has arrived and matches. Nothing is ever written to iCloud, and
/// anything changed in the local copy is replaced at the next new index.
enum RecipeFolder {
    static let bookmarkKey = "recipesFolderBookmark"
    static let indexName = "index.json"
    static let recipesName = "Recipes"

    enum Resolution: Equatable {
        case none
        case folder(URL)
        case stale
    }

    /// The local copy in use: `index.json` (the one it was made from) and `Recipes/`.
    static var records: URL { URL.applicationSupportDirectory.appending(path: "Records", directoryHint: .isDirectory) }
    /// Where the engine reads the presets from.
    static var mirror: URL { presets(in: records) }
    static func presets(in records: URL) -> URL { records.appending(path: recipesName, directoryHint: .isDirectory) }

    /// Every `.lcpreset` in the app bundle.
    static func bundled(in bundle: Bundle = .main) -> [EditPreset] {
        bundle.resourceURL.map { EditPresetLibrary.read(folder: $0).presets } ?? []
    }

    /// `key` lets another picked folder (Photoshoots' Photography folder) keep its own bookmark the same way.
    static func saveBookmark(for folder: URL, key: String = bookmarkKey, defaults: UserDefaults = .standard) throws {
        defaults.set(try folder.bookmarkData(), forKey: key)
    }

    /// A stale or unresolvable bookmark is dropped so the user is asked again.
    static func resolve(key: String = bookmarkKey, defaults: UserDefaults = .standard) -> Resolution {
        guard let data = defaults.data(forKey: key) else { return .none }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale), !stale else {
            defaults.removeObject(forKey: key)
            return .stale
        }
        return .folder(url)
    }

    static func load(defaults: UserDefaults = .standard, records: URL = RecipeFolder.records, bundle: Bundle = .main) async -> RecipeListing {
        let bundled = RecipeListing(presets: bundled(in: bundle))
        switch resolve(defaults: defaults) {
        case .none:
            return bundled
        case .stale:
            var listing = bundled
            listing.error = "Presets folder moved. Choose it again."
            return listing
        case .folder(let folder):
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            let waiting: Int
            do {
                waiting = try refresh(from: folder, into: records)
            } catch {
                var listing = bundled
                listing.error = "Could not read the presets folder."
                return listing
            }
            let presets = EditPresetLibrary.read(folder: presets(in: records)).presets
            let wait = waiting > 0 ? "\(waiting) waiting for iCloud" : nil
            guard !presets.isEmpty else {
                var listing = bundled
                listing.pending = waiting
                listing.error = wait.map { "\($0)." } ?? "No presets from the Mac in the chosen folder yet."
                return listing
            }
            let place = folder.pathComponents.suffix(2).joined(separator: "/")
            let count = presets.count
            return RecipeListing(presets: presets, source: "\(count) preset\(count == 1 ? "" : "s"), from \(place)" + (wait.map { ", \($0)" } ?? ""),
                                 pending: waiting)
        }
    }

    // MARK: Read on load

    /// Only one refresh at a time touches the staging folder (the editor and the scene can both ask).
    private static let refreshing = NSLock()

    /// Reads `folder/index.json` and, when its generation is new and every listed preset has arrived and matches its
    /// sha256, makes them the local copy in `records`. Returns how many are still waiting for iCloud (the previous copy
    /// stays in use meanwhile). Throws only when the folder can't be read at all.
    static func refresh(from folder: URL, into records: URL) throws -> Int {
        refreshing.lock()
        defer { refreshing.unlock() }
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: folder.path) else { throw CocoaError(.fileReadNoPermission) }
        let indexURL = folder.appending(path: indexName)
        // No index.json at all: the Mac has not copied its presets here yet, so there is nothing to wait for.
        guard fm.fileExists(atPath: indexURL.path) || fm.fileExists(atPath: folder.appending(path: ".\(indexName).icloud").path) else { return 0 }
        guard arrived(indexURL) else { return 1 }
        guard let indexData = coordinatedData(indexURL), let index = Index(indexData) else {
            // One this version can't read (a newer Mac app): the copy in use stays.
            return 0
        }
        let current = coordinatedData(records.appending(path: indexName)).flatMap(Index.init)
        // The same presets (names and sha256) need no new copy: a generation number alone is never trusted (a Mac whose
        // mirror-state was reset counts from 0 again). The Mac's generation also moves for its other records (a rating),
        // so a new number with the same presets only updates the local index.
        if let current, current.presets == index.presets, fm.fileExists(atPath: presets(in: records).path) {
            if current.generation != index.generation { try indexData.write(to: records.appending(path: indexName), options: .atomic) }
            return 0
        }
        var files: [(name: String, data: Data)] = []
        var waiting: [String] = []
        for entry in index.presets {
            let url = folder.appending(path: entry.name)
            guard arrived(url), let data = coordinatedData(url), sha256(data) == entry.sha256 else {
                // Not downloaded yet, or still the copy before the Mac's newest (iCloud brings the file and the index separately).
                waiting.append(entry.name)
                continue
            }
            files.append((entry.name, data))
        }
        guard waiting.isEmpty else {
            DiagnosticsLog.liveValue.record("presets waiting for iCloud (generation \(index.generation)): \(waiting.joined(separator: ", "))")
            return waiting.count
        }

        let staging = records.deletingLastPathComponent().appending(path: records.lastPathComponent + ".staging", directoryHint: .isDirectory)
        // A staging folder left by a run that stopped half-way is this app's own copy: started again from nothing.
        if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
        try fm.createDirectory(at: presets(in: staging), withIntermediateDirectories: true)
        for file in files {
            let copy = presets(in: staging).appending(path: file.name)
            // Only files that parse go in: the engine imports every one, and one bad file fails the whole import.
            guard case .success(let parsed, _) = EditPresetLibrary.parse(file.data, file: copy), !parsed.isEmpty else { continue }
            try file.data.write(to: copy)
            // An unchanged preset keeps its time, so the engine (which re-imports by time) does not start again for it.
            let before = presets(in: records).appending(path: file.name)
            if (try? Data(contentsOf: before)) == file.data, let time = try? fm.attributesOfItem(atPath: before.path)[.modificationDate] {
                try fm.setAttributes([.modificationDate: time], ofItemAtPath: copy.path)
            }
        }
        // Last, so a staging folder with its index.json in it is always complete.
        try indexData.write(to: staging.appending(path: indexName))
        try swap(staging, into: records)
        return 0
    }

    /// ST1e staging swap (for review). Makes the complete `staging` folder the copy in use with ONE rename:
    /// - With a copy already at `records`, `renamex_np(RENAME_SWAP)` exchanges the two folders atomically (same volume, the
    ///   app's own Application Support), so a reader of `records` sees the whole old copy or the whole new one, never a
    ///   mix and never nothing. The old copy, now at `staging`, is then removed: it is this app's own copy of the Mac's
    ///   presets, never a file the user made, and a later failure to remove it only leaves it for the next refresh.
    /// - The first time there is nothing to exchange with, and a plain rename does it.
    /// If the rename fails, `records` is untouched and the error is thrown (the previous copy stays in use).
    static func swap(_ staging: URL, into records: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: records.path) else {
            try fm.createDirectory(at: records.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: staging, to: records)
            return
        }
        guard renamex_np(staging.path, records.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try? fm.removeItem(at: staging)
    }

    /// The Mac's index.json (version 1): its generation and the presets it lists, by name and sha256.
    struct Index: Equatable {
        struct Entry: Equatable {
            var name: String
            var sha256: String
        }

        var generation: Int
        var presets: [Entry]

        init?(_ data: Data) {
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["version"] as? Int == 1,
                  let generation = json["generation"] as? Int, let files = json["files"] as? [[String: Any]] else { return nil }
            self.generation = generation
            presets = files.compactMap { file in
                guard file["kind"] as? String == "preset", let name = file["name"] as? String, let sha = file["sha256"] as? String,
                      name.hasSuffix(".lcpreset"), !name.hasPrefix("."), !name.contains("/") else { return nil }
                return Entry(name: name, sha256: sha)
            }
        }
    }

    /// Downloaded and current; one not (still in iCloud, or an older version on this phone) is asked for.
    static func arrived(_ url: URL) -> Bool {
        let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
        // No status: not an iCloud file at all (a local folder, the tests), so it is as it is.
        if status == nil, FileManager.default.fileExists(atPath: url.path) { return true }
        if status == .current { return true }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        return false
    }

    static func coordinatedData(_ url: URL) -> Data? {
        var data: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { data = try? Data(contentsOf: $0) }
        return data
    }

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
