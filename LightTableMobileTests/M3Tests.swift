import CoreGraphics
import XCTest
@testable import LightTableMobile

/// No RAW fixture under ~5 MB exists locally, so the RAW path is covered with an unreadable stand-in file and the engine stub.
final class M3Tests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-m3-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testItemPathsAreRelativeAndSurviveAMovedRoot() throws {
        let first = PhotoLibrary(root: root.appending(path: "A"))
        let item = try first.importData(Self.jpegBytes(), fileExtension: "jpg")
        XCTAssertEqual(item.relativePath, item.id.uuidString + "/original.jpg")
        try FileManager.default.moveItem(at: first.root, to: root.appending(path: "B"))

        let moved = PhotoLibrary(root: root.appending(path: "B"))
        let again = try XCTUnwrap(moved.item(atRelativePath: item.relativePath))
        XCTAssertEqual(again.id, item.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: again.originalURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: again.sidecarURL.path))
        XCTAssertEqual(moved.items().map(\.relativePath), [item.relativePath])
        XCTAssertNil(moved.item(atRelativePath: "missing/original.jpg"))
    }

    func testPreviewLoaderFallsBackToEngineWhenImageIOCannotRead() async throws {
        let raw = root.appending(path: "shot.dng")
        try Data("not decodable by ImageIO".utf8).write(to: raw)
        let image = try await PreviewLoader.image(raw, maxPixels: 360, engine: .testValue)
        XCTAssertGreaterThan(image.width, 0)
    }

    func testPreviewLoaderKeepsJPEGOnImageIO() async throws {
        let url = root.appending(path: "a.jpg")
        try Self.jpegBytes().write(to: url)
        let failing = EngineClient(render: { _, _, _, _ in throw CancellationError() },
                                   renderRegion: { _, _, _, _, _ in throw CancellationError() },
                                   perform: { _, _, _, _ in throw CancellationError() },
                                   thumbnail: { _, _, _ in throw CancellationError() },
                                   export: { _, _, _ in throw CancellationError() }, presets: { RecipeListing() },
                                   trim: {}, availableMemory: { 0 }, lastRender: { nil })
        let image = try await PreviewLoader.image(url, maxPixels: 32, engine: failing)
        XCTAssertLessThanOrEqual(max(image.width, image.height), 32)
    }

    func testDiagnosticsReportText() {
        let report = DiagnosticsReport(deviceModel: "iPhone17,1", systemVersion: "26.1", physicalMemory: 8 * 1_073_741_824,
                                       availableMemory: 3 * 1_073_741_824, maxBufferLength: 4_294_967_296,
                                       maxThreadgroupMemoryLength: 32_768, lastRender: RenderStats(seconds: 1.5, usedCPU: false))
        XCTAssertTrue(report.text.contains("Device: iPhone17,1"))
        XCTAssertTrue(report.text.contains("Physical RAM: 8192 MB"))
        XCTAssertTrue(report.text.contains("Available memory: 3072 MB"))
        XCTAssertTrue(report.text.contains("maxBufferLength: 4096 MB"))
        XCTAssertTrue(report.text.contains("1.50 s on Metal"))
        var cpu = report
        cpu.lastRender = RenderStats(seconds: 2, usedCPU: true)
        cpu.maxBufferLength = nil
        XCTAssertTrue(cpu.text.contains("CPU"))
        XCTAssertTrue(cpu.text.contains("no Metal device"))
    }

    func testEngineCatalogResetsOnlyWhenLibraryRootMoves() throws {
        let engine = root.appending(path: "Engine")
        let library = root.appending(path: "Library")
        EngineHost.resetCatalogIfLibraryMoved(engineFolder: engine, libraryRoot: library)
        let catalog = engine.appending(path: "catalog.db")
        try Data("x".utf8).write(to: catalog)
        EngineHost.resetCatalogIfLibraryMoved(engineFolder: engine, libraryRoot: library)
        XCTAssertTrue(FileManager.default.fileExists(atPath: catalog.path))
        EngineHost.resetCatalogIfLibraryMoved(engineFolder: engine, libraryRoot: root.appending(path: "Elsewhere"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: catalog.path))
    }

    private static func jpegBytes() throws -> Data {
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.5, green: 0.4, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.9), to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try Data(contentsOf: url)
    }
}
