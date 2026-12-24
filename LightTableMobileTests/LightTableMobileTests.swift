import DesignKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import LightTableMobile

final class LightTableMobileTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeJPEG(width: Int = 64, height: Int = 48) throws -> URL {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = root.appending(path: "source.jpg")
        try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.9), to: url)
        return url
    }

    func testImportCopiesIntoSandboxWithSidecar() throws {
        let library = PhotoLibrary(root: root.appending(path: "Library"))
        let source = try makeJPEG()
        let item = try library.importFile(at: source)

        XCTAssertTrue(FileManager.default.fileExists(atPath: item.originalURL.path))
        XCTAssertNotEqual(item.originalURL, source)
        XCTAssertTrue(item.originalURL.path.hasPrefix(library.root.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.sidecarURL.path))
        XCTAssertEqual(item.sidecarURL.deletingLastPathComponent(), item.originalURL.deletingLastPathComponent())
        XCTAssertEqual(library.items().map(\.id), [item.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the source is copied, never moved")
    }

    func testImportRejectsNonImageAndLeavesNothingBehind() throws {
        let library = PhotoLibrary(root: root.appending(path: "Library"))
        XCTAssertThrowsError(try library.importData(Data("not an image".utf8), fileExtension: "jpg"))
        XCTAssertTrue(library.items().isEmpty)
    }

    func testExportRoundTripJPEGAndPNG() throws {
        let source = try makeJPEG(width: 64, height: 48)
        for (format, type) in [(ImageIOCodec.ExportFormat.jpeg(quality: 0.9), UTType.jpeg), (.png, .png)] {
            let out = root.appending(path: "out." + format.fileExtension)
            try ImageIOCodec.export(source, as: format, to: out)
            let src = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(src) as String?, type.identifier)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
            XCTAssertEqual(image.width, 64)
            XCTAssertEqual(image.height, 48)
        }
    }

    func testDesignTokensPublicAPI() {
        XCTAssertEqual(Theme.Radius.card, 18)
        XCTAssertEqual(Theme.Space.m, 16)
        XCTAssertEqual(Theme.Grey.g0.white, 0.04)
        XCTAssertEqual(GlassRendering.resolve(reduceTransparency: true, nativeGlass: true), .opaque)
        XCTAssertEqual(BackdropChoice(stored: "preset:dusk"), .preset(.dusk))
    }

    func testAppearanceDefaultsAreTheOriginalLook() {
        XCTAssertEqual(AccentChoice(stored: "nonsense"), .rgb)
        XCTAssertEqual(AccentChoice.rgb.left, ChromaticEdge.magenta)
        XCTAssertEqual(AccentChoice.rgb.right, ChromaticEdge.cyan)
        XCTAssertEqual(Appearance.smoke(step: 0), Theme.Glass.tint)
        XCTAssertEqual(Appearance.opaqueFill(step: 0), Theme.Glass.opaqueFill)
        XCTAssertLessThan(Appearance.smoke(step: 2), Appearance.smoke(step: 1))
        XCTAssertEqual(Appearance.smoke(step: 9), Appearance.smoke(step: 2), "steps clamp")
    }
}
