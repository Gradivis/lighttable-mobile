import ComposableArchitecture
import CoreGraphics
import ImageIO
import LightTableKit
import XCTest
@testable import LightTableMobile

@MainActor
final class CropTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-crop-" + UUID().uuidString, directoryHint: .isDirectory)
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

    private func makeStore(_ item: PhotoItem) -> StoreOf<EditorFeature> {
        Store(initialState: EditorFeature.State(item: item)) { EditorFeature() } withDependencies: { $0.engine = .testValue }
    }

    // MARK: edit.json

    func testV2SidecarLoadsWithNoCropAndV3RoundTrips() throws {
        let sidecar = root.appending(path: "edit.json")
        try Data(#"{"version":2,"presetID":"lt.x","presetAmount":80,"values":{"light.exposure":0.5}}"#.utf8).write(to: sidecar)
        var recipe = EditRecipe.load(from: sidecar)
        XCTAssertEqual(recipe.presetID, "lt.x")
        XCTAssertEqual(recipe.presetAmount, 80)
        XCTAssertNil(recipe.crop)

        var crop = EditRecipe.Crop()
        crop.rect = [0.1, 0.2, 0.7, 0.9]
        crop.angle = -3.25
        crop.aspect = [400, 500]
        crop.orientation = "Rotate90"
        crop.flipH = true
        recipe.crop = crop
        try recipe.save(to: sidecar)
        let text = try String(contentsOf: sidecar, encoding: .utf8)
        XCTAssertTrue(text.contains(#""version" : 3"#), text)
        XCTAssertEqual(EditRecipe.load(from: sidecar), recipe)
    }

    func testCropReadsAndPatchesTheEngineDocumentKeepingOtherFields() throws {
        let engineDocument: [String: Any] = [
            "process": 8, "orientation": "Rotate270",
            "crop": ["geometry": ["rect": ["x0": 0.1, "y0": 0.2, "x1": 0.8, "y1": 0.9], "angle": 2.5], "aspect": [4, 5],
                     "flip_h": false, "flip_v": true, "other": 7],
        ]
        let crop = try XCTUnwrap(EditRecipe.Crop(document: engineDocument))
        XCTAssertEqual(crop.rect, [0.1, 0.2, 0.8, 0.9])
        XCTAssertEqual(crop.angle, 2.5)
        XCTAssertEqual(crop.aspect, [4, 5])
        XCTAssertEqual(crop.orientation, "Rotate270")
        XCTAssertTrue(crop.flipV)

        var other: [String: Any] = ["process": 8, "crop": ["other": 7]]
        var free = crop
        free.aspect = nil
        free.patch(&other)
        XCTAssertEqual(other["process"] as? Int, 8)
        XCTAssertEqual((other["crop"] as? [String: Any])?["other"] as? Int, 7, "fields the phone does not know are kept")
        XCTAssertTrue((other["crop"] as? [String: Any])?["aspect"] is NSNull)
        XCTAssertEqual(EditRecipe.Crop(document: other), free)

        let frame = try XCTUnwrap(CropFrame(document: crop.document, picture: CGSize(width: 300, height: 400),
                                            in: CGRect(x: 0, y: 0, width: 300, height: 400)))
        zip(frame.rect, [0.1, 0.2, 0.8, 0.9]).forEach { XCTAssertEqual($0, $1, accuracy: 1e-9, "Kit's CropFrame reads the synthesised document") }
        XCTAssertEqual(frame.angle, 2.5)
        XCTAssertNotNil(CropFrame.shapeLock(of: crop.document))
        XCTAssertNil(EditRecipe.Crop(document: "not an object"))
    }

    func testOutputLongEdgeFollowsTheCropAndTheTurn() {
        var crop = EditRecipe.Crop()
        XCTAssertEqual(crop.outputLongEdge(sourceLongEdge: 6000, sourceAspect: 1.5), 6000)
        crop.rect = [0, 0, 0.5, 1]
        XCTAssertEqual(crop.outputLongEdge(sourceLongEdge: 6000, sourceAspect: 1.5), 4000, "3000 x 4000 out of 6000 x 4000")
        crop.orientation = "Rotate90"
        XCTAssertEqual(crop.outputLongEdge(sourceLongEdge: 6000, sourceAspect: 1.5), 6000, "2000 x 6000 out of 4000 x 6000")
    }

    // MARK: Session, driver and undo (fake engine)

    func testADragOfManyMovesIsOneUndoStepAndUndoPutsTheCropBack() async throws {
        let store = makeStore(try makeItem())
        let session = MobileEditSession(store: store, engine: .testValue)
        let driver = CropDragDriver(session: session, currentRect: { CropFrame.rect(of: session.document) })
        driver.begin(handle: "move", at: CGPoint(x: 0.5, y: 0.5))
        for step in 1...10 {
            driver.move(to: CGPoint(x: 0.5 - Double(step) * 0.01, y: 0.5))
            if step % 3 == 0 { await driver.settled() }
        }
        driver.end()
        await driver.settled()
        let rect = try XCTUnwrap(store.recipe.crop?.rect)
        XCTAssertEqual(rect[0], -0.1, accuracy: 1e-9, "every move is against the start, so the last one wins")
        XCTAssertEqual(store.undoStack.count, 1)
        XCTAssertFalse(session.interacting)

        store.send(.undoTapped)
        XCTAssertNil(store.recipe.crop)
        store.send(.redoTapped)
        XCTAssertEqual(store.recipe.crop?.rect, rect)
    }

    func testCancelPutsBackTheCropWithNoUndoStepAndDropsALateAnswer() async throws {
        let store = makeStore(try makeItem())
        let session = MobileEditSession(store: store, engine: .testValue)
        let driver = CropDragDriver(session: session, currentRect: { CropFrame.rect(of: session.document) })
        driver.begin(handle: "move", at: CGPoint(x: 0.5, y: 0.5))
        driver.move(to: CGPoint(x: 0.6, y: 0.5))
        await driver.settled()
        XCTAssertNotNil(store.recipe.crop)
        driver.move(to: CGPoint(x: 0.7, y: 0.5))
        driver.cancel()
        await driver.settled()
        XCTAssertNil(store.recipe.crop)
        XCTAssertTrue(store.undoStack.isEmpty)
    }

    func testAShapePickOrTurnIsOneStepAndNothingChangedIsNone() async throws {
        let store = makeStore(try makeItem())
        let session = MobileEditSession(store: store, engine: .testValue)
        let picked = try await session.pickShape(.fourFive)
        XCTAssertTrue(picked)
        let turned = try await session.turn(.flipHorizontal)
        XCTAssertTrue(turned)
        XCTAssertEqual(store.undoStack.count, 2)
        XCTAssertEqual(store.recipe.crop?.aspect, [4, 5])
        XCTAssertEqual(store.recipe.crop?.flipH, true)
        store.send(.resetTapped)
        let reset = try await session.perform("crop.reset")
        XCTAssertFalse(reset, "the default crop on an uncropped photo is no change")
    }

    func testSwapIsOneUndoStepAndSwapsTheLockBackAndForth() async throws {
        let store = makeStore(try makeItem())
        let session = MobileEditSession(store: store, engine: .testValue)
        _ = try await session.perform("crop.aspect", params: #"{"aspect":"4x5"}"#)
        XCTAssertEqual(store.recipe.crop?.aspect, [4, 5])
        let before = store.undoStack.count
        let swapped = try await session.rotateShape()
        XCTAssertTrue(swapped)
        XCTAssertEqual(store.recipe.crop?.aspect, [5, 4])
        XCTAssertEqual(store.undoStack.count, before + 1)
        let back = try await session.rotateShape()
        XCTAssertTrue(back)
        XCTAssertEqual(store.recipe.crop?.aspect, [4, 5])
    }

    /// Views are not in the test bundle: check the swap button is wired to the engine command.
    func testCropControlsWireTheSwapButton() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LightTableMobile/Editor/EditorView.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(source.contains("session.rotateShape()"))
        XCTAssertTrue(source.contains("Text(\"Swap\")"))
    }

    func testEditorSendsNoCropOnlyWithTheCropToolOpen() async throws {
        let item = try makeItem()
        let asked = LockIsolated<[Bool]>([])
        var state = EditorFeature.State(item: item)
        state.recipe.crop = EditRecipe.Crop()
        state.recipe.crop?.rect = [0, 0, 0.5, 1]
        let store = TestStore(initialState: state) { EditorFeature() } withDependencies: {
            $0.engine.render = { _, recipe, quality, noCrop in
                asked.withValue { $0.append(noCrop) }
                return try await EngineClient.testValue.render(item.originalURL, recipe, quality, noCrop)
            }
        }
        store.exhaustivity = .off
        await store.send(.sliderChanged("light.exposure", 1))
        await store.send(.sliderReleased)
        await store.finish()
        XCTAssertEqual(asked.value, [false, false])
        let frame = try XCTUnwrap(store.state.frame?.image)
        XCTAssertEqual(frame.width * 2, frame.height, "the fake crops the picture to half its width")
    }
}

/// The real engine: crop commands, the replay of a saved crop, the crop tool's picture and export.
final class CropEngineTests: XCTestCase {
    private func photo() throws -> (EngineHost, URL) {
        let root = URL.temporaryDirectory.appending(path: "CropEngine-\(UUID().uuidString)")
        let photo = root.appending(path: "Photo/original.jpg")
        try FileManager.default.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try ImageIOCodec.write(.flat(shade: 0.4, width: 400, height: 300), as: .jpeg(quality: 0.9), to: photo)
        return (EngineHost(presetMirror: root.appending(path: "NoPresets")), photo)
    }

    func testCropSetCropsTheExportAndAFreshSessionReplaysIt() async throws {
        let (host, photo) = try photo()
        let crop = try await host.perform(photo, .empty, "crop.set", #"{"rect":[0,0,0.5,1]}"#)
        XCTAssertEqual(crop.rect[2], 0.5, accuracy: 1e-6)
        var recipe = EditRecipe.empty
        recipe.crop = crop
        // The engine's "own size" puts the source's long edge on the crop's, so export asks for the crop's own long edge.
        let edge = crop.outputLongEdge(sourceLongEdge: 400, sourceAspect: 4.0 / 3)
        XCTAssertEqual(edge, 300)
        let full = try await host.render(photo, recipe, .full(maxEdge: edge))
        XCTAssertEqual(full.image.width, 200)
        XCTAssertEqual(full.image.height, 300)

        let tool = try await host.render(photo, recipe, .full(maxEdge: nil), noCrop: true)
        XCTAssertEqual(tool.image.width, 400, "the crop tool draws the whole photo")
        XCTAssertEqual(tool.image.height, 300)

        recipe.values["light.exposure"] = 0.5
        let lit = try await host.render(photo, recipe, .full(maxEdge: edge))
        XCTAssertEqual(lit.image.width, 200, "a slider over a cropped photo keeps the crop")

        let (fresh, _) = try self.photo()
        let replayed = try await fresh.render(photo, recipe, .full(maxEdge: edge))
        XCTAssertEqual(replayed.image.width, 200, "a new session puts the saved crop back")

        recipe.crop = nil
        let uncropped = try await host.render(photo, recipe, .full(maxEdge: nil))
        XCTAssertEqual(uncropped.image.width, 400, "dropping the crop (undo to before it) rebuilds")
    }

    @MainActor
    func testExportWritesTheCroppedPixels() async throws {
        let (_, photo) = try photo()
        let library = photo.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Library")
        let item = try PhotoLibrary(root: library).importFile(at: photo)
        var state = EditorFeature.State(item: item)
        state.recipe.crop = try await EngineHost.shared.perform(item.originalURL, .empty, "crop.set", #"{"rect":[0.25,0,0.75,1]}"#)
        state.photoLongEdge = 400
        state.original = Frame(image: .flat(shade: 0.4, width: 400, height: 300))
        let store = TestStore(initialState: state) { EditorFeature() } withDependencies: { $0.engine = .liveValue }
        store.exhaustivity = .off
        await store.send(.exportRequested(.png, .renderOnly))
        await store.receive(\.exported, timeout: .seconds(30))
        let url = try XCTUnwrap(store.state.exportedURL, store.state.toast?.message ?? "no toast, exporting \(store.state.isExporting)")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 200)
        XCTAssertEqual(image.height, 300)
    }

    func testDragAspectTurnAndStraightenAnswerTheNewFraming() async throws {
        let (host, photo) = try photo()
        var recipe = EditRecipe.empty
        recipe.crop = try await host.perform(photo, recipe, "crop.drag",
                                             #"{"handle":"right","from":[1,0.5],"to":[0.75,0.5],"start":[0,0,1,1]}"#)
        XCTAssertEqual(try XCTUnwrap(recipe.crop?.rect[2]), 0.75, accuracy: 1e-6)
        recipe.crop = try await host.perform(photo, recipe, "crop.aspect", #"{"aspect":"1x1"}"#)
        XCTAssertNotNil(recipe.crop?.aspect)
        recipe.crop = try await host.perform(photo, recipe, "photo.flipHorizontal", "{}")
        XCTAssertEqual(recipe.crop?.flipH, true)
        recipe.crop = try await host.perform(photo, recipe, "photo.rotateRight", "{}")
        XCTAssertEqual(recipe.crop?.orientation, "Rotate90")
        recipe.crop = try await host.perform(photo, recipe, "crop.straighten", #"{"angle":5}"#)
        XCTAssertEqual(try XCTUnwrap(recipe.crop?.angle), 5, accuracy: 1e-6)
        let rendered = try await host.render(photo, recipe, .full(maxEdge: nil))
        XCTAssertEqual(Double(rendered.image.width) / Double(rendered.image.height), 1, accuracy: 0.02, "the 1:1 lock holds")
        recipe.crop = try await host.perform(photo, recipe, "crop.reset", "{}")
        XCTAssertEqual(recipe.crop?.rect, [0, 0, 1, 1])
        XCTAssertEqual(recipe.crop?.angle, 0)
    }
}
