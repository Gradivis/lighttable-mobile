import CoreGraphics
import ImageIO
import XCTest
@testable import LightTableMobile

/// MEXP1: a full-size export's memory, on a public 24 MP RAW (pixls.us) with a heavy preset, as the editor leaves it.
final class ExportMemoryTests: XCTestCase {
    private let raw = URL(filePath: ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"] ?? "/nonexistent.CR2")
    private let heavy = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/export-fixture.lcpreset")

    private func workspace() throws -> (mirror: URL, photo: URL, out: URL) {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: raw.path), "no public sample RAW")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: heavy.path), "fixture preset missing")
        let root = URL.temporaryDirectory.appending(path: "ExportMemory-\(UUID().uuidString)")
        let mirror = root.appending(path: "Recipes")
        try FileManager.default.createDirectory(at: mirror, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: heavy, to: mirror.appending(path: heavy.lastPathComponent))
        let photo = root.appending(path: "Raw/original.CR2")
        try FileManager.default.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: raw, to: photo)
        let out = root.appending(path: "Export")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return (mirror, photo, out)
    }

    private var recipe: EditRecipe {
        var recipe = EditRecipe()
        recipe.presetID = "fixture.export-preset"
        recipe.presetAmount = 63
        return recipe
    }

    /// What the editor has done before Export is tapped: a proxy, a draft drag and a zoomed region.
    private func edit(_ host: EngineHost, _ photo: URL) async throws {
        _ = try await host.render(photo, recipe, .proxy(2048))
        _ = try await host.render(photo, recipe, .draft(1024))
        let region = RegionRequest(fullWidth: 5760, fullHeight: 3840, x: 2000, y: 1500, width: 1206, height: 2622)
        _ = try await host.renderRegion(photo, recipe, region, draft: false)
        _ = try await host.render(photo, recipe, .proxy(2048))
    }

    private func pixels(_ url: URL) throws -> (width: Int, height: Int, data: Data) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        return (image.width, image.height, data)
    }

    private func measure(_ label: String, trim: Bool) async throws -> URL {
        let (mirror, photo, out) = try workspace()
        let host = EngineHost(presetMirror: mirror)
        try await edit(host, photo)
        let opensBefore = host.sessionsOpened
        let before = PeakMemory.footprint()
        let peak = PeakMemory()
        let started = Date()
        if trim { await host.trim() }
        let file = try await host.export(photo, recipe, ExportRequest(format: .png, target: out.appending(path: "a.png")))
        let reading = peak.stop()
        print("MEXP1 measure \(label): \(String(format: "%.1f", Date().timeIntervalSince(started))) s, footprint before \(before / 1_000_000) MB, peak \(reading.peakMB) MB, rise \(reading.peakMB - Int(before / 1_000_000)) MB, \(file.width)x\(file.height)")
        XCTAssertEqual(file.width, 5760)
        if trim {
            XCTAssertEqual(host.sessionsOpened, opensBefore + 1, "the export opens exactly one session")
            XCTAssertFalse(host.trimmedSessionAlive, "the editor's session is gone before the export's opens")
        } else {
            XCTAssertEqual(host.sessionsOpened, opensBefore)
        }
        return file.url
    }

    /// The simulator's footprint leaves out Metal buffers, so the printed peak is the CPU side only; the device's
    /// `export end` line has the whole of it. With the GPU off (TEST_RUNNER_LIGHTCRAFT_GPU=0) it is all of it.
    func testExportAfterTrimRunsInOneSession() async throws { _ = try await measure("trim", trim: true) }

    /// Reusing the editor's session (no trim) writes exactly the pixels the trimmed export does, but holds more
    /// (CPU path: 1.56 GB peak against 1.16 GB), so Export keeps the trim.
    func testReusedSessionExportIsPixelIdentical() async throws {
        let trimmed = try pixels(try await measure("identity, trim", trim: true))
        let reused = try pixels(try await measure("identity, no trim", trim: false))
        XCTAssertEqual(trimmed.width, reused.width)
        XCTAssertEqual(trimmed.height, reused.height)
        XCTAssertTrue(trimmed.data == reused.data, "decoded pixels differ")
    }
}

final class PreviousRunLogTests: XCTestCase {
    /// The run that crashed stays readable after the next launch, header first, capped at `previousRunLimit` lines.
    func testPreviousRunSurvivesRelaunch() throws {
        let folder = URL.temporaryDirectory.appending(path: "prevrun-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "prevrun-\(UUID().uuidString)"))
        func launch() -> DiagnosticsLog {
            let log = DiagnosticsLog.make(file: folder.appending(path: "diagnostics.log"))
            DiagnosticsLog.beginLaunch(log, folder: folder, defaults: defaults, device: "test", system: "26", memoryBytes: 1, build: "1")
            return log
        }
        let first = launch()
        for n in 0..<300 { first.record("first run line \(n)") }
        first.record("export start: about to be killed")
        let second = launch()
        second.record("second run line")
        let previous = DiagnosticsLog.previousRun(folder: folder)
        XCTAssertEqual(previous.count, DiagnosticsLog.previousRunLimit)
        XCTAssertTrue(previous.last?.hasSuffix("export start: about to be killed") == true)
        XCTAssertFalse(previous.contains { $0.contains("second run") || $0.contains("launch #2") })

        _ = launch()
        XCTAssertTrue(DiagnosticsLog.previousRun(folder: folder).contains { $0.hasSuffix("second run line") })
        let report = DiagnosticsReport(deviceModel: "x", systemVersion: "26", physicalMemory: 1, availableMemory: 1,
                                       previousRun: DiagnosticsLog.previousRun(folder: folder))
        XCTAssertTrue(report.text.contains("Previous run:\n"))
    }
}
