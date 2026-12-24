import ComposableArchitecture
import CoreGraphics
import XCTest
@testable import LightTableMobile

final class ZoomMathTests: XCTestCase {
    func testRegionAtOneToOneKeepsThePhotosOwnPixels() throws {
        let photo = CGSize(width: 6000, height: 4000)
        let visible = CGRect(x: 0.5, y: 0.25, width: 0.25, height: 0.25)
        let region = try XCTUnwrap(ZoomMath.region(visible: visible, photo: photo))
        XCTAssertEqual(region, RegionRequest(fullWidth: 6000, fullHeight: 4000, x: 3000, y: 1000, width: 1500, height: 1000))
        XCTAssertEqual(region.normalized, visible)
    }

    func testRegionIsScaledDownSoNoSideExceedsTheTileCap() throws {
        let region = try XCTUnwrap(ZoomMath.region(visible: CGRect(x: 0, y: 0, width: 0.8, height: 0.8), photo: CGSize(width: 8000, height: 6000)))
        XCTAssertLessThanOrEqual(max(region.width, region.height), ZoomMath.maxTile)
        XCTAssertLessThan(region.fullWidth, 8000)
        XCTAssertLessThanOrEqual(region.x + region.width, region.fullWidth)
        XCTAssertLessThanOrEqual(region.y + region.height, region.fullHeight)
    }

    func testRegionRejectsEmptyViews() {
        XCTAssertNil(ZoomMath.region(visible: .zero, photo: CGSize(width: 100, height: 100)))
        XCTAssertNil(ZoomMath.region(visible: Viewport.fit.visible, photo: .zero))
    }

    func testPastProxyOnlyOnceTheViewNeedsMoreThanTheProxyHolds() {
        XCTAssertFalse(ZoomMath.pastProxy(zoom: 1, fitLongPixels: 1170, proxyEdge: 2048))
        XCTAssertTrue(ZoomMath.pastProxy(zoom: 2, fitLongPixels: 1170, proxyEdge: 2048))
        XCTAssertEqual(ZoomMath.oneToOneZoom(photoLongEdge: 6000, fitLongPixels: 1200), 5)
    }

    func testVisibleRectFollowsOffsetAndZoom() {
        let bounds = CGSize(width: 400, height: 300)
        let fit = ZoomMath.visibleRect(offset: .zero, zoom: 1, bounds: bounds, fitContent: bounds)
        XCTAssertEqual(fit, Viewport.fit.visible)
        let quarter = ZoomMath.visibleRect(offset: CGPoint(x: 400, y: 300), zoom: 2, bounds: bounds, fitContent: bounds)
        XCTAssertEqual(quarter, CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        // A picture narrower than the view (centred by an inset, so the offset is negative) is all visible.
        let narrow = ZoomMath.visibleRect(offset: CGPoint(x: -50, y: 0), zoom: 1, bounds: bounds, fitContent: CGSize(width: 300, height: 300))
        XCTAssertEqual(narrow, Viewport.fit.visible)
    }

    func testPhotoSizeUsesTheFramesAspect() {
        XCTAssertEqual(ZoomMath.photoSize(longEdge: 6000, frameWidth: 2048, frameHeight: 1536), CGSize(width: 6000, height: 4500))
    }
}

@MainActor
final class ZoomReducerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-zoom-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeItem() throws -> PhotoItem {
        let context = CGContext(data: nil, width: 512, height: 384, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.4, green: 0.35, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 512, height: 384))
        let source = root.appending(path: "source.jpg")
        try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.95), to: source)
        return try PhotoLibrary(root: root.appending(path: "Library")).importFile(at: source)
    }

    private func zoomedState(_ item: PhotoItem) -> EditorFeature.State {
        var state = EditorFeature.State(item: item)
        state.frame = Frame(image: .flat(shade: 0.5, width: 256, height: 192))
        state.photoLongEdge = 6000
        return state
    }

    func testZoomPastProxyRequestsDraftWhileMovingThenFullOnSettleAndDropsStaleResults() async throws {
        let item = try makeItem()
        let asked = LockIsolated<[(RegionRequest, Bool)]>([])
        let store = TestStore(initialState: zoomedState(item)) {
            EditorFeature()
        } withDependencies: {
            $0.engine.renderRegion = { _, _, region, draft, _ in
                asked.withValue { $0.append((region, draft)) }
                return EngineRender(image: .flat(shade: 0.5, width: 8, height: 8))
            }
        }
        store.exhaustivity = .off

        let window = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        await store.send(.viewportChanged(Viewport(visible: window, pastProxy: true, moving: true)))
        await store.receive(\.tileRendered)
        XCTAssertEqual(asked.value.last?.1, true)
        XCTAssertEqual(store.state.tile?.draft, true)

        await store.send(.viewportChanged(Viewport(visible: window, pastProxy: true, moving: false)))
        await store.receive(\.tileRendered)
        XCTAssertEqual(asked.value.last?.1, false)
        XCTAssertEqual(store.state.tile?.draft, false)
        XCTAssertEqual(store.state.tile?.request.normalized.width ?? 0, 0.2, accuracy: 0.001)

        // The same viewport reported twice asks once.
        let count = asked.value.count
        let nudged = Viewport(visible: window.offsetBy(dx: 0.1, dy: 0), pastProxy: true, moving: true)
        await store.send(.viewportChanged(nudged))
        await store.send(.viewportChanged(nudged))
        await store.finish()
        XCTAssertEqual(asked.value.count, count + 1)

        // A result for a window that is no longer wanted never lands.
        let stale = EditorFeature.RegionWant(request: RegionRequest(fullWidth: 6000, fullHeight: 4500, x: 0, y: 0, width: 10, height: 10), draft: false)
        let before = store.state.tile
        await store.send(.tileRendered(Frame(image: .flat(shade: 0.1, width: 4, height: 4)), stale))
        XCTAssertEqual(store.state.tile, before)

        // Back to fit: the tile and the wish go.
        await store.send(.viewportChanged(.fit))
        XCTAssertNil(store.state.tile)
        XCTAssertNil(store.state.wantedRegion)
    }

    func testNoRegionRenderWhileTheProxyIsEnough() async throws {
        let item = try makeItem()
        let asked = LockIsolated(0)
        let store = TestStore(initialState: zoomedState(item)) {
            EditorFeature()
        } withDependencies: {
            $0.engine.renderRegion = { _, _, _, _, _ in asked.withValue { $0 += 1 }; return EngineRender(image: .flat(shade: 0.5, width: 8, height: 8)) }
        }
        store.exhaustivity = .off
        await store.send(.viewportChanged(Viewport(visible: CGRect(x: 0, y: 0, width: 0.8, height: 0.8), pastProxy: false, moving: true)))
        await store.finish()
        XCTAssertEqual(asked.value, 0)
        XCTAssertNil(store.state.tile)
    }

    func testCompareTapLatchesAndHoldShowsOnlyWhileHeld() async throws {
        let item = try makeItem()
        let store = TestStore(initialState: EditorFeature.State(item: item)) { EditorFeature() }
        store.exhaustivity = .off
        XCTAssertFalse(store.state.showsOriginal)
        await store.send(.compareTapped)
        XCTAssertTrue(store.state.showsOriginal)
        await store.send(.compareTapped)
        XCTAssertFalse(store.state.showsOriginal)
        await store.send(.compareHoldChanged(true))
        XCTAssertTrue(store.state.showsOriginal)
        await store.send(.compareHoldChanged(false))
        XCTAssertFalse(store.state.showsOriginal)
    }

    func testFullScreenOpensAndClosesAtFitWithoutAZoomedTile() async throws {
        var initial = zoomedState(try makeItem())
        initial.viewport = Viewport(visible: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), pastProxy: true, moving: false)
        let store = TestStore(initialState: initial) { EditorFeature() }
        store.exhaustivity = .off
        await store.send(.fullScreenTapped)
        XCTAssertTrue(store.state.fullScreen)
        XCTAssertEqual(store.state.viewport, .fit)
        XCTAssertNil(store.state.tile)
        await store.send(.fullScreenClosed)
        XCTAssertFalse(store.state.fullScreen)
    }

    /// BA1: full screen has the same before/after switch, on the same state, so a latched original carries both ways.
    func testCompareWorksInFullScreenAndCarriesAcross() async throws {
        let item = try makeItem()
        let store = TestStore(initialState: EditorFeature.State(item: item)) { EditorFeature() }
        store.exhaustivity = .off
        await store.send(.compareTapped)
        await store.send(.fullScreenTapped)
        XCTAssertTrue(store.state.showsOriginal)
        await store.send(.compareTapped)
        XCTAssertFalse(store.state.showsOriginal)
        await store.send(.compareHoldChanged(true))
        XCTAssertTrue(store.state.showsOriginal)
        await store.send(.compareHoldChanged(false))
        await store.send(.compareTapped)
        await store.send(.fullScreenClosed)
        XCTAssertTrue(store.state.showsOriginal)
    }
}
