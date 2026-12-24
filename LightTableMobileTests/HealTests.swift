import ComposableArchitecture
import CoreGraphics
import XCTest
@testable import LightTableMobile

/// HEAL-M: spots persist in edit.json, a tap maps through the crop to the oriented frame, and each spot is one undo step.
@MainActor
final class HealTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-heal-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeItem() throws -> PhotoItem {
        let source = root.appending(path: "source.jpg")
        try ImageIOCodec.write(.flat(shade: 0.4, width: 400, height: 300), as: .jpeg(quality: 0.9), to: source)
        return try PhotoLibrary(root: root.appending(path: "Library")).importFile(at: source)
    }

    // MARK: edit.json

    func testSpotsRoundTripAndAnOldFileWithoutSpotsLoadsUnchanged() throws {
        let sidecar = root.appending(path: "edit.json")
        let old = #"{"version":3,"presetID":"lt.x","presetAmount":80,"values":{"light.exposure":0.5},"crop":{"rect":[0,0,0.5,1],"angle":0,"orientation":"Normal","flipH":false,"flipV":false}}"#
        try Data(old.utf8).write(to: sidecar)
        var recipe = EditRecipe.load(from: sidecar)
        XCTAssertEqual(recipe.presetID, "lt.x")
        XCTAssertEqual(recipe.values, ["light.exposure": 0.5])
        XCTAssertEqual(recipe.crop?.rect, [0, 0, 0.5, 1])
        XCTAssertNil(recipe.spots, "no spots key keeps the photo's own")

        recipe.spots = [EditRecipe.Spot(points: [[0.25, 0.5]], size: 0.03, source: [0.04, -0.01]),
                        EditRecipe.Spot(mode: "fill", points: [[0.7, 0.2], [0.72, 0.22]], feather: 20, opacity: 80)]
        try recipe.save(to: sidecar)
        XCTAssertEqual(EditRecipe.load(from: sidecar), recipe)
    }

    func testSpotsReadAndPatchTheEngineDocument() throws {
        let document: [String: Any] = [
            "process": 8,
            "spots": [["mode": "heal", "points": [["x": 0.1, "y": 0.2]], "size": 0.02, "feather": 50, "opacity": 100,
                       "source_offset": ["x": 0.05, "y": 0]],
                      ["mode": "fill", "points": [["x": 0.3, "y": 0.4]], "size": 0.01, "feather": 0, "opacity": 100,
                       "source_offset": NSNull()]],
        ]
        let spots = EditRecipe.Spot.list(document: document)
        XCTAssertEqual(spots, [EditRecipe.Spot(points: [[0.1, 0.2]], size: 0.02, source: [0.05, 0]),
                               EditRecipe.Spot(mode: "fill", points: [[0.3, 0.4]], size: 0.01, feather: 0)])
        var recipe = EditRecipe.empty
        recipe.spots = spots
        var patched: [String: Any] = ["process": 8]
        recipe.patch(&patched)
        XCTAssertEqual(patched["process"] as? Int, 8)
        XCTAssertEqual(EditRecipe.Spot.list(document: patched), spots)
        var untouched = document
        EditRecipe.empty.patch(&untouched)
        XCTAssertEqual(EditRecipe.Spot.list(document: untouched), spots, "nil spots leave the document's")
    }

    // MARK: Tap mapping

    private let source = CGSize(width: 400, height: 300)

    private func crop(_ rect: [Double] = [0, 0, 1, 1], angle: Double = 0, orientation: String = "Normal", flipH: Bool = false) -> EditRecipe.Crop {
        var crop = EditRecipe.Crop()
        crop.rect = rect
        crop.angle = angle
        crop.orientation = orientation
        crop.flipH = flipH
        return crop
    }

    private func assertPoint(_ a: CGPoint?, _ x: Double, _ y: Double, line: UInt = #line) throws {
        let a = try XCTUnwrap(a, line: line)
        XCTAssertEqual(a.x, x, accuracy: 1e-9, line: line)
        XCTAssertEqual(a.y, y, accuracy: 1e-9, line: line)
    }

    func testATapGoesThroughTheCropAndFlipsToTheOrientedFrame() throws {
        try assertPoint(HealMapping.spot(fromPicture: CGPoint(x: 0.3, y: 0.6), crop: nil, source: source), 0.3, 0.6)
        let half = crop([0.25, 0, 0.75, 1])
        try assertPoint(HealMapping.spot(fromPicture: CGPoint(x: 0, y: 0), crop: half, source: source), 0.25, 0)
        try assertPoint(HealMapping.spot(fromPicture: CGPoint(x: 0.5, y: 0.5), crop: half, source: source), 0.5, 0.5)
        try assertPoint(HealMapping.spot(fromPicture: CGPoint(x: 1, y: 1), crop: half, source: source), 0.75, 1)
        let flipped = crop([0.25, 0, 0.75, 1], flipH: true)
        try assertPoint(HealMapping.spot(fromPicture: CGPoint(x: 0, y: 0), crop: flipped, source: source), 0.75, 0)
    }

    func testRotationAndStraightenRoundTripAndTheCentreStays() throws {
        for framing in [crop(orientation: "Rotate90"), crop([0.1, 0.2, 0.7, 0.9], angle: 8, orientation: "Rotate270", flipH: true),
                        crop([0.2, 0.2, 0.8, 0.8], angle: -12)] {
            for p in [CGPoint(x: 0.3, y: 0.4), CGPoint(x: 0.8, y: 0.1), CGPoint(x: 0.5, y: 0.5)] {
                let spot = try XCTUnwrap(HealMapping.spot(fromPicture: p, crop: framing, source: source), "\(framing)")
                let back = HealMapping.picture(fromSpot: spot, crop: framing, source: source)
                try assertPoint(back, p.x, p.y)
            }
        }
        // A centred crop turned about the centre keeps the centre on the centre.
        try assertPoint(HealMapping.spot(fromPicture: CGPoint(x: 0.5, y: 0.5), crop: crop([0.2, 0.2, 0.8, 0.8], angle: 20), source: source), 0.5, 0.5)
        // Off the photo: a tight straighten's corner reaches past it.
        XCTAssertNil(HealMapping.spot(fromPicture: CGPoint(x: 0, y: 0), crop: crop(angle: 30), source: source))
    }

    func testAMarkIsTheSpotsRadiusOnThePicture() throws {
        let spot = EditRecipe.Spot(points: [[0.5, 0.5]], size: 0.1)
        // Radius 40 px of the 400 px long edge; the half crop shows 200 x 300 px.
        let mark = try XCTUnwrap(HealMapping.mark(spot, crop: crop([0.25, 0, 0.75, 1]), source: source))
        XCTAssertEqual(mark.midX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(mark.width, 80.0 / 200, accuracy: 1e-9)
        XCTAssertEqual(mark.height, 80.0 / 300, accuracy: 1e-9)
    }

    // MARK: Editor

    func testATapAddsOneSpotAsOneUndoStepAndItPersists() async throws {
        let item = try makeItem()
        var state = EditorFeature.State(item: item)
        state.original = Frame(image: .flat(shade: 0.4, width: 400, height: 300))
        state.recipe.crop = crop([0.25, 0, 0.75, 1])
        let store = TestStore(initialState: state) { EditorFeature() } withDependencies: { $0.engine = .testValue }
        store.exhaustivity = .off

        await store.send(.healTapped(CGPoint(x: 0.5, y: 0.5)))
        XCTAssertNil(store.state.recipe.spots, "taps do nothing unless Heal is open")

        await store.send(.toolTapped(.heal))
        await store.send(.healSizeChanged(0.05))
        await store.send(.healTapped(CGPoint(x: 0, y: 0.5)))
        await store.receive(\.healed)
        await store.finish()
        XCTAssertEqual(store.state.recipe.spots?.count, 1)
        XCTAssertEqual(store.state.recipe.spots?.first?.points, [[0.25, 0.5]])
        XCTAssertEqual(store.state.recipe.spots?.first?.size, 0.05)
        XCTAssertEqual(store.state.undoStack.count, 1)
        XCTAssertEqual(EditRecipe.load(from: item.sidecarURL).spots, store.state.recipe.spots)

        await store.send(.healTapped(CGPoint(x: 1, y: 1)))
        await store.receive(\.healed)
        XCTAssertEqual(store.state.recipe.spots?.count, 2)

        await store.send(.undoTapped)
        XCTAssertEqual(store.state.recipe.spots?.count, 1)
        await store.send(.undoTapped)
        XCTAssertNil(store.state.recipe.spots)
        await store.send(.redoTapped)
        XCTAssertEqual(store.state.recipe.spots?.count, 1)
        await store.finish()
        XCTAssertEqual(EditRecipe.load(from: item.sidecarURL).spots?.count, 1)
    }

    func testAnAnswerForAnOlderRecipeIsDropped() async throws {
        let item = try makeItem()
        var state = EditorFeature.State(item: item)
        state.tool = .heal
        state.healing = true
        let store = TestStore(initialState: state) { EditorFeature() } withDependencies: { $0.engine = .testValue }
        store.exhaustivity = .off
        var later = EditRecipe.empty
        later.spots = [EditRecipe.Spot(points: [[0.1, 0.1]])]
        var basis = EditRecipe.empty
        basis.values["light.exposure"] = 1
        await store.send(.healed(.success(later), basis: basis))
        XCTAssertFalse(store.state.healing)
        XCTAssertNil(store.state.recipe.spots)
        XCTAssertTrue(store.state.undoStack.isEmpty)
    }
}

/// The pinned engine's own spot commands, through EngineHost.
final class HealEngineTests: XCTestCase {
    func testAddTurnAndReplayInAFreshSession() async throws {
        let root = URL.temporaryDirectory.appending(path: "HealEngine-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = root.appending(path: "Photo/original.jpg")
        try FileManager.default.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try ImageIOCodec.write(.flat(shade: 0.4, width: 400, height: 300), as: .jpeg(quality: 0.9), to: photo)
        let host = EngineHost(presetMirror: root.appending(path: "NoPresets"))

        var recipe = try await host.edit(photo, .empty, "spot.add", #"{"mode":"heal","points":[[0.3,0.6]],"size":0.03}"#)
        let spot = try XCTUnwrap(recipe.spots?.first)
        XCTAssertEqual(recipe.spots?.count, 1)
        XCTAssertEqual(spot.points.first?[0] ?? 0, 0.3, accuracy: 1e-6)
        XCTAssertEqual(spot.points.first?[1] ?? 0, 0.6, accuracy: 1e-6)
        XCTAssertEqual(spot.size, 0.03, accuracy: 1e-6)
        XCTAssertNotNil(spot.source, "the engine picks the source at add and stores it")

        recipe.values["light.exposure"] = 0.3
        recipe = try await host.edit(photo, recipe, "photo.rotateRight", "{}")
        let turned = try XCTUnwrap(recipe.spots?.first?.points.first)
        XCTAssertEqual(turned[0], 0.4, accuracy: 1e-6, "a quarter turn clockwise takes (x, y) to (1 - y, x)")
        XCTAssertEqual(turned[1], 0.3, accuracy: 1e-6)

        let fresh = EngineHost(presetMirror: root.appending(path: "NoPresets"))
        let second = try await fresh.edit(photo, recipe, "spot.add", #"{"mode":"heal","points":[[0.5,0.5]]}"#)
        XCTAssertEqual(second.spots?.count, 2, "a fresh session puts the saved spots back before the command")
        XCTAssertEqual(second.spots?.first, recipe.spots?.first)
        let deleted = try await fresh.edit(photo, second, "spot.delete", #"{"index":0}"#)
        XCTAssertEqual(deleted.spots?.count, 1)
    }
}

/// HEAL-M follow-ups: select a spot by tapping it, drag it, resize it, remove them all; each change one undo step.
@MainActor
final class HealEditTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-healedit-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private let spots = [EditRecipe.Spot(points: [[0.2, 0.3]], size: 0.02, source: [0.05, 0]),
                         EditRecipe.Spot(points: [[0.7, 0.6]], size: 0.04, source: [-0.05, 0])]

    private func makeStore() throws -> (TestStoreOf<EditorFeature>, PhotoItem) {
        let source = root.appending(path: "source.jpg")
        try ImageIOCodec.write(.flat(shade: 0.4, width: 400, height: 300), as: .jpeg(quality: 0.9), to: source)
        let item = try PhotoLibrary(root: root.appending(path: "Library")).importFile(at: source)
        var state = EditorFeature.State(item: item)
        state.original = Frame(image: .flat(shade: 0.4, width: 400, height: 300))
        state.recipe.spots = spots
        state.tool = .heal
        let store = TestStore(initialState: state) { EditorFeature() } withDependencies: { $0.engine = .testValue }
        store.exhaustivity = .off
        return (store, item)
    }

    func testAHitFindsTheTopmostSpotUnderThePoint() {
        let source = CGSize(width: 400, height: 300)
        let overlapping = spots + [EditRecipe.Spot(points: [[0.21, 0.3]], size: 0.02)]
        XCTAssertEqual(HealMapping.hit(CGPoint(x: 0.7, y: 0.6), spots: spots, crop: nil, source: source), 1)
        XCTAssertEqual(HealMapping.hit(CGPoint(x: 0.21, y: 0.3), spots: overlapping, crop: nil, source: source), 2, "the last drawn wins")
        XCTAssertNil(HealMapping.hit(CGPoint(x: 0.5, y: 0.9), spots: spots, crop: nil, source: source))
    }

    func testTappingASpotSelectsItAndTappingElsewhereDeselectsWithoutHealing() async throws {
        let (store, _) = try makeStore()
        await store.send(.healTapped(CGPoint(x: 0.7, y: 0.6)))
        XCTAssertEqual(store.state.selectedSpot, 1)
        XCTAssertFalse(store.state.healing, "a tap on a spot does not add one")
        await store.send(.healTapped(CGPoint(x: 0.5, y: 0.9)))
        XCTAssertNil(store.state.selectedSpot)
        XCTAssertFalse(store.state.healing)
        XCTAssertEqual(store.state.recipe.spots, spots)
        XCTAssertTrue(store.state.undoStack.isEmpty)
    }

    func testADragMovesTheSelectedSpotAsOneUndoStepAndItPersists() async throws {
        let (store, item) = try makeStore()
        await store.send(.healTapped(CGPoint(x: 0.2, y: 0.3)))
        for step in 1...5 {
            await store.send(.healSpotDragged(from: CGPoint(x: 0.2, y: 0.3), to: CGPoint(x: 0.2 + 0.02 * Double(step), y: 0.3 + 0.01 * Double(step))))
        }
        await store.send(.healSpotDragEnded)
        await store.finish()
        let moved = try XCTUnwrap(store.state.recipe.spots?.first?.points.first)
        XCTAssertEqual(moved[0], 0.3, accuracy: 1e-9)
        XCTAssertEqual(moved[1], 0.35, accuracy: 1e-9)
        XCTAssertEqual(store.state.recipe.spots?.first?.source, [0.05, 0], "the patch moves with it")
        XCTAssertEqual(store.state.recipe.spots?.last, spots.last)
        XCTAssertEqual(store.state.undoStack.count, 1)
        XCTAssertEqual(EditRecipe.load(from: item.sidecarURL).spots, store.state.recipe.spots)

        await store.send(.undoTapped)
        XCTAssertEqual(store.state.recipe.spots, spots)
        XCTAssertNil(store.state.selectedSpot, "undo drops the selection")
    }

    func testADragWithoutASelectionDoesNothing() async throws {
        let (store, _) = try makeStore()
        await store.send(.healSpotDragged(from: CGPoint(x: 0.2, y: 0.3), to: CGPoint(x: 0.5, y: 0.5)))
        await store.send(.healSpotDragEnded)
        XCTAssertEqual(store.state.recipe.spots, spots)
        XCTAssertTrue(store.state.undoStack.isEmpty)
    }

    func testTheSizeSliderResizesTheSelectedSpotAsOneUndoStep() async throws {
        let (store, item) = try makeStore()
        await store.send(.healTapped(CGPoint(x: 0.7, y: 0.6)))
        await store.send(.healSizeChanged(0.05))
        await store.send(.healSizeChanged(0.06))
        await store.send(.sliderReleased)
        await store.finish()
        XCTAssertEqual(store.state.recipe.spots?.last?.size, 0.06)
        XCTAssertEqual(store.state.recipe.spots?.first, spots.first)
        XCTAssertEqual(store.state.healSize, EditorFeature.healSizeDefault, "the next spot's size is its own")
        XCTAssertEqual(store.state.undoStack.count, 1)
        XCTAssertEqual(EditRecipe.load(from: item.sidecarURL).spots?.last?.size, 0.06)
    }

    func testRemoveAllIsOneUndoStepAndAnEmptyListPersists() async throws {
        let (store, item) = try makeStore()
        await store.send(.healTapped(CGPoint(x: 0.7, y: 0.6)))
        await store.send(.healRemoveAllTapped)
        await store.finish()
        XCTAssertEqual(store.state.recipe.spots, [])
        XCTAssertNil(store.state.selectedSpot)
        XCTAssertEqual(store.state.undoStack.count, 1)
        XCTAssertEqual(EditRecipe.load(from: item.sidecarURL).spots, [], "empty, not nil, so the engine's spots are cleared too")
        var document: [String: Any] = ["spots": spots.map(\.json)]
        store.state.recipe.patch(&document)
        XCTAssertEqual(EditRecipe.Spot.list(document: document), [])

        await store.send(.undoTapped)
        XCTAssertEqual(store.state.recipe.spots, spots)
        await store.send(.healRemoveAllTapped)
        await store.send(.healRemoveAllTapped)
        XCTAssertEqual(store.state.undoStack.count, 1, "nothing to remove adds no step")
    }
}
