import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers

/// HEIC and JPEG decode and the export encode, all through Apple ImageIO. RAW goes through the engine's own decoder
/// ; until then ImageIO's RAW support is only good enough for a preview.
enum ImageIOCodec {
    enum ExportFormat: Equatable, Sendable {
        case jpeg(quality: Double)
        case png

        var type: UTType {
            switch self {
            case .jpeg: .jpeg
            case .png: .png
            }
        }

        var fileExtension: String {
            switch self {
            case .jpeg: "jpg"
            case .png: "png"
            }
        }
    }

    enum CodecError: Error { case cannotDecode, cannotEncode }

    /// Oriented, size-capped decode: also what the grid uses for thumbnails.
    static func decode(_ url: URL, maxPixels: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { throw CodecError.cannotDecode }
        return image
    }

    /// Subsampled thumbnail without a full decode or a cached bitmap; nil when ImageIO cannot read the file.
    static func thumbnail(_ url: URL, maxPixels: Int, preferEmbedded: Bool = false) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        options[preferEmbedded ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways] = true
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func dimensions(of url: URL) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return (0, 0) }
        return (props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    /// Long edge in pixels, from the file header (0 when unreadable).
    static func longEdge(of url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return 0 }
        return max(props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    struct InfoRow: Equatable, Sendable {
        let label: String
        let value: String
    }

    /// Shooting details for the Info tool. Rows the file does not carry are left out; location and every other
    /// private field is never read.
    static func infoRows(of url: URL) -> [InfoRow] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return [] }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let camera = model.lowercased().hasPrefix(make.lowercased()) ? model : "\(make) \(model)".trimmingCharacters(in: .whitespaces)
        let shutter = (exif[kCGImagePropertyExifExposureTime] as? Double).map { $0 > 0 && $0 < 1 ? "1/\(Int((1 / $0).rounded())) s" : "\($0) s" }
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize

        let rows: [(String, String?)] = [
            ("Camera", camera),
            ("Lens", exif[kCGImagePropertyExifLensModel] as? String),
            ("ISO", (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first.map(String.init)),
            ("Shutter", shutter),
            ("Aperture", (exif[kCGImagePropertyExifFNumber] as? Double).map { "f/\($0.formatted(.number.precision(.fractionLength(0...1))))" }),
            ("Focal length", (exif[kCGImagePropertyExifFocalLength] as? Double).map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) mm" }),
            ("Captured", (exif[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(captureDate)),
            ("Dimensions", width > 0 && height > 0 ? "\(width) × \(height) px" : nil),
            ("File size", bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }),
            ("Film simulation", FujiFilmSimulation.name(url)),
        ]
        return rows.compactMap { label, value in
            guard let value, !value.isEmpty else { return nil }
            return InfoRow(label: label, value: value)
        }
    }

    /// EXIF writes "2026:11:30 14:02:11" with no zone; show it as written, never shifted.
    private static func captureDate(_ text: String) -> String? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = parser.date(from: text) else { return nil }
        let shown = DateFormatter()
        shown.timeZone = TimeZone(secondsFromGMT: 0)
        shown.dateStyle = .medium
        shown.timeStyle = .short
        return shown.string(from: date)
    }

    /// Full resolution, orientation applied.
    static func decodeFull(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { throw CodecError.cannotDecode }
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        return try decode(url, maxPixels: max(width, height, 1))
    }

    /// The file the engine is given for `original`. The engine is built without HEIC (Kit's embed rule: engine HEIC stays
    /// off), so a HEIC or HEIF goes in as `engine.tif` beside it: ImageIO's SDR decode at its own depth (16-bit for a
    /// 10-bit HEIC), LZW, with the colour profile, orientation and metadata carried over. Made once, then reused; it goes
    /// when the photo's folder does.
    static func engineReadable(_ original: URL) throws -> URL {
        guard ["heic", "heif"].contains(original.pathExtension.lowercased()) else { return original }
        var copy = original.deletingLastPathComponent().appending(path: "engine.tif")
        if FileManager.default.fileExists(atPath: copy.path) { return copy }
        // Written aside and moved in, so a copy cut short by a kill is never taken for a finished one.
        let partial = original.deletingLastPathComponent().appending(path: "engine.tif.partial")
        guard let source = CGImageSourceCreateWithURL(original as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let dest = CGImageDestinationCreateWithURL(partial as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw CodecError.cannotDecode }
        let lzw = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]] as CFDictionary
        CGImageDestinationAddImageFromSource(dest, source, 0, lzw)
        guard CGImageDestinationFinalize(dest) else { throw CodecError.cannotEncode }
        try FileManager.default.moveItem(at: partial, to: copy)
        var derived = URLResourceValues()
        derived.isExcludedFromBackup = true
        try? copy.setResourceValues(derived)
        return copy
    }

    @discardableResult
    static func export(_ source: URL, as format: ExportFormat, to destination: URL) throws -> URL {
        try write(try decodeFull(source), as: format, to: destination)
    }

    @discardableResult
    static func write(_ image: CGImage, as format: ExportFormat, to destination: URL) throws -> URL {
        guard let dest = CGImageDestinationCreateWithURL(destination as CFURL, format.type.identifier as CFString, 1, nil)
        else { throw CodecError.cannotEncode }
        var options: [CFString: Any] = [:]
        if case .jpeg(let quality) = format { options[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CodecError.cannotEncode }
        return destination
    }
}
