import ComposableArchitecture
import CoreGraphics
import XCTest
@testable import LightTableMobile

/// MSEL1: Select mode on the library grid, and deleting the selected photos after a confirm.
@MainActor
final class LibrarySelectTests: XCTestCase {
    private var library: PhotoLibrary!

    override func setUpWithError() throws {
        let root = URL.temporaryDirectory.appending(path: "ltm-msel1-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        library = PhotoLibrary(root: root)
    }

    private func makeItems(_ count: Int) throws -> [PhotoItem] {
        let context = CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.3, green: 0.6, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let jpeg = URL.temporaryDirectory.appending(path: "msel1-" + UUID().uuidString + ".jpg")
        try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.9), to: jpeg)
        for _ in 0..<count { try library.importFile(at: jpeg) }
        return library.items()
    }

    private func makeStore(_ state: LibraryFeature.State) -> TestStoreOf<LibraryFeature> {
        TestStore(initialState: state) { LibraryFeature() } withDependencies: { [library] in $0.photoLibrary = library! }
    }

    private func state(items: [PhotoItem], isSelecting: Bool = false, selection: Set<UUID> = []) -> LibraryFeature.State {
        var state = LibraryFeature.State()
        state.items = items
        state.isSelecting = isSelecting
        state.selection = selection
        return state
    }

    private func exists(_ item: PhotoItem) -> Bool { FileManager.default.fileExists(atPath: item.folder.path) }

    func testSelectThenCancelLeavesModeAndClearsSelection() async throws {
        let items = try makeItems(2)
        let store = makeStore(state(items: items))

        await store.send(.selectTapped) { $0.isSelecting = true }
        await store.send(.photoTapped(items[0])) { $0.selection = [items[0].id] }
        await store.send(.cancelSelectTapped) {
            $0.isSelecting = false
            $0.selection = []
        }
    }

    func testTapInSelectModeTogglesAndNeverOpensEditor() async throws {
        let items = try makeItems(2)
        let store = makeStore(state(items: items, isSelecting: true))

        await store.send(.photoTapped(items[0])) { $0.selection = [items[0].id] }
        await store.send(.photoTapped(items[1])) { $0.selection = [items[0].id, items[1].id] }
        await store.send(.photoTapped(items[0])) { $0.selection = [items[1].id] }
        XCTAssertNil(store.state.editor)
    }

    func testDeleteWithNothingSelectedDoesNothing() async throws {
        let items = try makeItems(1)
        let store = makeStore(state(items: items, isSelecting: true))
        await store.send(.deleteSelectedTapped)
    }

    func testCancellingTheConfirmKeepsSelection() async throws {
        let items = try makeItems(2)
        let store = makeStore(state(items: items, isSelecting: true, selection: [items[0].id]))

        await store.send(.deleteSelectedTapped) { $0.confirmingDelete = true }
        await store.send(.deleteConfirmDismissed) { $0.confirmingDelete = false }
        XCTAssertTrue(items.allSatisfy(exists))
    }

    func testDeleteSelectedRemovesExactlyTheSelectedFolders() async throws {
        let items = try makeItems(4)
        let chosen: Set<UUID> = [items[0].id, items[2].id, items[3].id]
        let store = makeStore(state(items: items, isSelecting: true, selection: chosen))

        await store.send(.deleteSelectedTapped) { $0.confirmingDelete = true }
        XCTAssertEqual(LibraryFeature.confirmTitle(count: 3), "Delete 3 photos from LightTable?")
        XCTAssertEqual(LibraryFeature.confirmTitle(count: 1), "Delete 1 photo from LightTable?")
        await store.send(.confirmDeleteSelected) {
            $0.confirmingDelete = false
            $0.isSelecting = false
            $0.selection = []
            $0.items = [items[1]]
        }
        XCTAssertEqual(items.map(exists), [false, true, false, false])
        XCTAssertTrue(FileManager.default.fileExists(atPath: items[1].sidecarURL.path))
    }

    func testPartialFailureCarriesOnAndReportsCount() async throws {
        let items = try makeItems(3)
        try library.delete(items[1])
        let store = makeStore(state(items: items, isSelecting: true, selection: Set(items.map(\.id))))

        await store.send(.deleteSelectedTapped) { $0.confirmingDelete = true }
        await store.send(.confirmDeleteSelected) {
            $0.confirmingDelete = false
            $0.isSelecting = false
            $0.selection = []
            $0.items = []
            $0.deleteError = "1 photo could not be deleted."
        }
        XCTAssertFalse(items.contains(where: exists))
        await store.send(.dismissDeleteError) { $0.deleteError = nil }
    }

    func testSingleDeleteUnchanged() async throws {
        let items = try makeItems(2)
        let store = makeStore(state(items: items))

        await store.send(.deleteTapped(items[0])) { $0.items = [items[1]] }
        XCTAssertFalse(exists(items[0]))
        XCTAssertTrue(exists(items[1]))
    }
}
