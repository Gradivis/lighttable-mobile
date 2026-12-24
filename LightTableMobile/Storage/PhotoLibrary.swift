import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers

/// One imported photo: a folder `<id>/` in the app's own sandbox holding `original.<ext>` and its sidecar beside it.
///
/// Only `id` and `originalName` identify it; every URL is derived from `root`, so a reinstall or a moved sandbox
/// container never leaves a stale absolute path behind.
struct PhotoItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let root: URL
    let originalName: String
    let importedAt: Date

    /// `<id>/original.<ext>`, relative to the library root.
    var relativePath: String { id.uuidString + "/" + originalName }
    var folder: URL { root.appending(path: id.uuidString, directoryHint: .isDirectory) }
    var originalURL: URL { root.appending(path: relativePath) }

    /// The edit recipe lives next to the copy (the editor owns its contents; v1 stores a version stub).
    var sidecarURL: URL { folder.appending(path: "edit.json") }

    /// A small JPEG made at import so the grid never decodes the original.
    var thumbnailURL: URL { folder.appending(path: "thumb.jpg") }

    /// The edited version's small JPEG, written when the editor closes on an edit; `thumb.jpg` is never replaced.
    var editedThumbnailURL: URL { folder.appending(path: "thumb-edit.jpg") }

    /// The grid's tile: the edited version when there is one, else the import thumbnail.
    var gridThumbnailURL: URL {
        FileManager.default.fileExists(atPath: editedThumbnailURL.path) ? editedThumbnailURL : thumbnailURL
    }
}

/// The sandbox library: import copies bytes in, nothing references the Photos library or the source file afterwards.
struct PhotoLibrary: Sendable {
    let root: URL

    static let supportedTypes: [UTType] = [.jpeg, .heic, .heif, .png, .rawImage]

    static var live: PhotoLibrary {
        PhotoLibrary(root: URL.documentsDirectory.appending(path: "Library", directoryHint: .isDirectory))
    }

    enum ImportError: Error, Equatable {
        case notAnImage
    }

    func items() -> [PhotoItem] {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        return folders.compactMap(item(in:)).sorted { $0.importedAt > $1.importedAt }
    }

    @discardableResult
    func importFile(at source: URL, consuming: Bool = false) throws -> PhotoItem {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        return try store(ext: source.pathExtension, write: {
            if consuming { try FileManager.default.moveItem(at: source, to: $0) } else { try FileManager.default.copyItem(at: source, to: $0) }
        })
    }

    static let thumbnailPixels = 512

    /// Writes `thumb.jpg` from a RAF's embedded JPEG or ImageIO (embedded preview for RAW); false when neither reads it.
    func makeThumbnail(for item: PhotoItem) -> Bool {
        let isRAW = UTType(filenameExtension: item.originalURL.pathExtension)?.conforms(to: .rawImage) == true
        guard let image = RafPreview.image(item.originalURL, maxPixelSize: Self.thumbnailPixels)
                ?? ImageIOCodec.thumbnail(item.originalURL, maxPixels: Self.thumbnailPixels, preferEmbedded: isRAW) else { return false }
        return storeThumbnail(image, for: item)
    }

    @discardableResult
    func storeThumbnail(_ image: CGImage, for item: PhotoItem) -> Bool {
        (try? ImageIOCodec.write(image, as: .jpeg(quality: 0.8), to: item.thumbnailURL)) != nil
    }

    /// Atomic, so the grid never reads a half-written tile.
    func storeEditedThumbnail(_ image: CGImage, for item: PhotoItem) throws {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ImageIOCodec.CodecError.cannotEncode }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ImageIOCodec.CodecError.cannotEncode }
        try (data as Data).write(to: item.editedThumbnailURL, options: .atomic)
    }

    func removeEditedThumbnail(for item: PhotoItem) {
        try? FileManager.default.removeItem(at: item.editedThumbnailURL)
    }

    /// Written after the sidecar's last save, so it already shows the current edit.
    func editedThumbnailIsCurrent(for item: PhotoItem) -> Bool {
        func modified(_ url: URL) -> Date? { try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        guard let thumb = modified(item.editedThumbnailURL), let edit = modified(item.sidecarURL) else { return false }
        return thumb >= edit
    }

    @discardableResult
    func importData(_ data: Data, fileExtension: String) throws -> PhotoItem {
        try store(ext: fileExtension, write: { try data.write(to: $0, options: .atomic) })
    }

    func delete(_ item: PhotoItem) throws {
        try FileManager.default.removeItem(at: item.folder)
    }

    private func store(ext: String, write: (URL) throws -> Void) throws -> PhotoItem {
        let id = UUID()
        let folder = root.appending(path: id.uuidString, directoryHint: .isDirectory)
        let name = "original." + (ext.isEmpty ? "jpg" : ext.lowercased())
        let original = folder.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try write(original)
            guard Self.looksLikeImage(original) else { throw ImportError.notAnImage }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        try Data(#"{"version":1}"#.utf8).write(to: folder.appending(path: "edit.json"), options: .atomic)
        return PhotoItem(id: id, root: root, originalName: name, importedAt: .now)
    }

    /// ImageIO decodes it, or it is a RAW type that only the engine's own decoder reads.
    private static func looksLikeImage(_ url: URL) -> Bool {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 { return true }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true
    }

    /// Resolves a stored `<id>/original.<ext>` against this root; nil when the file is gone.
    func item(atRelativePath path: String) -> PhotoItem? {
        item(in: root.appending(path: path).deletingLastPathComponent())
    }

    private func item(in folder: URL) -> PhotoItem? {
        guard let id = UUID(uuidString: folder.lastPathComponent),
              let original = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                  .first(where: { $0.deletingPathExtension().lastPathComponent == "original" })
        else { return nil }
        let date = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
        return PhotoItem(id: id, root: root, originalName: original.lastPathComponent, importedAt: date)
    }
}
