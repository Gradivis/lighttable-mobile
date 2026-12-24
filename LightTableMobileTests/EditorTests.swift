import ComposableArchitecture
import CoreGraphics
import ImageIO
import LightTableKit
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import LightTableMobile

@MainActor
final class EditorTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-editor-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeItem(width: Int = 512, height: Int = 384) throws -> PhotoItem {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.4, green: 0.35, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let source = root.appending(path: "source.jpg")
        try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.95), to: source)
        return try PhotoLibrary(root: root.appending(path: "Library")).importFile(at: source)
    }

    // MARK: Pure pieces

    func testRecipeRoundTripAndV1StubIsEmpty() throws {
        let sidecar = root.appending(path: "edit.json")
        try Data(#"{"version":1}"#.utf8).write(to: sidecar)
        XCTAssertEqual(EditRecipe.load(from: sidecar), .empty)

        var recipe = EditRecipe.empty
        recipe.presetID = "lt.example-moody"
        recipe.values["light.exposure"] = 0.75
        try recipe.save(to: sidecar)
        XCTAssertEqual(EditRecipe.load(from: sidecar), recipe)
    }

    func testExportRequestIsFullSizeStripsSRGB8BitWithLocationRemoved() {
        let target = URL(fileURLWithPath: "/tmp/Export/Export-a.jpg")
        let jpeg = ExportRequest(format: .jpeg, target: target).params(id: 7) as NSDictionary
        XCTAssertEqual(jpeg, ["id": UInt64(7), "target": "/tmp/Export/Export-a.jpg", "format": "jpeg", "quality": 92,
                              "colorSpace": "srgb", "bitDepth": 8, "removeLocation": true, "strips": true] as NSDictionary)
        XCTAssertNil(jpeg["longEdge"], "never shrunk")
        let png = ExportRequest(format: .png, target: URL(fileURLWithPath: "/tmp/Export/Export-a.png")).params(id: 7)
        XCTAssertNil(png["quality"], "quality is JPEG only; the engine refuses nothing else for PNG")
        XCTAssertEqual(png["strips"] as? Bool, true)
        XCTAssertEqual(png["format"] as? String, "png")
    }

    func testChunkySliderMath() {
        XCTAssertEqual(ChunkySlider.snapped(0.004, range: -5...5, step: 0.01), 0)
        XCTAssertEqual(ChunkySlider.snapped(6523, range: 2000...12000, step: 50), 6500)
        XCTAssertEqual(ChunkySlider.snapped(400, range: -100...100, step: 1), 100)
        XCTAssertEqual(ChunkySlider.fraction(of: 0, in: -100...100), 0.5)
        XCTAssertTrue(ChunkySlider.reachesNeutral(from: -3, to: 2, neutral: 0), "crossing ticks")
        XCTAssertTrue(ChunkySlider.reachesNeutral(from: 3, to: 0, neutral: 0), "landing ticks")
        XCTAssertFalse(ChunkySlider.reachesNeutral(from: 0, to: 1, neutral: 0), "leaving does not")
        XCTAssertFalse(ChunkySlider.reachesNeutral(from: 3, to: 1, neutral: 0))
    }

    // MARK: Reducer with the fake engine

    func testTappingSliderValueResetsThatControlAsOneUndoStep() async throws {
        let item = try makeItem()
        let store = TestStore(initialState: EditorFeature.State(item: item)) { EditorFeature() }
        store.exhaustivity = .off
        await store.send(.sliderChanged("light.exposure", 1.0))
        await store.send(.sliderChanged("light.contrast", 20))
        await store.send(.sliderReleased)
        await store.send(.sliderReset("light.exposure"))
        XCTAssertNil(store.state.recipe.values["light.exposure"])
        XCTAssertEqual(store.state.recipe.values["light.contrast"], 20)
        XCTAssertEqual(store.state.undoStack.count, 2)
        await store.send(.sliderReset("light.exposure"))
        XCTAssertEqual(store.state.undoStack.count, 2, "resetting an untouched control is not an undo step")
        await store.finish()
    }

    func testInfoRowsListWhatTheFileHasAndNeverLocation() throws {
        let context = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        let url = root.appending(path: "exif.jpg")
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: "X100V"],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifExposureTime: 0.004,
                kCGImagePropertyExifFNumber: 2.0, kCGImagePropertyExifDateTimeOriginal: "2026:11:30 14:02:11",
            ],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 38.7, kCGImagePropertyGPSLongitude: -9.1],
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let rows = Dictionary(uniqueKeysWithValues: ImageIOCodec.infoRows(of: url).map { ($0.label, $0.value) })
        XCTAssertEqual(rows["Camera"], "FUJIFILM X100V")
        XCTAssertEqual(rows["ISO"], "400")
        XCTAssertEqual(rows["Shutter"], "1/250 s")
        XCTAssertEqual(rows["Aperture"], "f/2")
        XCTAssertEqual(rows["Dimensions"], "40 × 30 px")
        XCTAssertNotNil(rows["Captured"])
        XCTAssertNotNil(rows["File size"])
        XCTAssertNil(rows["Lens"], "missing rows are omitted")
        XCTAssertNil(rows["Focal length"])
        XCTAssertFalse(rows.keys.contains { $0.lowercased().contains("location") || $0.lowercased().contains("gps") })
        XCTAssertEqual(ImageIOCodec.infoRows(of: root.appending(path: "missing.jpg")), [])
    }

    func testPresetAmountDragIsOneUndoStepAndNeedsAPreset() async throws {
        let item = try makeItem()
        let store = TestStore(initialState: EditorFeature.State(item: item)) { EditorFeature() }
        store.exhaustivity = .off
        await store.send(.presetAmountChanged(50))
        XCTAssertEqual(store.state.recipe.presetAmount, 100, "no preset, no amount")
        await store.send(.presetTapped("p1"))
        let tapped = store.state.undoStack.count
        await store.send(.presetAmountChanged(150))
        await store.send(.presetAmountChanged(500))
        XCTAssertEqual(store.state.recipe.presetAmount, 200, "clamped to 200")
        await store.send(.presetAmountChanged(120))
        await store.send(.sliderReleased)
        XCTAssertEqual(store.state.recipe.presetAmount, 120)
        XCTAssertEqual(store.state.undoStack.count, tapped + 1, "one drag is one undo step")
        await store.send(.undoTapped)
        XCTAssertEqual(store.state.recipe.presetAmount, 100)
        XCTAssertEqual(store.state.recipe.presetID, "p1")
        await store.finish()
    }

    func testToolStripToggles() async throws {
        XCTAssertEqual(EditorFeature.Tool.allCases, [.presets, .adjust, .crop, .heal, .info])
        XCTAssertEqual(EditorFeature.Tool.allCases.map(\.title), ["Presets", "Adjust", "Crop", "Heal", "Info"])
        let item = try makeItem()
        let store = TestStore(initialState: EditorFeature.State(item: item)) { EditorFeature() }
        store.exhaustivity = .off
        XCTAssertEqual(store.state.tool, .adjust)

        await store.send(.toolTapped(.crop))
        XCTAssertEqual(store.state.tool, .crop)
        await store.send(.toolTapped(.info))
        XCTAssertEqual(store.state.tool, .info)
        await store.send(.toolTapped(.info))
        XCTAssertNil(store.state.tool, "tapping the active tool closes its panel")
        await store.send(.toolTapped(.presets))
        XCTAssertEqual(store.state.tool, .presets)
        await store.skipReceivedActions()
        await store.finish()
    }

    func testPresetTilesRenderOneAtATimeAndComeBackFromTheCache() async throws {
        let item = try makeItem()
        let file = URL(fileURLWithPath: "/dev/null")
        var state = EditorFeature.State(item: item)
        state.tool = .presets
        state.presets = [EditPreset(id: "lt.a", name: "A", group: "Fernhill", file: file),
                         EditPreset(id: "lt.b", name: "B", group: "Meadow", file: file)]
        let asked = LockIsolated<[String?]>([])
        let running = LockIsolated((now: 0, most: 0))
        let cache = ThumbnailCache()
        let store = TestStore(initialState: state) {
            EditorFeature()
        } withDependencies: {
            $0.thumbnailCache = cache
            $0.engine.thumbnail = { _, recipe, edge in
                running.withValue { $0.now += 1; $0.most = max($0.most, $0.now) }
                defer { running.withValue { $0.now -= 1 } }
                asked.withValue { $0.append(recipe.presetID) }
                XCTAssertEqual(recipe.values, [:])
                XCTAssertEqual(edge, EditorFeature.tileEdge)
                try await Task.sleep(for: .milliseconds(5))
                return .flat(shade: 0.4, width: edge, height: edge)
            }
        }
        store.exhaustivity = .off

        XCTAssertEqual(store.state.presetGroups, ["Fernhill", "Meadow"])
        await store.send(.presetGroupTapped("Meadow"))
        XCTAssertEqual(store.state.shownPresets.map(\.id), ["lt.b"])
        await store.send(.presetGroupTapped(nil))
        XCTAssertEqual(store.state.shownPresets.count, 2)

        await store.send(.presetTileAppeared(EditorFeature.originalSlot))
        await store.send(.presetTileAppeared("lt.a"))
        await store.send(.presetTileAppeared("lt.b"))
        await store.send(.presetTileDisappeared("lt.b"))
        await store.receive(\.presetTileRendered)
        await store.receive(\.presetTileRendered)
        XCTAssertEqual(asked.value, [nil, "lt.a"], "a tile scrolled away before its turn is not rendered")
        XCTAssertEqual(running.value.most, 1)
        XCTAssertEqual(Set(store.state.presetTiles.keys), [EditorFeature.originalSlot, "lt.a"])
        XCTAssertEqual(cache.count, 2)

        await store.send(.toolTapped(.presets))
        XCTAssertTrue(store.state.presetTiles.isEmpty, "closing the strip lets go of its tiles")
        await store.send(.presetTileAppeared("lt.a"))
        XCTAssertNil(store.state.presetTiles["lt.a"], "nothing renders while the strip is closed")
        await store.send(.toolTapped(.presets))
        await store.send(.presetTileAppeared("lt.a"))
        XCTAssertNotNil(store.state.presetTiles["lt.a"], "served from the cache at once")
        XCTAssertEqual(asked.value.count, 2)

        await store.send(.presetTapped("lt.a"))
        XCTAssertEqual(store.state.recipe.presetID, "lt.a")
        XCTAssertEqual(store.state.undoStack, [.empty])
        await store.skipReceivedActions()
        await store.finish()
    }

    func testThumbnailCacheIsCappedAndEmptiesOnMemoryWarning() {
        let cache = ThumbnailCache(observesMemoryWarnings: true)
        let frame = Frame(image: .flat(shade: 0.5, width: 4, height: 4))
        for n in 0..<(ThumbnailCache.limit + 5) {
            var recipe = EditRecipe.empty
            recipe.presetID = "p\(n)"
            cache.insert(frame, for: .init(photo: UUID(), recipe: recipe))
        }
        XCTAssertEqual(cache.count, ThumbnailCache.limit)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(cache.count, 0)
    }

    func testSliderDragUsesDraftThenProxyAndUndoRedoRestoresRecipe() async throws {
        let item = try makeItem()
        let qualities = LockIsolated<[EngineClient.Quality]>([])
        let store = TestStore(initialState: EditorFeature.State(item: item)) {
            EditorFeature()
        } withDependencies: {
            $0.engine.render = { _, recipe, quality, _ in
                qualities.withValue { $0.append(quality) }
                return try await EngineClient.testValue.render(item.originalURL, recipe, quality, false)
            }
        }
        store.exhaustivity = .off

        await store.send(.task)
        await store.receive(\.prepared)
        await store.receive(\.rendered)
        XCTAssertEqual(qualities.value.last, .proxy(2048))

        await store.send(.sliderChanged("light.exposure", 0.5))
        await store.send(.sliderChanged("light.exposure", 1.0))
        await store.send(.sliderReleased)
        await store.receive(\.rendered)
        XCTAssertEqual(qualities.value.last, .proxy(2048))
        XCTAssertTrue(qualities.value.contains(.draft(1024)))
        XCTAssertEqual(store.state.undoStack, [.empty], "one drag is one undo step")
        XCTAssertEqual(EditRecipe.load(from: item.sidecarURL).values["light.exposure"], 1.0)

        await store.send(.undoTapped)
        XCTAssertEqual(store.state.recipe, .empty)
        XCTAssertEqual(EditRecipe.load(from: item.sidecarURL), .empty)
        await store.send(.redoTapped)
        XCTAssertEqual(store.state.recipe.values["light.exposure"], 1.0)
        await store.finish()
    }

    func testExportIsFullSizeThroughTheEngineEvenWithLittleMemory() async throws {
        let item = try makeItem(width: 6000, height: 4000)
        let seen = LockIsolated<[ExportRequest]>([])
        let renders = LockIsolated(0)
        let store = TestStore(initialState: EditorFeature.State(item: item)) {
            EditorFeature()
        } withDependencies: {
            // Under the old 1.5 GB guard, which shrank this 6000 px photo to 4096 px.
            $0.engine.availableMemory = { 1_000_000_000 }
            $0.engine.render = { _, recipe, quality, noCrop in
                if case .full = quality { renders.withValue { $0 += 1 } }
                return try await EngineClient.testValue.render(item.originalURL, recipe, quality, noCrop)
            }
            $0.engine.export = { original, recipe, request in
                seen.withValue { $0.append(request) }
                return try await EngineClient.testValue.export(original, recipe, request)
            }
        }
        store.exhaustivity = .off

        await store.send(.exportTapped)
        await store.receive(\.exported)
        let request = try XCTUnwrap(seen.value.first)
        XCTAssertEqual(seen.value.count, 1)
        XCTAssertEqual(request.format, .jpeg)
        XCTAssertNil(request.params(id: 1)["longEdge"])
        XCTAssertEqual(request.params(id: 1)["strips"] as? Bool, true)
        XCTAssertEqual(renders.value, 0, "no Swift-side full-size render")
        XCTAssertEqual(store.state.exportedURL, request.target)
    }

    // MARK: Real engine (simulator, CPU path)

    func testEngineRendersPresetAndExposureAndFullSizeExport() async throws {
        let item = try makeItem()
        let engine = EngineClient.liveValue

        let base = try await engine.render(item.originalURL, .empty, .proxy(256), false)
        XCTAssertLessThanOrEqual(max(base.image.width, base.image.height), 256)
        XCTAssertNotNil(base.controls["light.exposure"])

        var brighter = EditRecipe.empty
        brighter.values["light.exposure"] = 2
        let lit = try await engine.render(item.originalURL, brighter, .proxy(256), false)
        XCTAssertGreaterThan(Self.meanRed(lit.image), Self.meanRed(base.image))

        var moody = EditRecipe.empty
        moody.presetID = "lt.example-moody"
        let styled = try await engine.render(item.originalURL, moody, .proxy(256), false)
        XCTAssertNotEqual(Self.meanRed(styled.image), Self.meanRed(base.image))

        let tile = try await engine.thumbnail(item.originalURL, moody, EditorFeature.tileEdge)
        XCTAssertEqual(max(tile.width, tile.height), EditorFeature.tileEdge)

        let full = try await engine.render(item.originalURL, brighter, .full(maxEdge: nil), false)
        XCTAssertEqual(full.image.width, 512)
        XCTAssertEqual(full.image.height, 384)
        let out = root.appending(path: "out.png")
        try ImageIOCodec.write(full.image, as: .png, to: out)
        XCTAssertEqual(ImageIOCodec.longEdge(of: out), 512)
    }

    func testEngineExportsPast8MpxInStripsAtFullSizeWithSRGB() async throws {
        let item = try makeItem(width: 4000, height: 2400)
        var recipe = EditRecipe.empty
        recipe.values["light.highlights"] = -60
        recipe.values["light.shadows"] = 50
        for format in [ExportRequest.Format.jpeg, .png] {
            let target = root.appending(path: "strips.\(format.fileExtension)")
            let file = try await EngineClient.liveValue.export(item.originalURL, recipe, ExportRequest(format: format, target: target))
            XCTAssertEqual(file.url, target)
            XCTAssertEqual([file.width, file.height], [4000, 2400])
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(target as CFURL, nil))
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 4000)
            XCTAssertEqual(props[kCGImagePropertyDepth] as? Int, 8)
            XCTAssertTrue((props[kCGImagePropertyProfileName] as? String ?? "").contains("sRGB"), "\(props)")
            XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        }
    }

    private static func meanRed(_ image: CGImage) -> Double {
        guard let data = image.dataProvider?.data as Data? else { return 0 }
        let bytesPerRow = image.bytesPerRow
        var total = 0.0
        for y in 0..<image.height { for x in 0..<image.width { total += Double(data[y * bytesPerRow + x * 4]) } }
        return total / Double(image.width * image.height)
    }

    // MARK: PN1 names without the family in front

    private func preset(_ name: String, _ group: String) -> EditPreset {
        EditPreset(id: name, name: name, group: group, file: URL(fileURLWithPath: "/presets/m.lcpreset"))
    }

    func testAStripNameDropsItsFamilyInFront() {
        XCTAssertEqual(preset("Meadow - Blue Dusk", "Meadow").shownName, "Blue Dusk")
        XCTAssertEqual(preset("Fernhill - Mea (Cooler Film)", "Fernhill").shownName, "Mea (Cooler Film)")
        XCTAssertEqual(preset("meadow: Cool", "Meadow").shownName, "Cool")
        XCTAssertEqual(preset("Meadow – Deep", "Meadow").shownName, "Deep")
        XCTAssertEqual(preset("Meadow-Matte", "Meadow").shownName, "Matte")
    }

    func testAStripNameWithoutItsFamilyInFrontStaysWhole() {
        XCTAssertEqual(preset("Adobe Monochrome", "Profiles").shownName, "Adobe Monochrome")
        XCTAssertEqual(preset("Meadowville - Dusk", "Meadow").shownName, "Meadowville - Dusk")
        XCTAssertEqual(preset("Meadow Cool", "Meadow").shownName, "Meadow Cool")
        XCTAssertEqual(preset("Meadow - ", "Meadow").shownName, "Meadow - ")
        XCTAssertEqual(preset("Warm", "").shownName, "Warm")
        XCTAssertEqual(preset("Meadow - Cool", "Meadow").name, "Meadow - Cool", "the stored name is untouched")
    }
}
