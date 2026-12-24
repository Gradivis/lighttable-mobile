import CoreGraphics
import Foundation
import LightTableEngineKit
import LightTableKit
import os

/// The one engine session, on its own serial queue (the engine is not safe to call concurrently). Photos are imported
/// into the engine's library on first use; each keeps its base settings so any recipe can be rebuilt from scratch.
final class EngineHost: @unchecked Sendable {
    static let shared = EngineHost()

    private final class Photo {
        let id: UInt64
        let base: Any
        var applied: EditRecipe?
        init(id: UInt64, base: Any) { self.id = id; self.base = base }
    }

    enum HostError: LocalizedError {
        case badReply(String)
        case engine(command: String, detail: String)
        case unreadable(String)
        var errorDescription: String? {
            switch self {
            case .badReply(let what): "Engine gave an unusable reply (\(what))."
            case .unreadable(let reason): "This photo can't be opened for editing: \(reason)"
            case .engine(let command, let detail): "Engine error in \(command): \(detail)"
            }
        }
    }

    /// Where the Presets folder's copies live; read when the session opens so a render that beats `importPresets` still finds them.
    private let presetMirror: URL

    init(presetMirror: URL = RecipeFolder.mirror) { self.presetMirror = presetMirror }

    private let queue = DispatchQueue(label: "com.hyperhumans.lighttablemobile.engine", qos: .userInitiated)
    /// The newest request number; a draft or proxy render that is no longer the newest is dropped before it runs.
    private let newest = OSAllocatedUnfairLock(initialState: UInt64(0))
    /// Region renders only drop each other, so a zoom move never cancels the proxy render a slider is waiting for.
    private let newestRegion = OSAllocatedUnfairLock(initialState: UInt64(0))

    private let stats = OSAllocatedUnfairLock<RenderStats?>(initialState: nil)
    /// Engine sessions this host has opened, and whether the one `trim` let go of still exists, for the tests.
    private let opens = OSAllocatedUnfairLock(initialState: 0)
    var sessionsOpened: Int { opens.withLock { $0 } }
    private weak var trimmed: LightTableEngineSession?
    var trimmedSessionAlive: Bool { queue.sync { trimmed != nil } }
    var lastRender: RenderStats? { stats.withLock { $0 } }

    // Confined to `queue`.
    private var session: LightTableEngineSession?
    private var photos: [URL: Photo] = [:]
    private var importedPresets: [String: TimeInterval] = [:]

    private static func note(_ text: String) { DiagnosticsLog.liveValue.record(text) }

    /// Drops the engine session and everything it caches, so a full-size export starts from the lowest memory the app can offer.
    func trim() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                Self.note("engine trim: \(self.photos.count) photos, session \(self.session == nil ? "closed" : "open")")
                self.trimmed = self.session
                self.session = nil
                self.photos = [:]
                self.importedPresets = [:]
                continuation.resume()
            }
        }
    }

    /// `noCrop`: the whole oriented photo, unturned (flips kept), as the crop tool draws it.
    func render(_ original: URL, _ recipe: EditRecipe, _ quality: EngineClient.Quality, noCrop: Bool = false) async throws -> EngineRender {
        let ticket = newest.withLock { $0 += 1; return $0 }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if case .full = quality {} else if ticket < self.newest.withLock({ $0 }) {
                    return continuation.resume(throwing: CancellationError())
                }
                let result = Result { try self.renderSync(original, recipe, quality, noCrop, ticket) }
                if case .failure(let error) = result, !(error is CancellationError) { Self.note("render \(quality) failed: \(error)") }
                continuation.resume(with: result)
            }
        }
    }

    func renderRegion(_ original: URL, _ recipe: EditRecipe, _ region: RegionRequest, draft: Bool, noCrop: Bool = false) async throws -> EngineRender {
        let ticket = newest.withLock { $0 += 1; return $0 }
        newestRegion.withLock { $0 = ticket }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if ticket < self.newestRegion.withLock({ $0 }) { return continuation.resume(throwing: CancellationError()) }
                continuation.resume(with: Result { try self.renderRegionSync(original, recipe, region, draft, noCrop, ticket) })
            }
        }
    }

    /// One crop or turn command (`crop.*`, `photo.rotate*`, `photo.flip*`) on the photo at `recipe`; returns the framing the
    /// engine holds after it. `params` is the command's JSON object.
    func perform(_ original: URL, _ recipe: EditRecipe, _ name: String, _ params: String) async throws -> EditRecipe.Crop {
        try await edit(original, recipe, name, params).crop ?? EditRecipe.Crop()
    }

    /// One crop, turn or spot command (`spot.add`, `spot.delete`, ...) on the photo at `recipe`: the recipe after it, its
    /// crop and spots as the engine holds them (a turn turns the spots too).
    func edit(_ original: URL, _ recipe: EditRecipe, _ name: String, _ params: String) async throws -> EditRecipe {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try self.performSync(original, recipe, name, params) })
            }
        }
    }

    /// The engine renders and encodes the file itself (`app.export`); full size, in strips past 8 Mpx.
    func export(_ original: URL, _ recipe: EditRecipe, _ request: ExportRequest) async throws -> ExportedFile {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    let session = try self.openSession()
                    let photo = try self.open(original, in: session)
                    try self.apply(recipe, to: photo, in: session)
                    let reply = try self.command("app.export", request.params(id: photo.id), in: session) as? [String: Any]
                    guard let path = reply?["path"] as? String else { throw HostError.badReply("app.export") }
                    if let why = reply?["gpuFallback"] { Self.note("export on the CPU: \(why)") }
                    return ExportedFile(url: URL(fileURLWithPath: path), width: reply?["width"] as? Int ?? 0,
                                        height: reply?["height"] as? Int ?? 0)
                })
            }
        }
    }

    /// No ticket: a tile never drops a pending editor render, and is never dropped by one. The editor asks for one at a time.
    func thumbnail(_ original: URL, _ recipe: EditRecipe, edge: Int) async throws -> CGImage {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    let session = try self.openSession()
                    let photo = try self.open(original, in: session)
                    try self.apply(recipe, to: photo, in: session)
                    let image = try session.render(photoID: photo.id, maxWidth: UInt32(edge), maxHeight: UInt32(edge))
                    guard let cg = Self.cgImage(image) else { throw HostError.badReply("pixels") }
                    return cg
                })
            }
        }
    }

    /// Folder recipes can change while the session lives: import files not yet imported at their current modification time.
    /// A preset gone from `files` or changed since it was imported is taken out of the engine by starting a fresh session.
    func importPresets(_ files: [URL]) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.importPresetsSync(files)
                continuation.resume()
            }
        }
    }

    private func importPresetsSync(_ files: [URL]) {
        if session != nil, presetsDropped(files) {
            // ST1e: the engine has no way to forget one preset (LightTable's wrapper does not allow `preset.delete`), and
            // importing a changed file again adds it under a fresh id beside the old one. So the session is started again
            // and re-imports the presets from scratch (bundled + the local copy); photos re-open from their edit.json,
            // as after `trim()`.
            Self.note("preset set shrank or changed: fresh engine session")
            session = nil
            photos = [:]
            importedPresets = [:]
        }
        guard let session = try? openSession() else { return }
        let fresh = notYetImported(files)
        if !fresh.isEmpty {
            Self.note("preset import: \(fresh.count) files")
            _ = try? command("preset.import", ["paths": fresh], in: session)
        }
    }

    /// An imported preset (not a bundled one, which every session has) that is no longer in `files`, or is there at a
    /// different modification time.
    private func presetsDropped(_ files: [URL]) -> Bool {
        let now = Dictionary(files.map { ($0.path, Self.stamp($0)) }, uniquingKeysWith: { a, _ in a })
        let bundled = Set(RecipeFolder.bundled().map(\.file.path))
        return importedPresets.contains { path, stamp in !bundled.contains(path) && now[path] != stamp }
    }

    private static func stamp(_ url: URL) -> TimeInterval {
        ((try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast).timeIntervalSince1970
    }

    /// The engine's own presets, for the tests (`presets.list`).
    func presetIDs() async -> [String] {
        await withCheckedContinuation { continuation in
            queue.async {
                let reply = (try? self.openSession()).flatMap { try? self.command("presets.list", [:], in: $0) }
                continuation.resume(returning: (reply as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
            }
        }
    }

    private func notYetImported(_ files: [URL]) -> [String] {
        var fresh: [String] = []
        for url in files {
            let stamp = Self.stamp(url)
            if importedPresets.updateValue(stamp, forKey: url.path) != stamp { fresh.append(url.path) }
        }
        return fresh
    }

    // MARK: On the queue

    private func performSync(_ original: URL, _ recipe: EditRecipe, _ name: String, _ params: String) throws -> EditRecipe {
        let object = try JSONSerialization.jsonObject(with: Data(params.utf8)) as? [String: Any] ?? [:]
        Self.note("command \(name): params \(object.keys.sorted()), available \(os_proc_available_memory() / 1_000_000) MB")
        let session = try openSession()
        let photo = try open(original, in: session)
        try apply(recipe, to: photo, in: session)
        // `apply` skips the select when the recipe is already in; a turn acts on the selection.
        _ = try command("library.select", ["ids": [photo.id], "active": photo.id], in: session)
        photo.applied = nil
        _ = try command(name, object, in: session)
        let document = try command("develop.get", [:], in: session)
        guard let crop = EditRecipe.Crop(document: document) else { throw HostError.badReply("develop.get") }
        let spots = EditRecipe.Spot.list(document: document)
        var now = recipe
        now.crop = crop
        if recipe.spots != nil || !spots.isEmpty { now.spots = spots }
        photo.applied = now
        return now
    }

    private func renderRegionSync(_ original: URL, _ recipe: EditRecipe, _ region: RegionRequest, _ draft: Bool, _ noCrop: Bool,
                                  _ ticket: UInt64) throws -> EngineRender {
        let session = try openSession()
        let photo = try open(original, in: session)
        try apply(recipe, to: photo, in: session)
        let image = try session.renderRegion(photoID: photo.id, fullWidth: UInt32(region.fullWidth), fullHeight: UInt32(region.fullHeight),
                                             x: UInt32(region.x), y: UInt32(region.y), width: UInt32(region.width),
                                             height: UInt32(region.height), draft: draft, noCrop: noCrop, requestID: ticket)
        guard let cg = Self.cgImage(image) else { throw HostError.badReply("pixels") }
        return EngineRender(image: cg)
    }

    private func renderSync(_ original: URL, _ recipe: EditRecipe, _ quality: EngineClient.Quality, _ noCrop: Bool, _ ticket: UInt64) throws -> EngineRender {
        let session = try openSession()
        let photo = try open(original, in: session)
        try apply(recipe, to: photo, in: session)
        let image: EngineImage
        let started = ContinuousClock.now
        if case .draft = quality {} else { Self.note("render start \(quality)") }
        switch quality {
        case .draft(let edge):
            image = try session.render(photoID: photo.id, maxWidth: UInt32(edge), maxHeight: UInt32(edge), draft: true, noCrop: noCrop, requestID: ticket)
        case .proxy(let edge):
            image = try session.render(photoID: photo.id, maxWidth: UInt32(edge), maxHeight: UInt32(edge), noCrop: noCrop, requestID: ticket)
        case .full(let cap):
            // 0 x 0 is the photo's own size: a single lt_render, never tiles.
            image = try session.render(photoID: photo.id, maxWidth: UInt32(cap ?? 0), maxHeight: UInt32(cap ?? 0), noCrop: noCrop, requestID: ticket)
        }
        let elapsed = started.duration(to: .now)
        stats.withLock { $0 = RenderStats(seconds: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18,
                                          usedCPU: image.gpuFallback) }
        guard let cg = Self.cgImage(image) else { throw HostError.badReply("pixels") }
        if case .draft = quality { return EngineRender(image: cg) }
        Self.note("render end \(quality): \(image.width)x\(image.height), \(String(format: "%.2f", stats.withLock { $0?.seconds ?? 0 })) s, cpu \(image.gpuFallback)")
        return EngineRender(image: cg, controls: try controlValues(in: session))
    }

    private func openSession() throws -> LightTableEngineSession {
        if let session { return session }
        let folder = URL.applicationSupportDirectory.appending(path: "Engine", directoryHint: .isDirectory)
        Self.resetCatalogIfLibraryMoved(engineFolder: folder, libraryRoot: PhotoLibrary.live.root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        BundledCameraProfiles.install(into: folder)
        LightTableEngineSession.warmUpGPU()
        let config = try Self.json(["memoryBudgetMb": 1024, "configDir": folder.path, "lensDatabase": false])
        let fresh = try LightTableEngineSession(configJSON: config)
        opens.withLock { $0 += 1 }
        let mirrored = (try? FileManager.default.contentsOfDirectory(at: presetMirror, includingPropertiesForKeys: nil)) ?? []
        let files = notYetImported(Array(Set(RecipeFolder.bundled().map(\.file))) + mirrored.filter { $0.pathExtension == "lcpreset" })
        if !files.isEmpty {
            Self.note("session open: preset import \(files.count) files")
            _ = try command("preset.import", ["paths": files], in: fresh)
        }
        session = fresh
        return fresh
    }

    /// The engine's catalog stores the absolute path of each photo it imported. Edits live in each photo's sidecar, so when
    /// the sandbox container has moved (reinstall, restore) the catalog is derived data: drop it and let photos re-import.
    static func resetCatalogIfLibraryMoved(engineFolder: URL, libraryRoot: URL) {
        let marker = engineFolder.appending(path: "library-root.txt")
        let current = libraryRoot.path
        let recorded = try? String(contentsOf: marker, encoding: .utf8)
        if let recorded, recorded != current { try? FileManager.default.removeItem(at: engineFolder) }
        try? FileManager.default.createDirectory(at: engineFolder, withIntermediateDirectories: true)
        try? current.write(to: marker, atomically: true, encoding: .utf8)
    }

    private func open(_ original: URL, in session: LightTableEngineSession) throws -> Photo {
        if let known = photos[original] { return known }
        let started = ContinuousClock.now
        let file: URL
        do { file = try ImageIOCodec.engineReadable(original) } catch {
            Self.note("working copy of \(original.lastPathComponent) failed: \(error)")
            throw HostError.unreadable("the \(original.pathExtension.uppercased()) file could not be converted.")
        }
        if file != original { Self.note("working copy \(file.lastPathComponent) ready in \(started.duration(to: .now))") }
        let report = try command("library.import", ["paths": [file.path], "mode": "add"], in: session) as? [String: Any]
        let fresh = ((report?["imported"] as? [Any])?.first as? NSNumber)?.uint64Value
        let duplicate = (((report?["duplicates"] as? [[String: Any]])?.first)?["existing"] as? NSNumber)?.uint64Value
        guard let id = fresh ?? duplicate else {
            // `failed` is `[[path, reason]]`: the engine's own words for a file it could not take.
            if let reason = ((report?["failed"] as? [[Any]])?.first)?.last as? String {
                Self.note("library.import refused \(file.lastPathComponent): \(reason)")
                throw HostError.unreadable(reason)
            }
            throw HostError.badReply("import")
        }
        let look = try command("lt.look", ["id": id, "path": file.path, "defaultProfile": "lc.vivid"], in: session)
        guard let look else { throw HostError.badReply("look") }
        let photo = Photo(id: id, base: look)
        photos[original] = photo
        Self.note("photo open: \(original.deletingLastPathComponent().lastPathComponent), \(photos.count) open in session")
        return photo
    }

    /// Puts the engine's copy of the photo at exactly `recipe`, doing the least work that gets there.
    private func apply(_ recipe: EditRecipe, to photo: Photo, in session: LightTableEngineSession) throws {
        guard photo.applied != recipe else { return }
        // Half applied is not known: forgotten until all of it has gone in.
        let previous = photo.applied
        photo.applied = nil
        _ = try command("library.select", ["ids": [photo.id], "active": photo.id], in: session)
        // Only sliders moved over the same preset (and the crop and spots changed or kept, not dropped): set the changed
        // ones. Anything else rebuilds from the base look. The crop and spots go in last, so a preset never moves them.
        if let previous, previous.presetID == recipe.presetID, previous.presetAmount == recipe.presetAmount,
           Set(previous.values.keys).isSubset(of: recipe.values.keys), previous.crop == recipe.crop || recipe.crop != nil,
           previous.spots == recipe.spots || recipe.spots != nil {
            let changed = recipe.values.filter { previous.values[$0.key] != $0.value }
            if !changed.isEmpty { _ = try command("develop.set", ["values": changed], in: session) }
            if previous.crop != recipe.crop || previous.spots != recipe.spots { try applyDocument(recipe, to: photo, in: session) }
        } else {
            _ = try command("lt.replaceSettings", ["id": photo.id, "settings": photo.base], in: session)
            if let preset = recipe.presetID {
                Self.note("preset apply \(preset) at \(recipe.presetAmount)")
                _ = try command("preset.apply", ["id": preset, "amount": min(max(recipe.presetAmount, 0), 200)], in: session)
            }
            if !recipe.values.isEmpty { _ = try command("develop.set", ["values": recipe.values], in: session) }
            try applyDocument(recipe, to: photo, in: session)
        }
        photo.applied = recipe
    }

    /// The saved framing and spots written straight into the engine's document: exact, where replaying the commands would
    /// refit the crop and pick the spots' sources again.
    private func applyDocument(_ recipe: EditRecipe, to photo: Photo, in session: LightTableEngineSession) throws {
        guard recipe.crop != nil || recipe.spots != nil else { return }
        guard var document = try command("develop.get", [:], in: session) as? [String: Any] else { throw HostError.badReply("develop.get") }
        recipe.patch(&document)
        _ = try command("lt.replaceSettings", ["id": photo.id, "settings": document], in: session)
    }

    private func controlValues(in session: LightTableEngineSession) throws -> [String: Double] {
        let list = try command("develop.controls", [:], in: session) as? [[String: Any]] ?? []
        var values: [String: Double] = [:]
        for entry in list {
            if let id = entry["id"] as? String, let value = (entry["value"] as? NSNumber)?.doubleValue { values[id] = value }
        }
        return values
    }

    private func command(_ name: String, _ params: [String: Any], in session: LightTableEngineSession) throws -> Any? {
        let reply: String
        do { reply = try session.execute(name, json: try Self.json(params)) } catch {
            let detail = "\(error) \(params["id"].map { "(id \($0))" } ?? "") params: \(params.keys.sorted())"
            Self.note("engine \(name) failed: \(detail)")
            throw HostError.engine(command: name, detail: detail)
        }
        let object = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
        return object?["result"]
    }

    private static func json(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private static func cgImage(_ image: EngineImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: image.pixels as CFData) else { return nil }
        return CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.stride,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
