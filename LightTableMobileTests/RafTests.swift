import CoreGraphics
import LightTableKit
import XCTest
@testable import LightTableMobile

/// RAF1: a real Fujifilm X-T2 RAF on iPhone: imported and thumbnailed from its own JPEG, previewed without the engine,
/// its film simulation in Info, the shipped X-T2 profile in the engine's folder, and a develop through the engine.
final class RafTests: XCTestCase {
    private let sample = URL(filePath: ProcessInfo.processInfo.environment["LT_RAF_SAMPLE"] ?? "/nonexistent.RAF")
    private var root: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "no sample RAF")
        root = URL.temporaryDirectory.appending(path: "Raf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func imported() throws -> PhotoItem {
        try PhotoLibrary(root: root.appending(path: "Library")).importFile(at: sample)
    }

    func testImportKeepsTheRAFAndThumbnailsItFromItsJPEG() throws {
        let item = try imported()
        XCTAssertEqual(item.originalURL.pathExtension.lowercased(), "raf")
        XCTAssertTrue(PhotoLibrary(root: root.appending(path: "Library")).makeThumbnail(for: item))
        let thumb = try XCTUnwrap(ImageIOCodec.thumbnail(item.thumbnailURL, maxPixels: 4096))
        XCTAssertEqual(max(thumb.width, thumb.height), PhotoLibrary.thumbnailPixels)
    }

    func testThePreviewIsTheEmbeddedJPEGNeverAnEngineRender() async throws {
        let item = try imported()
        var engine = EngineClient.testValue
        engine.render = { _, _, _, _ in
            XCTFail("a RAF preview must not wait for the engine")
            throw CancellationError()
        }
        let image = try await PreviewLoader.image(item.originalURL, maxPixels: 2048, engine: engine)
        XCTAssertEqual(max(image.width, image.height), 1920, "the X-T2's JPEG is 1920 px; never scaled up")
        XCTAssertGreaterThan(image.height, image.width, "the sample is a portrait frame, turned upright")
    }

    func testInfoShowsTheFilmSimulation() throws {
        let rows = ImageIOCodec.infoRows(of: try imported().originalURL)
        XCTAssertEqual(rows.first { $0.label == "Film simulation" }?.value, "Pro Neg. Std")
        XCTAssertEqual(rows.first { $0.label == "Camera" }?.value, "FUJIFILM X-T2")
    }

    func testTheX_T2ProfileShipsInTheApp() throws {
        XCTAssertTrue(BundledCameraProfiles.install(into: root.appending(path: "Engine")).contains("X-T2.json"))
    }

    func testTheEngineDevelopsTheRAF() async throws {
        let item = try imported()
        let proxy = try await EngineHost(presetMirror: root.appending(path: "Recipes")).render(item.originalURL, EditRecipe(), .proxy(1024))
        XCTAssertEqual(max(proxy.image.width, proxy.image.height), 1024)
        XCTAssertGreaterThan(proxy.image.height, proxy.image.width, "upright, as the preview")
    }
}
