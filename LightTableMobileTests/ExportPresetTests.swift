import CoreGraphics
import XCTest
@testable import LightTableMobile

final class ExportPresetTests: XCTestCase {
    /// A one-preset pack kept in the repository, so the tests no longer depend on the iCloud preset folder.
    private let presetID = "fixture.export-preset"
    private let presetFile = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/export-fixture.lcpreset")

    private func workspace() throws -> (mirror: URL, photo: URL) {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: presetFile.path), "fixture preset missing")
        let root = URL.temporaryDirectory.appending(path: "ExportPreset-\(UUID().uuidString)")
        let mirror = root.appending(path: "Recipes")
        try FileManager.default.createDirectory(at: mirror, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: presetFile, to: mirror.appending(path: presetFile.lastPathComponent))
        let photo = root.appending(path: "Photo/original.jpg")
        try FileManager.default.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try ImageIOCodec.write(.flat(shade: 0.4, width: 400, height: 300), as: .jpeg(quality: 0.9), to: photo)
        return (mirror, photo)
    }

    private var recipe: EditRecipe {
        var recipe = EditRecipe()
        recipe.presetID = presetID
        recipe.values = ["light.exposure": 0.98]
        return recipe
    }

    /// The first render after a cold launch can beat the editor's `importPresets`; it must still find folder presets.
    func testExportRenderBeforePresetImportFindsFolderPreset() async throws {
        let (mirror, photo) = try workspace()
        let render = try await EngineHost(presetMirror: mirror).render(photo, recipe, .full(maxEdge: nil))
        XCTAssertEqual(render.image.width, 400)
    }

    func testMissingPresetNamesTheID() async throws {
        let (_, photo) = try workspace()
        let empty = URL.temporaryDirectory.appending(path: "Empty-\(UUID().uuidString)")
        do {
            _ = try await EngineHost(presetMirror: empty).render(photo, recipe, .full(maxEdge: nil))
            XCTFail("expected a failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(presetID), error.localizedDescription)
        }
    }

    /// A real RAW: preview renders pile up in the session, then export trims and renders at the photo's own size.
    func testRawFullSizeExportAfterManyPreviewRenders() async throws {
        let raw = URL(filePath: ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"] ?? "/nonexistent.CR2")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: raw.path), "no sample RAW")
        let (mirror, _) = try workspace()
        let photo = mirror.deletingLastPathComponent().appending(path: "Raw/original.CR2")
        try FileManager.default.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: raw, to: photo)
        let host = EngineHost(presetMirror: mirror)
        for edge in [1024, 2048, 1024, 2048] { _ = try await host.render(photo, recipe, .proxy(edge)) }
        await host.trim()
        let full = try await host.render(photo, recipe, .full(maxEdge: nil))
        XCTAssertGreaterThan(full.image.width, 2048)
    }

    func testDiagnosticsLogFlushesAndRotatesToPrevious() throws {
        let folder = URL.temporaryDirectory.appending(path: "diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "diagnostics.log")
        let log = DiagnosticsLog.make(file: file)
        log.record("first")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("first"))
        for _ in 0..<5000 { log.record(String(repeating: "x", count: 100)) }
        XCTAssertLessThanOrEqual(try Data(contentsOf: file).count, DiagnosticsLog.maxFileBytes + 200)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "diagnostics.prev.log").path))
    }

    func testCleanExitMarkerDecidesPreviousRunMessage() throws {
        let folder = URL.temporaryDirectory.appending(path: "diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: "diag-\(UUID().uuidString)")!
        func launch() -> Bool {
            DiagnosticsLog.beginLaunch(.make(), folder: folder, defaults: defaults, device: "test", system: "26", memoryBytes: 1_000_000_000, build: "1")
        }
        XCTAssertFalse(launch())
        DiagnosticsLog.markCleanExit(folder: folder)
        XCTAssertTrue(launch())
        XCTAssertFalse(launch(), "the marker is consumed at launch, so a crash leaves none")
    }
}
