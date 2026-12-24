import ComposableArchitecture
import CoreGraphics
import XCTest
@testable import LightTableMobile

/// Fast import: placeholder tiles, two imports at a time, thumbnail made at import, stage timings in Diagnostics.
@MainActor
final class M7Tests: XCTestCase {
    private actor Gate {
        private var isOpen = false
        private var waiter: CheckedContinuation<Void, Never>?

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func open() {
            isOpen = true
            waiter?.resume()
            waiter = nil
        }
    }

    private func makeJPEG() throws -> URL {
        let context = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        let url = URL.temporaryDirectory.appending(path: "m7-" + UUID().uuidString + ".jpg")
        try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.9), to: url)
        return url
    }

    func testPlaceholdersGoWaitingThenImportingThenGone() async throws {
        let gates = [Gate(), Gate(), Gate()]
        let sources = try gates.map { gate -> ImportSource in
            let file = try makeJPEG()
            return ImportSource(consumesFile: true) { await gate.wait(); return file }
        }
        let store = TestStore(initialState: LibraryFeature.State()) { LibraryFeature() }
        store.exhaustivity = .off

        await store.send(.enqueue(sources))
        XCTAssertEqual(store.state.pending.map(\.id), sources.map(\.id))
        XCTAssertEqual(store.state.pending.map(\.stage), [.importing, .importing, .waiting])

        await gates[0].open()
        await store.receive(\.importFinished)
        XCTAssertEqual(store.state.pending.map(\.id), [sources[1].id, sources[2].id])
        XCTAssertEqual(store.state.pending.map(\.stage), [.importing, .importing])
        XCTAssertEqual(store.state.items.count, 1)

        await gates[1].open()
        await gates[2].open()
        await store.receive(\.importFinished)
        await store.receive(\.importFinished)
        XCTAssertTrue(store.state.pending.isEmpty)
        XCTAssertEqual(store.state.activeImports, 0)
        XCTAssertNil(store.state.importError)
    }

    func testNeverMoreThanTwoImportsAtOnce() async throws {
        let running = LockIsolated(0)
        let peak = LockIsolated(0)
        let sources = try (0..<6).map { _ -> ImportSource in
            let file = try makeJPEG()
            return ImportSource(consumesFile: true) {
                let now = running.withValue { $0 += 1; return $0 }
                peak.withValue { $0 = max($0, now) }
                try await Task.sleep(for: .milliseconds(30))
                running.withValue { $0 -= 1 }
                return file
            }
        }
        let store = TestStore(initialState: LibraryFeature.State()) { LibraryFeature() }
        store.exhaustivity = .off
        await store.send(.enqueue(sources))
        for _ in sources { await store.receive(\.importFinished, timeout: .seconds(5)) }
        XCTAssertEqual(peak.value, 2)
        XCTAssertEqual(store.state.items.count, 6)
        XCTAssertTrue(store.state.pending.isEmpty)
    }

    func testImportMakesThumbnailMovesFileAndLogsTimings() async throws {
        let file = try makeJPEG()
        let log = DiagnosticsLog.make()
        let library = PhotoLibrary(root: URL.temporaryDirectory.appending(path: "ltm-m7-" + UUID().uuidString, directoryHint: .isDirectory))
        let item = try await LibraryFeature.process(ImportSource(consumesFile: true) { file }, library: library, engine: .testValue, log: log)

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "a picked temp file is moved, not copied")
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.originalURL.path))
        let thumb = try XCTUnwrap(ImageIOCodec.thumbnail(item.thumbnailURL, maxPixels: 4096))
        XCTAssertEqual(max(thumb.width, thumb.height), 512)
        let line = try XCTUnwrap(log.entries().first)
        XCTAssertTrue(line.contains("import 640x480 JPG: pick "), line)
        XCTAssertTrue(line.contains("copy "), line)
        XCTAssertTrue(line.contains("thumb "), line)
        XCTAssertTrue(line.contains("engine 0 ms"), line)
    }

    func testFilesAreCopiedNotConsumed() async throws {
        let file = try makeJPEG()
        defer { try? FileManager.default.removeItem(at: file) }
        let library = PhotoLibrary(root: URL.temporaryDirectory.appending(path: "ltm-m7-" + UUID().uuidString, directoryHint: .isDirectory))
        _ = try await LibraryFeature.process(.file(file), library: library, engine: .testValue, log: .make())
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
}
