import ComposableArchitecture
import CoreGraphics
import LightTableKit
import XCTest
@testable import LightTableMobile

@MainActor
final class StraightenTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-straighten-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeStore(engine: EngineClient) throws -> StoreOf<EditorFeature> {
        let source = root.appending(path: "source.jpg")
        try ImageIOCodec.write(.flat(shade: 0.4, width: 400, height: 300), as: .jpeg(quality: 0.9), to: source)
        let item = try PhotoLibrary(root: root.appending(path: "Library")).importFile(at: source)
        return Store(initialState: EditorFeature.State(item: item)) { EditorFeature() } withDependencies: { $0.engine = engine }
    }

    func testRulerMathClampsAndStepsByATenth() {
        XCTAssertEqual(StraightenRuler.angle(from: 0, translation: -80), 10)
        XCTAssertEqual(StraightenRuler.angle(from: 0, translation: 80), -10)
        XCTAssertEqual(StraightenRuler.angle(from: 0, translation: -1), 0.1)
        XCTAssertEqual(StraightenRuler.angle(from: 40, translation: -400), 45)
        XCTAssertEqual(StraightenRuler.angle(from: -40, translation: 400), -45)
        XCTAssertEqual(StraightenRuler.readout(-0.01), "0.0°")
        XCTAssertEqual(StraightenRuler.readout(-3.26), "-3.3°")
    }

    func testADragIsOneUndoStepEndingAtTheLastAngleAndCancelPutsItBack() async throws {
        let store = try makeStore(engine: .testValue)
        let driver = StraightenDriver(session: MobileEditSession(store: store, engine: .testValue))
        for tenth in 1...30 { driver.move(to: Double(tenth) / 10) }
        XCTAssertEqual(driver.dragged, 3)
        await driver.end()
        XCTAssertNil(driver.dragged)
        XCTAssertEqual(store.recipe.crop?.angle, 3)
        XCTAssertEqual(store.undoStack.count, 1)

        driver.move(to: -5)
        driver.cancel()
        await driver.end()
        XCTAssertEqual(store.recipe.crop?.angle, 3)
        XCTAssertEqual(store.undoStack.count, 1)
    }

    /// The real engine shrinks the crop to fit the turned photo; turning back to 0 gives the whole photo again.
    func testTheEngineFitsTheCropAndZeroGivesItBack() async throws {
        let store = try makeStore(engine: .liveValue)
        let session = MobileEditSession(store: store, engine: .liveValue)
        let driver = StraightenDriver(session: session)
        for angle in stride(from: 1.0, through: 10, by: 1) { driver.move(to: angle) }
        await driver.end()
        let turned = try XCTUnwrap(store.recipe.crop)
        XCTAssertEqual(turned.angle, 10, accuracy: 1e-6)
        XCTAssertGreaterThan(turned.rect[0], 0.01, "fitted inside the turned photo")

        driver.move(to: 4)
        driver.move(to: 0)
        await driver.end()
        let back = try XCTUnwrap(store.recipe.crop)
        XCTAssertEqual(back.angle, 0, accuracy: 1e-6)
        zip(back.rect, [0, 0, 1, 1]).forEach { XCTAssertEqual($0, $1, accuracy: 1e-6) }
        XCTAssertEqual(store.undoStack.count, 2)
    }
}
