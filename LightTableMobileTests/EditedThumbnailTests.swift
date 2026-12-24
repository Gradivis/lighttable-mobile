import ComposableArchitecture
import CoreGraphics
import XCTest
@testable import LightTableMobile

/// EDTHUMB: closing the editor on an edit writes `thumb-edit.jpg` beside `thumb.jpg`, and the grid shows it.
@MainActor
final class EditedThumbnailTests: XCTestCase {
    private var library: PhotoLibrary!
    private var item: PhotoItem!

    override func setUpWithError() throws {
        let root = URL.temporaryDirectory.appending(path: "ltm-edthumb-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        library = PhotoLibrary(root: root)
        let context = CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.3, green: 0.6, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let jpeg = URL.temporaryDirectory.appending(path: "edthumb-" + UUID().uuidString + ".jpg")
        try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.9), to: jpeg)
        item = try library.importFile(at: jpeg)
        XCTAssertTrue(library.makeThumbnail(for: item))
    }

    /// The editor open on `item` with `recipe`, already saved to the sidecar as the editor's commits do.
    private func storeWithEditor(_ recipe: EditRecipe) throws -> TestStoreOf<LibraryFeature> {
        try recipe.save(to: item.sidecarURL)
        var state = LibraryFeature.State()
        state.items = [item]
        var editor = EditorFeature.State(item: item)
        editor.recipe = recipe
        state.editor = editor
        let store = TestStore(initialState: state) { LibraryFeature() } withDependencies: { [library] in $0.photoLibrary = library! }
        store.exhaustivity = .off
        return store
    }

    private var edited: EditRecipe {
        var recipe = EditRecipe.empty
        recipe.values["light.exposure"] = 1
        return recipe
    }

    private func editedExists() -> Bool { FileManager.default.fileExists(atPath: item.editedThumbnailURL.path) }

    func testClosingWithAnEditWritesEditedThumbnailAndLeavesOriginalUntouched() async throws {
        let original = try Data(contentsOf: item.thumbnailURL)
        let store = try storeWithEditor(edited)

        await store.send(.editor(.presented(.closeTapped)))
        await store.receive(\.editedThumbnailChanged) { $0.thumbnailStamps[self.item.id] = 1 }
        await store.finish()

        XCTAssertTrue(editedExists())
        XCTAssertNotNil(ImageIOCodec.thumbnail(item.editedThumbnailURL, maxPixels: 4096))
        XCTAssertEqual(try Data(contentsOf: item.thumbnailURL), original)
        XCTAssertEqual(item.gridThumbnailURL, item.editedThumbnailURL)
    }

    func testGridPrefersEditedThumbnailWhenPresent() throws {
        XCTAssertEqual(item.gridThumbnailURL, item.thumbnailURL)
        try library.storeEditedThumbnail(.flat(shade: 0.3, width: 16, height: 12), for: item)
        XCTAssertEqual(item.gridThumbnailURL, item.editedThumbnailURL)
    }

    func testRevertToOriginalRemovesEditedThumbnail() async throws {
        let original = try Data(contentsOf: item.thumbnailURL)
        try library.storeEditedThumbnail(.flat(shade: 0.3, width: 16, height: 12), for: item)
        let store = try storeWithEditor(.empty)

        await store.send(.editor(.presented(.closeTapped)))
        await store.receive(\.editedThumbnailChanged) { $0.thumbnailStamps[self.item.id] = 1 }
        await store.finish()

        XCTAssertFalse(editedExists())
        XCTAssertEqual(try Data(contentsOf: item.thumbnailURL), original)
        XCTAssertEqual(item.gridThumbnailURL, item.thumbnailURL)
    }

    func testNoEditWritesNoFile() async throws {
        let store = try storeWithEditor(.empty)

        await store.send(.editor(.presented(.closeTapped)))
        await store.finish()

        XCTAssertFalse(editedExists())
        XCTAssertEqual(store.state.thumbnailStamps, [:])
    }

    func testUnchangedEditDoesNotRenderAgain() async throws {
        try recipeSaved(edited)
        try library.storeEditedThumbnail(.flat(shade: 0.3, width: 16, height: 12), for: item)
        let before = try Data(contentsOf: item.editedThumbnailURL)
        var state = LibraryFeature.State()
        var editor = EditorFeature.State(item: item)
        editor.recipe = edited
        state.editor = editor
        let store = TestStore(initialState: state) { LibraryFeature() } withDependencies: { [library] in $0.photoLibrary = library! }
        store.exhaustivity = .off

        await store.send(.editor(.presented(.closeTapped)))
        await store.finish()

        XCTAssertEqual(store.state.thumbnailStamps, [:])
        XCTAssertEqual(try Data(contentsOf: item.editedThumbnailURL), before)
    }

    private func recipeSaved(_ recipe: EditRecipe) throws { try recipe.save(to: item.sidecarURL) }
}
