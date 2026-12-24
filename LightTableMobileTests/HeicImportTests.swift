import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import LightTableMobile

/// MB1: a HEIC from Photos opened to edit failed with "Engine gave an unusable reply (import)". The engine is built
/// without HEIC, so it goes in as a TIFF working copy. Fixtures made with `sips -s format heic`
/// from generated gradient PNGs: `sdr8.heic` (8-bit) and `deep10.heic` (10-bit), both 400 x 300 sRGB.
final class HeicImportTests: XCTestCase {
    private func photo(named name: String = "original.heic", from fixture: String? = nil) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "Heic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let photo = folder.appending(path: name)
        if let fixture {
            let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: fixture, withExtension: "heic"), "fixture \(fixture)")
            try FileManager.default.copyItem(at: source, to: photo)
        }
        return photo
    }

    private var host: EngineHost { EngineHost(presetMirror: URL.temporaryDirectory.appending(path: "NoPresets-\(UUID().uuidString)")) }

    private func properties(_ url: URL) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// The engine fits a proxy's long edge to the asked size, so a 400 x 300 photo comes back 2048 x 1536.
    func testHeicOpensInTheEngine() async throws {
        let photo = try photo(from: "sdr8")
        let render = try await host.render(photo, EditRecipe(), .proxy(2048))
        XCTAssertEqual(render.image.width, 2048)
        XCTAssertEqual(render.image.height, 1536)
        let copy = photo.deletingLastPathComponent().appending(path: "engine.tif")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path + ".partial"))
    }

    func testTenBitHeicKeepsItsDepthAndProfile() async throws {
        let photo = try photo(from: "deep10")
        let copy = try ImageIOCodec.engineReadable(photo)
        XCTAssertEqual(copy.lastPathComponent, "engine.tif")
        let tiff = try properties(copy)
        XCTAssertEqual(tiff[kCGImagePropertyDepth] as? Int, 16)
        XCTAssertEqual(tiff[kCGImagePropertyProfileName] as? String, try properties(photo)[kCGImagePropertyProfileName] as? String)
        let render = try await host.render(photo, EditRecipe(), .proxy(2048))
        XCTAssertEqual(render.image.width, 2048)
    }

    /// An iPhone HEIC usually carries its turn as an orientation, not in the pixels: the TIFF keeps it and the engine honours it.
    func testTurnedHeicRendersUpright() async throws {
        let photo = try photo()
        guard let dest = CGImageDestinationCreateWithURL(photo as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
            throw XCTSkip("no HEIC encoder on this simulator")
        }
        CGImageDestinationAddImage(dest, .flat(shade: 0.4, width: 400, height: 300), [kCGImagePropertyOrientation: 6] as CFDictionary)
        try XCTSkipUnless(CGImageDestinationFinalize(dest), "no HEIC encoder on this simulator")
        let render = try await host.render(photo, EditRecipe(), .proxy(2048))
        XCTAssertEqual(render.image.width, 1536)
        XCTAssertEqual(render.image.height, 2048)
    }

    func testWorkingCopyIsMadeOnceAndOnlyForHeic() throws {
        let photo = try photo(from: "sdr8")
        let first = try ImageIOCodec.engineReadable(photo)
        let made = try FileManager.default.attributesOfItem(atPath: first.path)[.modificationDate] as? Date
        XCTAssertEqual(try ImageIOCodec.engineReadable(photo), first)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: first.path)[.modificationDate] as? Date, made)
        let jpeg = URL(filePath: "/nowhere/original.jpg")
        XCTAssertEqual(try ImageIOCodec.engineReadable(jpeg), jpeg)
    }

    func testBrokenHeicSaysSoInPlainWords() async throws {
        let photo = try photo()
        try Data("not a photo".utf8).write(to: photo)
        do {
            _ = try await host.render(photo, EditRecipe(), .proxy(2048))
            XCTFail("expected a failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.hasPrefix("This photo can't be opened for editing"), error.localizedDescription)
        }
    }

    /// A file the engine itself refuses: its own reason reaches the message, not "unusable reply".
    func testEngineRefusalCarriesItsReason() async throws {
        let photo = try photo(named: "original.tif")
        try Data("II*\0 not really a tiff".utf8).write(to: photo)
        do {
            _ = try await host.render(photo, EditRecipe(), .proxy(2048))
            XCTFail("expected a failure")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("unusable reply"), error.localizedDescription)
        }
    }
}
