import CollageKit
import ComposableArchitecture
import CoreGraphics
import XCTest
@testable import LightTableMobile

/// COL1b: the collage screen's source pictures, options, pan and save.
@MainActor
final class CollageTests: XCTestCase {
    private var library: PhotoLibrary!

    override func setUpWithError() throws {
        let root = URL.temporaryDirectory.appending(path: "ltm-col1b-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        library = PhotoLibrary(root: root)
    }

    private func makeItems(_ count: Int) throws -> [PhotoItem] {
        let jpeg = URL.temporaryDirectory.appending(path: "col1b-" + UUID().uuidString + ".jpg")
        try ImageIOCodec.write(.flat(shade: 0.4, width: 32, height: 24), as: .jpeg(quality: 0.9), to: jpeg)
        for _ in 0..<count { try library.importFile(at: jpeg) }
        return library.items()
    }

    func testUneditedPhotoUsesTheOriginal() async throws {
        let item = try makeItems(1)[0]
        let image = try await CollageFeature.sourceImage(item, engine: .testValue, log: .testValue)
        XCTAssertEqual([image.width, image.height], [32, 24])
    }

    func testEditedPhotoUsesTheEngineRenderOfItsRecipe() async throws {
        let item = try makeItems(1)[0]
        var recipe = EditRecipe.empty
        recipe.values["light.exposure"] = 1
        try recipe.save(to: item.sidecarURL)
        let image = try await CollageFeature.sourceImage(item, engine: .testValue, log: .testValue)
        // The test engine draws a flat square of edge/8 for a full render: 2880 / 8.
        XCTAssertEqual([image.width, image.height], [360, 360])
    }

    func testUnknownPresetIsSkippedNotFatal() async throws {
        let item = try makeItems(1)[0]
        var recipe = EditRecipe.empty
        recipe.presetID = "user.xmp.not-on-this-phone"
        recipe.values["light.exposure"] = 1
        try recipe.save(to: item.sidecarURL)
        var engine = EngineClient.testValue
        let render = engine.render
        engine.render = { url, recipe, quality, noCrop in
            if recipe.presetID != nil { throw EngineHost.HostError.engine(command: "preset.apply", detail: "unknown preset `\(recipe.presetID ?? "")`") }
            return try await render(url, recipe, quality, noCrop)
        }
        let logged = LockIsolated<[String]>([])
        let log = DiagnosticsLog(record: { line in logged.withValue { $0.append(line) } }, entries: { [] })
        let image = try await CollageFeature.sourceImage(item, engine: engine, log: log)
        XCTAssertEqual([image.width, image.height], [360, 360])
        XCTAssertTrue(logged.value.contains { $0.contains("user.xmp.not-on-this-phone") })
    }

    func testPickingTakesTwoInTapOrderAndTogglesOff() async throws {
        let items = try makeItems(3)
        let store = TestStore(initialState: CollageFeature.State(items: items)) { CollageFeature() }
        await store.send(.photoTapped(items[1])) { $0.picked = [items[1].id] }
        await store.send(.photoTapped(items[0])) { $0.picked = [items[1].id, items[0].id] }
        await store.send(.photoTapped(items[2]))
        await store.send(.photoTapped(items[1])) { $0.picked = [items[0].id] }
    }

    func testOptionsMapOntoTheCollage() async throws {
        let store = TestStore(initialState: CollageFeature.State(items: [])) { CollageFeature() }
        await store.send(.binding(.set(\.collage.layout, .stacked))) { $0.collage.layout = .stacked }
        await store.send(.binding(.set(\.collage.canvas, .story))) { $0.collage.canvas = .story }
        await store.send(.binding(.set(\.collage.background, .white))) { $0.collage.background = .white }
        await store.send(.binding(.set(\.collage.border, true))) { $0.collage.border = true }
        await store.send(.panned(cell: 1, offset: CGPoint(x: 0.5, y: 0))) { $0.collage.offsets[1] = CGPoint(x: 0.5, y: 0) }
        XCTAssertEqual(store.state.collage, Collage(layout: .stacked, canvas: .story, background: .white, border: true,
                                                    offsets: [.zero, CGPoint(x: 0.5, y: 0)]))
    }

    func testPanFollowsTheFingerAndClamps() {
        // A 200x100 photo filling a 100x100 cell: 100 px of slack across, none down.
        let cell = CGRect(x: 0, y: 0, width: 100, height: 100)
        let size = CGSize(width: 200, height: 100)
        XCTAssertEqual(CollageFeature.pan(from: .zero, by: CGSize(width: 25, height: 40), imageSize: size, cell: cell),
                       CGPoint(x: -0.5, y: 0))
        XCTAssertEqual(CollageFeature.pan(from: .zero, by: CGSize(width: -500, height: 0), imageSize: size, cell: cell),
                       CGPoint(x: 1, y: 0))
    }

    func testZoomedActionStoresAndClampsPerCell() async {
        let store = TestStore(initialState: CollageFeature.State(items: [])) { CollageFeature() }
        await store.send(.zoomed(cell: 1, zoom: 2.5)) { $0.collage.zooms[1] = 2.5 }
        await store.send(.zoomed(cell: 0, zoom: 0.4)) // below 1 clamps to 1: no change
        await store.send(.zoomed(cell: 0, zoom: 99)) { $0.collage.zooms[0] = CollageCell.maxZoom }
        await store.send(.zoomed(cell: 5, zoom: 2)) // no such cell
    }

    func testZoomReachesTheRecipeSoItIsReEditable() {
        var collage = Collage()
        collage.zooms = [1, 3]
        collage.offsets[1] = CGPoint(x: 0.25, y: -0.5)
        let recipe = collage.recipe
        XCTAssertEqual(recipe.cells.map(\.zoom), [1, 3])
        let decoded = try? JSONDecoder().decode(CollageRecipe.self, from: JSONEncoder().encode(recipe))
        XCTAssertEqual(decoded, recipe)
        XCTAssertEqual(decoded?.cells[1].offset, CGPoint(x: 0.25, y: -0.5))
    }

    func testZoomMagnifiesFromTheStartAndStaysInRange() {
        XCTAssertEqual(CollageFeature.zoom(from: 1, magnification: 2), 2)
        XCTAssertEqual(CollageFeature.zoom(from: 2, magnification: 0.25), 1)
        XCTAssertEqual(CollageFeature.zoom(from: 4, magnification: 10), CollageCell.maxZoom)
    }

    func testPanSlackGrowsWithZoomAndAFittingPhotoCanPanWhenZoomed() {
        // A 100x100 photo exactly fits a 100x100 cell: no pan at zoom 1, 50 px of slack each side at zoom 2.
        let cell = CGRect(x: 0, y: 0, width: 100, height: 100)
        let size = CGSize(width: 100, height: 100)
        XCTAssertEqual(CollageFeature.pan(from: .zero, by: CGSize(width: 25, height: 0), imageSize: size, cell: cell), .zero)
        XCTAssertEqual(CollageFeature.pan(from: .zero, by: CGSize(width: 25, height: 0), imageSize: size, cell: cell, zoom: 2),
                       CGPoint(x: -0.5, y: 0))
    }

    func testTouchSelectsOnlyTheCellUnderTheFinger() {
        let collage = Collage(layout: .sideBySide, canvas: .square, border: true)
        let cells = collage.cells
        XCTAssertEqual(cells.count, 2)
        // Centre of each cell, then its extreme inside corner, then the gutter and border between/around them.
        XCTAssertEqual(collage.cellIndex(at: CGPoint(x: cells[0].midX, y: cells[0].midY)), 0)
        XCTAssertEqual(collage.cellIndex(at: CGPoint(x: cells[1].midX, y: cells[1].midY)), 1)
        XCTAssertEqual(collage.cellIndex(at: CGPoint(x: cells[0].maxX - 0.5, y: cells[0].midY)), 0)
        XCTAssertEqual(collage.cellIndex(at: CGPoint(x: cells[1].minX + 0.5, y: cells[1].midY)), 1)
        XCTAssertNil(collage.cellIndex(at: CGPoint(x: (cells[0].maxX + cells[1].minX) / 2, y: cells[0].midY)))
        XCTAssertNil(collage.cellIndex(at: CGPoint(x: 1, y: 1)))
    }

    func testPickingGridTilesAreHitTestedToTheirOwnFrame() throws {
        // ThumbnailView fills an image that overflows its square; the hit shape must be the square, so it needs an
        // explicit contentShape. Needs checking by eye: the view is not in the test bundle.
        let source = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "LightTableMobile/Library/LibraryView.swift"), encoding: .utf8)
        let thumbnail = try XCTUnwrap(source.range(of: "struct ThumbnailView"))
        XCTAssertTrue(source[thumbnail.lowerBound...].prefix(1800).contains(".contentShape(RoundedRectangle"))
    }

    func testSaveWritesACanvasSizedJPEGToPhotosAndRemovesIt() async throws {
        let saved = LockIsolated<(URL, Int, Int)?>(nil)
        var state = CollageFeature.State(items: [])
        state.collage.canvas = .story
        state.images = [.flat(shade: 0.2, width: 40, height: 30), .flat(shade: 0.8, width: 30, height: 40)]
        let store = TestStore(initialState: state) { CollageFeature() } withDependencies: {
            $0.photoSaver.addFile = { file in
                let size = ImageIOCodec.dimensions(of: file)
                saved.setValue((file, size.width, size.height))
                return "COLLAGE"
            }
        }
        await store.send(.saveTapped) { $0.isSaving = true }
        await store.receive(\.saved) {
            $0.isSaving = false
            $0.message = "Saved to Photos"
        }
        let (file, width, height) = try XCTUnwrap(saved.value)
        XCTAssertEqual([width, height], [1080, 1920])
        XCTAssertEqual(file.pathExtension, "jpg")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testPreviewIsHalfTheCanvasAndSkippedOnceCancelled() async {
        var collage = Collage()
        collage.canvas = .story
        let images: [CGImage] = [.flat(shade: 0.2, width: 40, height: 30), .flat(shade: 0.8, width: 30, height: 40)]
        let preview = CollageFeature.preview(collage, images: images)
        XCTAssertEqual([preview?.width, preview?.height], [540, 960])
        let task = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return CollageFeature.preview(collage, images: images)
        }
        task.cancel()
        let cancelled = await task.value
        XCTAssertNil(cancelled)
    }

    func testNextTrimsAfterEachImage() async throws {
        let items = try makeItems(2)
        let trims = LockIsolated(0)
        var state = CollageFeature.State(items: items)
        state.picked = items.map(\.id)
        let store = TestStore(initialState: state) { CollageFeature() } withDependencies: {
            $0.engine.trim = { trims.withValue { $0 += 1 } }
        }
        store.exhaustivity = .off
        await store.send(.nextTapped) { $0.isLoading = true }
        await store.receive(\.imagesLoaded)
        XCTAssertEqual(trims.value, 2)
        XCTAssertEqual(store.state.images.count, 2)
    }

    func testNextIsIgnoredWhileLoading() async throws {
        let items = try makeItems(2)
        let trims = LockIsolated(0)
        var state = CollageFeature.State(items: items)
        state.picked = items.map(\.id)
        state.isLoading = true
        let store = TestStore(initialState: state) { CollageFeature() } withDependencies: {
            $0.engine.trim = { trims.withValue { $0 += 1 } }
        }
        await store.send(.nextTapped)
        XCTAssertEqual(trims.value, 0)
    }

    func testFallbackThumbnailsRunOneAtATime() async {
        let running = LockIsolated(0)
        let peak = LockIsolated(0)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    _ = await FallbackThumbnails.shared.serially { () -> Int? in
                        let now = running.withValue { $0 += 1; return $0 }
                        peak.withValue { $0 = max($0, now) }
                        try? await Task.sleep(for: .milliseconds(20))
                        running.withValue { $0 -= 1 }
                        return 1
                    }
                }
            }
        }
        XCTAssertEqual(peak.value, 1)
    }
}
