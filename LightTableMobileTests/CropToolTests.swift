import ComposableArchitecture
import CoreGraphics
import LightTableKit
import SwiftUI
import XCTest
@testable import LightTableMobile

@MainActor
final class CropToolTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-croptool-" + UUID().uuidString, directoryHint: .isDirectory)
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

    private func cropped(_ rect: [Double]) -> EditRecipe.Crop {
        var crop = EditRecipe.Crop()
        crop.rect = rect
        return crop
    }

    func testOpeningTheToolDrawsTheWholePhotoAndCheckKeepsTheCrop() async throws {
        let item = try makeItem()
        let asked = LockIsolated<[Bool]>([])
        var state = EditorFeature.State(item: item)
        state.viewport = Viewport(visible: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3), pastProxy: true)
        let store = TestStore(initialState: state) { EditorFeature() } withDependencies: {
            $0.engine.render = { url, recipe, quality, noCrop in
                asked.withValue { $0.append(noCrop) }
                return try await EngineClient.testValue.render(url, recipe, quality, noCrop)
            }
        }
        store.exhaustivity = .off

        await store.send(.toolTapped(.crop))
        await store.receive(\.rendered)
        XCTAssertEqual(store.state.viewport, .fit, "no zoom in the crop tool")
        XCTAssertEqual(store.state.frame?.noCrop, true)
        XCTAssertEqual(store.state.cropEntry?.tool, .adjust)

        await store.send(.cropChanged(cropped([0, 0, 0.5, 1]), inGesture: false))
        await store.finish()
        await store.send(.cropDoneTapped)
        await store.receive(\.rendered)
        XCTAssertEqual(store.state.tool, .adjust, "back to the tool it was opened from")
        XCTAssertNil(store.state.cropEntry)
        XCTAssertEqual(store.state.recipe.crop?.rect, [0, 0, 0.5, 1])
        XCTAssertEqual(store.state.undoStack.count, 1)
        let frame = try XCTUnwrap(store.state.frame)
        XCTAssertFalse(frame.noCrop)
        XCTAssertEqual(frame.image.width * 2, frame.image.height, "the editor shows the cropped picture")
        XCTAssertEqual(asked.value.last, false)
        XCTAssertTrue(asked.value.contains(true))
        await store.finish()
    }

    func testXPutsBackThePhotoAndTheUndoHistoryAndAnotherToolKeepsTheCrop() async throws {
        let item = try makeItem()
        var state = EditorFeature.State(item: item)
        state.recipe.values["light.exposure"] = 0.5
        state.undoStack = [.empty]
        let store = TestStore(initialState: state) { EditorFeature() }
        store.exhaustivity = .off

        await store.send(.toolTapped(.crop))
        await store.send(.cropChanged(cropped([0, 0, 0.5, 1]), inGesture: false))
        await store.send(.cropGestureBegan)
        await store.send(.cropChanged(cropped([0.1, 0, 0.6, 1]), inGesture: true))
        await store.send(.cropGestureEnded)
        XCTAssertEqual(store.state.undoStack.count, 3)
        await store.send(.cropCancelTapped)
        XCTAssertNil(store.state.recipe.crop)
        XCTAssertEqual(store.state.recipe.values["light.exposure"], 0.5)
        XCTAssertEqual(store.state.undoStack, [.empty])
        XCTAssertEqual(store.state.tool, .adjust)
        XCTAssertEqual(EditRecipe.load(from: item.sidecarURL).crop, nil)

        await store.send(.toolTapped(.crop))
        await store.send(.cropChanged(cropped([0, 0, 0.5, 1]), inGesture: false))
        await store.send(.toolTapped(.info))
        XCTAssertEqual(store.state.tool, .info)
        XCTAssertNil(store.state.cropEntry)
        XCTAssertEqual(store.state.recipe.crop?.rect, [0, 0, 0.5, 1], "leaving by another tool keeps the crop")
        await store.finish()
    }

    func testAHandleIsTakenWithinItsHitRadiusAndPointsMapBackToTheFrame() throws {
        let picture = CGSize(width: 400, height: 300)
        let rect = CropCanvas.fitted(picture, in: CGRect(x: 0, y: 0, width: 393, height: 500).insetBy(dx: CropCanvas.hitRadius, dy: CropCanvas.hitRadius))
        XCTAssertEqual(rect.width / rect.height, 4.0 / 3, accuracy: 1e-9)
        let frame = try XCTUnwrap(CropFrame(document: cropped([0.25, 0.25, 0.75, 0.75]).document, picture: picture, in: rect))
        let corner = frame.quad[0]
        XCTAssertEqual(frame.hit(at: CGPoint(x: corner.x - 15, y: corner.y - 15), radius: CropCanvas.hitRadius), "topLeft")
        XCTAssertEqual(frame.hit(at: CGPoint(x: rect.midX, y: rect.midY), radius: CropCanvas.hitRadius), "move")
        XCTAssertNil(frame.hit(at: CGPoint(x: rect.minX + 2, y: rect.minY + 2), radius: CropCanvas.hitRadius))
        let back = frame.straightened(fromScreen: corner)
        XCTAssertEqual(back.x, 0.25, accuracy: 1e-9)
        XCTAssertEqual(back.y, 0.25, accuracy: 1e-9)
    }

    /// The crop tool's chrome to PNGs in the temporary folder (no assertions on the picture, only that it was written).
    func testRenderCropToolChrome() async throws {
        let item = PhotoItem(id: UUID(), root: root, originalName: "original.jpg", importedAt: Date(timeIntervalSince1970: 1_800_000_000))
        var state = EditorFeature.State(item: item)
        state.tool = .crop
        state.cropEntry = .init(recipe: .empty, undoCount: 0, redoStack: [], tool: .adjust)
        state.frame = Frame(image: .flat(shade: 0.45, width: 800, height: 600), noCrop: true)
        var crop = cropped([0.12, 0.1, 0.82, 0.9])
        crop.angle = 4
        crop.aspect = [400, 500]
        state.recipe.crop = crop
        let store: StoreOf<EditorFeature> = Store(initialState: state) { EmptyReducer() }
        let url = root.deletingLastPathComponent().appending(path: "ltm-snap-crop.png")
        let image = try await Snapshot.render(EditorView(store: store))
        try XCTUnwrap(image.pngData()).write(to: url)
        XCTAssertGreaterThan(try Data(contentsOf: url).count, 10_000)
        print("SNAPSHOT \(url.path)")
    }
}

/// A real window in the host app, so ScrollViews, glass and UIKit-backed views draw (ImageRenderer leaves them out).
@MainActor
enum Snapshot {
    static func render(_ view: some View) async throws -> UIImage {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(600))
        defer { window.isHidden = true }
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
    }
}
