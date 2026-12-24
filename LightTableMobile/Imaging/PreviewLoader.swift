import CoreGraphics
import Foundation
import LightTableKit

/// A size-capped picture of an original: a RAF's own embedded JPEG (RAF1, read straight from the file), ImageIO for
/// JPEG, HEIC and PNG, the engine's own decoder when ImageIO cannot read the file (RAW).
enum PreviewLoader {
    static func image(_ url: URL, maxPixels: Int, engine: EngineClient) async throws -> CGImage {
        let viaImageIO = await Task.detached {
            RafPreview.image(url, maxPixelSize: maxPixels) ?? (try? ImageIOCodec.decode(url, maxPixels: maxPixels))
        }.value
        if let viaImageIO { return viaImageIO }
        // `.full` is never dropped as stale, which a thumbnail grid asking for many photos at once relies on.
        return try await engine.render(url, .empty, .full(maxEdge: maxPixels), false).image
    }
}
