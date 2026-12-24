import ComposableArchitecture
import Foundation
import ImageIO
import os

/// The Mac's `index.json` in `Photography/.MobileMirror`: personas and photoshoots, already in display order.
struct MirrorIndex: Equatable, Sendable, Decodable {
    struct Persona: Equatable, Sendable, Identifiable, Decodable {
        var id: String
        var name: String

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        }

        private enum CodingKeys: String, CodingKey { case id, name }
    }

    var version: Int?
    var personas: [Persona]
    var photoshoots: [PhotoshootSummary]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try? c.decodeIfPresent(Int.self, forKey: .version)
        personas = c.lossy(.personas)
        photoshoots = c.lossy(.photoshoots)
    }

    private enum CodingKeys: String, CodingKey { case version, personas, photoshoots }
}

/// One photoshoot as the index lists it; `cover` is relative to `.MobileMirror`.
struct PhotoshootSummary: Equatable, Sendable, Identifiable, Decodable {
    var id: String
    var name: String
    var persona: String
    var created: String?
    var kind: String?
    var cover: String?
    var originals: Int
    var finals: Int
    var stamp: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        persona = try c.decode(String.self, forKey: .persona)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? id
        created = try? c.decodeIfPresent(String.self, forKey: .created)
        kind = try? c.decodeIfPresent(String.self, forKey: .kind)
        cover = try? c.decodeIfPresent(String.self, forKey: .cover)
        originals = (try? c.decodeIfPresent(Int.self, forKey: .originals)) ?? 0
        finals = (try? c.decodeIfPresent(Int.self, forKey: .finals)) ?? 0
        stamp = (try? c.decodeIfPresent(String.self, forKey: .stamp)) ?? ""
    }

    private enum CodingKeys: String, CodingKey { case id, name, persona, created, kind, cover, originals, finals, stamp }
}

/// One photoshoot's `manifest.json`; every `file` is relative to the photoshoot's own folder.
struct PhotoshootManifest: Equatable, Sendable, Decodable {
    var version: Int?
    var originals: [MirrorPhoto]
    var finals: [MirrorPhoto]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try? c.decodeIfPresent(Int.self, forKey: .version)
        originals = c.lossy(.originals)
        finals = c.lossy(.finals)
    }

    private enum CodingKeys: String, CodingKey { case version, originals, finals }
}

struct MirrorPhoto: Equatable, Sendable, Identifiable, Decodable {
    var name: String
    var file: String
    var edited: Bool
    var id: String { file }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        file = try c.decode(String.self, forKey: .file)
        // Never let a manifest point outside its own photoshoot folder.
        guard MirrorReader.isContained(file) else {
            throw DecodingError.dataCorruptedError(forKey: .file, in: c, debugDescription: "path leaves the photoshoot")
        }
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? (file as NSString).lastPathComponent
        edited = (try? c.decodeIfPresent(Bool.self, forKey: .edited)) ?? false
    }

    private enum CodingKeys: String, CodingKey { case name, file, edited }
}

/// One bad entry from a newer or half-written Mac file is skipped, never the whole list.
private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) { value = try? T(from: decoder) }
}

private extension KeyedDecodingContainer {
    func lossy<T: Decodable>(_ key: Key) -> [T] {
        (try? decodeIfPresent([Lossy<T>].self, forKey: key))?.compactMap(\.value) ?? []
    }
}

enum MirrorError: LocalizedError, Equatable {
    case folder
    case noMirror
    case waiting
    case unreadable
    case newer

    var errorDescription: String? {
        switch self {
        case .folder: "Could not open the Photography folder. Choose it again."
        case .noMirror: "No photoshoots from the Mac in this folder yet."
        case .waiting: "Still arriving from iCloud. Pull to refresh in a moment."
        case .unreadable: "Could not read the photoshoots from the Mac."
        case .newer: "These photoshoots were shared by a newer Mac app. Update LightTable."
        }
    }
}

/// Read-only access to the mirror: every read is coordinated, and a file still in iCloud is asked for and waited on
/// (polled, so nothing has to be torn down when a view goes away). Nothing here ever writes into the mirror.
enum MirrorReader {
    static let indexName = "index.json"
    static let manifestName = "manifest.json"

    static func index(in mirror: URL) async throws -> MirrorIndex {
        // The picked folder itself: the mirror inside it may simply not exist yet.
        guard FileManager.default.isReadableFile(atPath: mirror.deletingLastPathComponent().path) else { throw MirrorError.folder }
        let url = mirror.appending(path: indexName)
        // A hidden iCloud folder may not be listed on this phone yet: ask for the index and wait before calling it missing.
        do {
            try await waitUntilLocal(url, timeout: .seconds(20))
        } catch {
            throw present(url) ? MirrorError.waiting : MirrorError.noMirror
        }
        return try decode(MirrorIndex.self, from: await data(at: url), version: \.version)
    }

    static func manifest(in mirror: URL, for photoshoot: PhotoshootSummary) async throws -> PhotoshootManifest {
        guard let url = folder(of: photoshoot, in: mirror).flatMap({ file(manifestName, in: $0) }) else { throw MirrorError.unreadable }
        return try decode(PhotoshootManifest.self, from: await data(at: url), version: \.version)
    }

    static func folder(of photoshoot: PhotoshootSummary, in mirror: URL) -> URL? {
        file(photoshoot.persona + "/" + photoshoot.id, in: mirror)
    }

    /// `relative` inside `base`, or nil for an empty, absolute or `..` path.
    static func file(_ relative: String, in base: URL) -> URL? {
        isContained(relative) ? base.appending(path: relative) : nil
    }

    static func isContained(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        return !relative.isEmpty && !relative.hasPrefix("/") && !parts.contains("..") && !parts.contains("")
    }

    /// A downsampled image once the file is on this phone; nil if it never arrives (or the view went away first).
    static func image(at url: URL, maxPixels: Int) async -> CGImage? {
        do { try await waitUntilLocal(url, timeout: .seconds(300)) } catch { return nil }
        return await Task.detached(priority: .userInitiated) {
            var image: CGImage?
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) {
                image = ImageIOCodec.thumbnail($0, maxPixels: maxPixels)
            }
            return image
        }.value
    }

    // MARK: Files

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data, version: KeyPath<T, Int?>) throws -> T {
        guard let value = try? JSONDecoder().decode(type, from: data) else { throw MirrorError.unreadable }
        if let found = value[keyPath: version], found > 1 { throw MirrorError.newer }
        return value
    }

    private static func data(at url: URL) async throws -> Data {
        try await waitUntilLocal(url, timeout: .seconds(20))
        let read = await Task.detached(priority: .userInitiated) { RecipeFolder.coordinatedData(url) }.value
        guard let read else { throw MirrorError.unreadable }
        return read
    }

    /// The file itself, or iCloud's placeholder for one not downloaded yet.
    private static func present(_ url: URL) -> Bool {
        let fm = FileManager.default
        let placeholder = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        return fm.fileExists(atPath: url.path) || fm.fileExists(atPath: placeholder.path)
    }

    /// `RecipeFolder.arrived` also starts the download of a file that is not here yet. Outside iCloud a missing file
    /// will never arrive, so that fails at once instead of waiting out the timeout.
    private static func waitUntilLocal(_ url: URL, timeout: Duration) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        let iCloud = inICloud(url)
        while !RecipeFolder.arrived(url) {
            guard iCloud else { throw MirrorError.unreadable }
            guard clock.now < deadline else { throw MirrorError.waiting }
            try await Task.sleep(for: .milliseconds(750))
        }
    }

    /// Judged by the nearest folder that exists, since the file (or its whole folder) may not be listed here yet.
    private static func inICloud(_ url: URL) -> Bool {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        return FileManager.default.isUbiquitousItem(at: probe) || probe.path.contains("/Mobile Documents/")
    }
}

/// The Photography folder the user picks once in iCloud Drive. The Files picker hides dot-folders, so the mirror is
/// found inside it. Its own bookmark, apart from the Recipes one.
enum PhotographyFolder {
    static let bookmarkKey = "photographyFolderBookmark"
    static let mirrorName = ".MobileMirror"

    static func mirror(in folder: URL) -> URL {
        folder.lastPathComponent == mirrorName ? folder : folder.appending(path: mirrorName, directoryHint: .isDirectory)
    }

    private static let opened = OSAllocatedUnfairLock<URL?>(initialState: nil)

    /// Keeps the folder's security scope open while the app runs, since every tile and the viewer read inside it.
    static func open(_ folder: URL) -> URL {
        opened.withLock { current in
            guard current != folder else { return }
            current?.stopAccessingSecurityScopedResource()
            current = folder.startAccessingSecurityScopedResource() ? folder : nil
        }
        return mirror(in: folder)
    }
}

struct PhotoshootMirror: Sendable {
    /// The mirror folder, or why there is none.
    var locate: @Sendable () -> RecipeFolder.Resolution
    var remember: @Sendable (URL) throws -> Void
    var index: @Sendable (URL) async throws -> MirrorIndex
    var manifest: @Sendable (URL, PhotoshootSummary) async throws -> PhotoshootManifest
}

extension PhotoshootMirror: DependencyKey {
    static let liveValue = PhotoshootMirror(
        locate: {
            switch RecipeFolder.resolve(key: PhotographyFolder.bookmarkKey) {
            case .none: .none
            case .stale: .stale
            case .folder(let folder): .folder(PhotographyFolder.open(folder))
            }
        },
        remember: { folder in
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            try RecipeFolder.saveBookmark(for: folder, key: PhotographyFolder.bookmarkKey)
        },
        index: { try await MirrorReader.index(in: $0) },
        manifest: { try await MirrorReader.manifest(in: $0, for: $1) })

    static let testValue = PhotoshootMirror(
        locate: { .none },
        remember: { _ in },
        index: { try await MirrorReader.index(in: $0) },
        manifest: { try await MirrorReader.manifest(in: $0, for: $1) })
}

extension DependencyValues {
    var photoshootMirror: PhotoshootMirror {
        get { self[PhotoshootMirror.self] }
        set { self[PhotoshootMirror.self] = newValue }
    }
}
