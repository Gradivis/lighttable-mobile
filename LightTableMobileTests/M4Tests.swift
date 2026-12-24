import ComposableArchitecture
import CoreGraphics
import XCTest
@testable import LightTableMobile

/// PHPhotoLibrary cannot run for real headless, so the save path is covered through the injected fake client.
@MainActor
final class M4Tests: XCTestCase {
    private func fake(
        access: PhotoSaver.Access = .granted, requested: PhotoSaver.Access = .granted,
        add: @escaping @Sendable (URL) async throws -> String = { _ in "ASSET-1" },
        exists: @escaping @Sendable (String) -> Bool? = { _ in true }
    ) -> PhotoSaver {
        PhotoSaver(access: { access }, requestAccess: { requested }, addFile: add, assetExists: exists)
    }

    private let file = URL(fileURLWithPath: "/tmp/x.jpg")

    func testSaveReturnsIdentifierAndVerification() async throws {
        let receipt = try await fake().save(file)
        XCTAssertEqual(receipt, PhotoSaver.Receipt(assetID: "ASSET-1", verified: true))
    }

    func testSaveWithAddOnlyAccessIsUnverifiedNotFailed() async throws {
        let receipt = try await fake(exists: { _ in nil }).save(file)
        XCTAssertNil(receipt.verified)
    }

    func testSaveFailsWhenAssetMissingAfterwards() async {
        do { _ = try await fake(exists: { _ in false }).save(file); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? PhotoSaver.SaveError, .notFoundAfterSave)
        }
    }

    func testDeniedAccessNeverAdds() async {
        let added = LockIsolated(false)
        let saver = fake(access: .denied, add: { _ in added.setValue(true); return "x" })
        do { _ = try await saver.save(file); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? PhotoSaver.SaveError, .accessDenied)
        }
        XCTAssertFalse(added.value)
    }

    func testUndeterminedAccessPromptsThenSaves() async throws {
        let receipt = try await fake(access: .undetermined, requested: .granted).save(file)
        XCTAssertEqual(receipt.assetID, "ASSET-1")
        do { _ = try await fake(access: .undetermined, requested: .denied).save(file); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? PhotoSaver.SaveError, .accessDenied)
        }
    }

    func testSavingTwiceWorksWithoutAnotherEditAndLogsBoth() async throws {
        let item = try makeItem()
        let log = DiagnosticsLog.make()
        let count = LockIsolated(0)
        let store = TestStore(initialState: EditorFeature.State(item: item)) {
            EditorFeature()
        } withDependencies: {
            $0.engine.availableMemory = { 0 }
            $0.photoSaver = fake(add: { _ in "ASSET-\(count.withValue { $0 += 1; return $0 })" })
            $0.diagnosticsLog = log
            $0.continuousClock = ImmediateClock()
        }
        store.exhaustivity = .off

        await store.send(.exportRequested(.jpeg, .photos))
        await store.receive(\.saved)
        XCTAssertFalse(store.state.isExporting)
        await store.send(.exportRequested(.jpeg, .photos))
        await store.receive(\.saved)
        XCTAssertFalse(store.state.isExporting)
        let saves = log.entries().filter { $0.contains("Saved to Photos") }
        XCTAssertEqual(saves.count, 2)
        XCTAssertTrue(saves[1].contains("ASSET-2"))
        XCTAssertEqual(store.state.toast?.isError, false)
        XCTAssertTrue(store.state.toast?.message.hasPrefix("Saved to Photos, ") == true)
    }

    func testDeniedSaveShowsErrorToastWithSettings() async throws {
        let item = try makeItem()
        let store = TestStore(initialState: EditorFeature.State(item: item)) {
            EditorFeature()
        } withDependencies: {
            $0.engine.availableMemory = { 0 }
            $0.photoSaver = fake(access: .denied)
            $0.continuousClock = ImmediateClock()
        }
        store.exhaustivity = .off
        await store.send(.exportRequested(.png, .photos))
        await store.receive(\.saved)
        XCTAssertEqual(store.state.toast?.isError, true)
        XCTAssertEqual(store.state.toast?.offersSettings, true)
    }

    func testPickedLoadFailureSurfacesAsError() async {
        let source = ImportSource(consumesFile: true) { throw PickLoadError.failed("boom") }
        let store = TestStore(initialState: LibraryFeature.State()) { LibraryFeature() }
        store.exhaustivity = .off
        await store.send(.enqueue([source]))
        await store.receive(\.importFinished)
        XCTAssertEqual(store.state.importError, "Could not load a picked photo: boom")
        XCTAssertTrue(store.state.pending.isEmpty)
    }

    func testPickedNonImageFileReportsError() async throws {
        let bad = URL.temporaryDirectory.appending(path: "pick-" + UUID().uuidString + ".jpg")
        try Data("not an image".utf8).write(to: bad)
        let store = TestStore(initialState: LibraryFeature.State()) { LibraryFeature() }
        store.exhaustivity = .off
        await store.send(.enqueue([ImportSource(consumesFile: true) { bad }]))
        await store.receive(\.importFinished)
        XCTAssertNotNil(store.state.importError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bad.path))
    }

    func testDiagnosticsReportListsEvents() {
        var report = DiagnosticsReport(deviceModel: "m", systemVersion: "1", physicalMemory: 0, availableMemory: 0,
                                       maxBufferLength: nil, maxThreadgroupMemoryLength: nil, lastRender: nil)
        XCTAssertFalse(report.text.contains("Recent events"))
        report.events = ["t Saved to Photos: A"]
        XCTAssertTrue(report.text.contains("Recent events:\nt Saved to Photos: A"))
    }

    private func makeItem() throws -> PhotoItem {
        let library = PhotoLibrary(root: URL.temporaryDirectory.appending(path: "ltm-m4-" + UUID().uuidString, directoryHint: .isDirectory))
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.5, green: 0.4, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.9), to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try library.importFile(at: url)
    }
}
