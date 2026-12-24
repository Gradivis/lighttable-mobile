import ComposableArchitecture
import CoreGraphics
import LightTableKit
import XCTest
@testable import LightTableMobile

/// ADJ1: the Adjust list in Lightroom's Basic panel order, with the new sliders checked against the pinned engine.
@MainActor
final class AdjustSliderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-adjust-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Key, range and default from the pinned engine's control table (lightcraft 84fad67, `develop/src/controls.rs`).
    private static let newControls: [(id: String, range: ClosedRange<Double>, fallback: Double, sample: Double)] = [
        ("wb.tint", -150...150, 0, 40),
        ("light.whites", -100...100, 0, 60),
        ("light.blacks", -100...100, 0, -60),
        ("effects.texture", -100...100, 0, 80),
        ("effects.clarity", -100...100, 0, 80),
        ("effects.dehaze", -100...100, 0, 60),
        ("vignette.amount", -100...100, 0, -80),
    ]

    func testAdjustListIsLightroomBasicOrderWithWhiteBalanceUnderSaturationThenVignette() {
        XCTAssertEqual(AdjustControl.core.map(\.id), [
            "light.exposure", "light.contrast", "light.highlights", "light.shadows",
            "light.whites", "light.blacks", "effects.texture", "effects.clarity", "effects.dehaze",
            "color.vibrance", "color.saturation", "wb.temp", "wb.tint",
        ])
        XCTAssertEqual(AdjustControl.effects.map(\.id), ["vignette.amount"])
        XCTAssertEqual(AdjustControl.all.map(\.id), AdjustControl.core.map(\.id) + ["vignette.amount"])
    }

    func testNewSlidersUseThePinnedEngineKeyRangeAndDefault() throws {
        for expected in Self.newControls {
            let control = try XCTUnwrap(AdjustControl.all.first { $0.id == expected.id }, expected.id)
            XCTAssertEqual(control.range, expected.range, expected.id)
            XCTAssertEqual(control.fallback, expected.fallback, expected.id)
            XCTAssertEqual(control.step, 1, expected.id)
        }
    }

    func testEachNewSliderWritesItsKeyIsOneUndoStepAndRoundTripsThroughTheSidecar() async throws {
        let source = root.appending(path: "source.jpg")
        _ = try ImageIOCodec.write(Self.pattern(), as: .jpeg(quality: 0.95), to: source)
        let item = try PhotoLibrary(root: root.appending(path: "Library")).importFile(at: source)
        let store = TestStore(initialState: EditorFeature.State(item: item)) { EditorFeature() }
        store.exhaustivity = .off
        for control in Self.newControls {
            await store.send(.sliderChanged(control.id, control.sample))
            await store.send(.sliderReleased)
        }
        await store.finish()
        for control in Self.newControls {
            XCTAssertEqual(store.state.recipe.values[control.id], control.sample, control.id)
            XCTAssertEqual(store.state.value(of: try XCTUnwrap(AdjustControl.all.first { $0.id == control.id })), control.sample)
        }
        XCTAssertEqual(store.state.undoStack.count, Self.newControls.count)
        XCTAssertEqual(EditRecipe.load(from: item.sidecarURL), store.state.recipe)

        await store.send(.undoTapped)
        XCTAssertNil(store.state.recipe.values["vignette.amount"], "undo takes back the last slider only")
        XCTAssertEqual(store.state.recipe.values["effects.dehaze"], 60)
        await store.finish()
    }

    /// The real engine: every slider's key is one it reads back, defaults leave the picture alone, and each new
    /// slider away from its default changes it.
    func testRealEngineKnowsEveryKeyDefaultsAreANoOpAndEachNewSliderRenders() async throws {
        let photo = root.appending(path: "Photo/original.jpg")
        try FileManager.default.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try ImageIOCodec.write(Self.pattern(), as: .jpeg(quality: 0.95), to: photo)
        let host = EngineHost(presetMirror: root.appending(path: "NoPresets"))

        let plain = try await host.render(photo, .empty, .full(maxEdge: nil))
        for control in AdjustControl.all {
            XCTAssertNotNil(plain.controls[control.id], "the pinned engine has no \(control.id)")
        }
        for control in Self.newControls {
            XCTAssertEqual(plain.controls[control.id], control.fallback, "\(control.id) starts at its default")
        }

        var defaults = EditRecipe.empty
        for control in Self.newControls { defaults.values[control.id] = control.fallback }
        let atDefaults = try await host.render(photo, defaults, .full(maxEdge: nil))
        XCTAssertEqual(Self.pixels(atDefaults.image), Self.pixels(plain.image), "defaults leave the render unchanged")

        for control in Self.newControls {
            var moved = defaults
            moved.values[control.id] = control.sample
            let render = try await host.render(photo, moved, .full(maxEdge: nil))
            XCTAssertEqual(render.controls[control.id], control.sample, control.id)
            let difference = zip(Self.pixels(render.image), Self.pixels(plain.image)).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertGreaterThan(difference, 2, "\(control.id) at \(control.sample) changes the render")
        }
    }

    /// A left-to-right ramp with a checkerboard and a colour cast: tones for whites/blacks, edges for texture and
    /// clarity, corners for the vignette.
    private static func pattern(width: Int = 400, height: Int = 300) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in 0..<width {
            let t = CGFloat(x) / CGFloat(width - 1)
            context.setFillColor(red: 0.05 + 0.9 * t, green: 0.05 + 0.85 * t, blue: 0.1 + 0.8 * t, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.25)
        for y in stride(from: 0, to: height, by: 16) {
            for x in stride(from: (y / 16) % 2 * 8, to: width, by: 16) { context.fill(CGRect(x: x, y: y, width: 8, height: 8)) }
        }
        return context.makeImage()!
    }

    private static func pixels(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
