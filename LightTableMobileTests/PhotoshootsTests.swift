import ComposableArchitecture
import CoreGraphics
import XCTest
@testable import LightTableMobile

/// MOBILE-SHOOTS: the read-only Photoshoots browser over the Mac's `Photography/.MobileMirror`, from a synthetic mirror.
@MainActor
final class PhotoshootsTests: XCTestCase {
    private var mirror: URL!

    override func setUpWithError() throws {
        let photography = URL.temporaryDirectory.appending(path: "ltm-shoots-" + UUID().uuidString, directoryHint: .isDirectory)
        mirror = PhotographyFolder.mirror(in: photography)
        try write("""
        {"version":1,"generated":"2026-12-11T09:00:00Z","futureKey":{"a":1},
         "personas":[{"id":"il","name":"Intrepid Libertine"},{"id":"dinidh","name":"Dinidh O'Brien Photography"}],
         "photoshoots":[
          {"id":"lisbon-roof","name":"Lisbon Roof","persona":"il","created":"2026-11-02","kind":"studio","cover":"il/lisbon-roof/finals/a.jpg","originals":3,"finals":2,"stamp":"s1"},
          {"name":"No id, skipped","persona":"il"},
          {"id":"porto-docks","name":"Porto Docks","persona":"dinidh","created":"2026-10-20T14:00:00Z","cover":null,"originals":1,"finals":0,"stamp":"s2"}
         ]}
        """, to: "index.json")
        try write("""
        {"version":1,"id":"lisbon-roof","name":"Lisbon Roof","persona":"il","created":"2026-11-02","cover":"finals/a.jpg","extra":true,
         "originals":[{"name":"o1","file":"originals/o1.jpg","edited":true},{"name":"o2","file":"originals/o2.jpg"},{"file":"originals/o3.jpg","edited":false},{"name":"escape","file":"../../index.json"}],
         "finals":[{"name":"a","file":"finals/a.jpg"},{"name":"b","file":"finals/b.jpg"},{"name":"broken"}]}
        """, to: "il/lisbon-roof/manifest.json")
        try write("""
        {"version":1,"id":"porto-docks","name":"Porto Docks","persona":"dinidh","originals":[{"name":"p1","file":"originals/p1.jpg"}]}
        """, to: "dinidh/porto-docks/manifest.json")
        for file in ["il/lisbon-roof/originals/o1.jpg", "il/lisbon-roof/originals/o2.jpg", "il/lisbon-roof/originals/o3.jpg",
                     "il/lisbon-roof/finals/a.jpg", "il/lisbon-roof/finals/b.jpg", "dinidh/porto-docks/originals/p1.jpg"] {
            try writeImage(to: file)
        }
    }

    private func write(_ text: String, to path: String) throws {
        let url = mirror.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func writeImage(to path: String) throws {
        let context = CGContext(data: nil, width: 24, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.8, green: 0.3, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
        let url = mirror.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.9), to: url)
    }

    private func makeStore(locate: RecipeFolder.Resolution? = nil) -> TestStoreOf<PhotoshootsFeature> {
        let found = locate ?? .folder(mirror)
        return TestStore(initialState: PhotoshootsFeature.State()) { PhotoshootsFeature() } withDependencies: {
            $0.photoshootMirror.locate = { found }
            $0.photoshootMirror.remember = { _ in }
        }
    }

    func testDecodesTheMirrorTolerantly() async throws {
        let index = try await MirrorReader.index(in: mirror)
        XCTAssertEqual(index.personas.map(\.id), ["il", "dinidh"])
        XCTAssertEqual(index.photoshoots.map(\.id), ["lisbon-roof", "porto-docks"], "an entry with no id is skipped, order kept")
        XCTAssertEqual(index.photoshoots[0].finals, 2)
        XCTAssertNil(index.photoshoots[1].cover)

        let manifest = try await MirrorReader.manifest(in: mirror, for: index.photoshoots[0])
        XCTAssertEqual(manifest.originals.map(\.file), ["originals/o1.jpg", "originals/o2.jpg", "originals/o3.jpg"],
                       "a path out of the photoshoot folder is dropped")
        XCTAssertEqual(manifest.originals.map(\.edited), [true, false, false])
        XCTAssertEqual(manifest.originals[2].name, "o3.jpg", "a missing name falls back to the file name")
        XCTAssertEqual(manifest.finals.map(\.name), ["a", "b"], "an entry with no file is skipped")
    }

    func testPersonaToPhotoshootToGridToViewer() async throws {
        let store = makeStore()
        let index = try await MirrorReader.index(in: mirror)
        let lisbon = index.photoshoots[0]
        let porto = index.photoshoots[1]

        await store.send(.onAppear) { $0.isLoading = true }
        await store.receive(\.located) { $0.access = .ready(self.mirror) }
        await store.receive(\.indexLoaded.success) {
            $0.index = index
            $0.persona = "il"
            $0.isLoading = false
        }
        XCTAssertEqual(store.state.shown.map(\.id), ["lisbon-roof"])

        await store.send(.personaSelected("dinidh")) { $0.persona = "dinidh" }
        XCTAssertEqual(store.state.shown.map(\.id), ["porto-docks"])
        await store.send(.personaSelected("il")) { $0.persona = "il" }

        await store.send(.photoshootTapped(lisbon)) { $0.photoshoot = PhotoshootFeature.State(root: self.mirror, summary: lisbon) }
        XCTAssertEqual(store.state.photoshoot?.section, .finals, "finals first when there are any")

        let manifest = try await MirrorReader.manifest(in: mirror, for: lisbon)
        await store.send(.photoshoot(.presented(.onAppear))) { $0.photoshoot?.isLoading = true }
        await store.receive(\.photoshoot.presented.manifestLoaded.success) {
            $0.photoshoot?.manifest = manifest
            $0.photoshoot?.isLoading = false
        }
        XCTAssertEqual(store.state.photoshoot?.photos.map(\.name), ["a", "b"])

        await store.send(.photoshoot(.presented(.sectionChanged(.originals)))) { $0.photoshoot?.section = .originals }
        XCTAssertEqual(store.state.photoshoot?.photos.count, 3)

        await store.send(.photoshoot(.presented(.photoTapped(1)))) { $0.photoshoot?.viewer = 1 }
        await store.send(.photoshoot(.presented(.viewerIndexChanged(2)))) { $0.photoshoot?.viewer = 2 }
        await store.send(.photoshoot(.presented(.viewerIndexChanged(9))))
        let shown = try XCTUnwrap(store.state.photoshoot.flatMap { $0.url(for: $0.photos[2]) })
        XCTAssertEqual(shown, mirror.appending(path: "il/lisbon-roof/originals/o3.jpg"))
        let image = await MirrorReader.image(at: shown, maxPixels: 64)
        XCTAssertNotNil(image, "a local mirror file loads straight away")
        await store.send(.photoshoot(.presented(.viewerClosed))) { $0.photoshoot?.viewer = nil }

        await store.send(.photoshoot(.dismiss)) { $0.photoshoot = nil }
        await store.send(.photoshootTapped(porto)) { $0.photoshoot = PhotoshootFeature.State(root: self.mirror, summary: porto) }
        XCTAssertEqual(store.state.photoshoot?.section, .originals, "no finals: originals")
    }

    func testIncomingWaitsUntilTheViewerHasGone() async throws {
        let summary = try await MirrorReader.index(in: mirror).photoshoots[0]
        var shoot = PhotoshootFeature.State(root: mirror, summary: summary)
        shoot.viewer = 1
        var state = PhotoshootsFeature.State()
        state.access = .ready(mirror)
        state.photoshoot = shoot
        let store = TestStore(initialState: state) { PhotoshootsFeature() }

        await store.send(.closeViewerForIncoming) { $0.waitingForViewer = true }
        await store.receive(\.photoshoot.presented.viewerClosed) { $0.photoshoot?.viewer = nil }
        // Still waiting: the cover's dismissal has not finished yet.
        await store.send(.closeViewerForIncoming)
        await store.send(.photoshoot(.presented(.viewerDismissed))) { $0.waitingForViewer = false }
        // No viewer up: nothing to wait for.
        await store.send(.closeViewerForIncoming)
    }

    func testNoFolderAsksForTheOnePick() async {
        let store = makeStore(locate: RecipeFolder.Resolution.none)
        await store.send(.onAppear) { $0.isLoading = true }
        await store.receive(\.located) {
            $0.access = .needsFolder
            $0.isLoading = false
        }
    }

    func testMissingIndexSaysSoAndKeepsNothing() async throws {
        let empty = URL.temporaryDirectory.appending(path: "ltm-shoots-empty-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let store = makeStore(locate: .folder(empty))
        await store.send(.onAppear) { $0.isLoading = true }
        await store.receive(\.located) { $0.access = .ready(empty) }
        await store.receive(\.indexLoaded.failure) {
            $0.isLoading = false
            $0.error = MirrorError.noMirror.errorDescription
        }
    }
}
