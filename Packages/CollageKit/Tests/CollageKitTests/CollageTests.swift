import CollageKit
import CoreGraphics
import Foundation
import ImageIO
import XCTest

final class CollageTests: XCTestCase {
    typealias RGB = (r: UInt8, g: UInt8, b: UInt8)
    let red: RGB = (255, 0, 0), blue: RGB = (0, 0, 255), green: RGB = (0, 255, 0)
    let black: RGB = (0, 0, 0), white: RGB = (255, 255, 255)

    func testCanvasSizes() throws {
        for (canvas, size) in [(Collage.Canvas.portrait, [1080, 1350]), (.square, [1080, 1080]), (.story, [1080, 1920])] {
            let image = try XCTUnwrap(Collage(canvas: canvas).render([solid(red), solid(blue)]))
            XCTAssertEqual([image.width, image.height], size)
        }
    }

    func testSideBySidePlacesFirstLeftSecondRight() throws {
        let image = try XCTUnwrap(Collage(layout: .sideBySide).render([solid(red), solid(blue)]))
        assertPixel(image, 270, 675, red)
        assertPixel(image, 810, 675, blue)
        assertPixel(image, 1, 1, red)
        assertPixel(image, 1078, 1348, blue)
    }

    func testStackedPlacesFirstTopSecondBottom() throws {
        let image = try XCTUnwrap(Collage(layout: .stacked).render([solid(red), solid(blue)]))
        assertPixel(image, 540, 300, red)
        assertPixel(image, 540, 1050, blue)
    }

    func testBorderOffLeavesNoBackground() throws {
        let image = try XCTUnwrap(Collage(background: .white).render([solid(red), solid(blue)]))
        assertPixel(image, 0, 0, red)
        assertPixel(image, 538, 675, red)
        assertPixel(image, 541, 675, blue)
    }

    func testBorderIsOnePercentInBackgroundColour() throws {
        for (background, colour) in [(Collage.Background.black, black), (.white, white)] {
            let collage = Collage(layout: .sideBySide, background: background, border: true)
            XCTAssertEqual(collage.cells[0], CGRect(x: 11, y: 11, width: 523.5, height: 1328))
            let image = try XCTUnwrap(collage.render([solid(red), solid(blue)]))
            assertPixel(image, 5, 675, colour)
            assertPixel(image, 540, 675, colour)
            assertPixel(image, 1074, 675, colour)
            assertPixel(image, 300, 5, colour)
            assertPixel(image, 300, 1344, colour)
            assertPixel(image, 13, 675, red)
            assertPixel(image, 1066, 675, blue)
        }
        let stacked = try XCTUnwrap(Collage(layout: .stacked, background: .white, border: true).render([solid(red), solid(blue)]))
        assertPixel(stacked, 540, 675, white)
        assertPixel(stacked, 540, 300, red)
    }

    func testPanOffsetMovesPhotoInsideItsCell() throws {
        // Wide photo (left half red, right half green) in a tall cell: most of it overflows sideways.
        let split = halves(red, green, width: 200, height: 100)
        let left = try XCTUnwrap(Collage(offsets: [CGPoint(x: -1, y: 0), .zero]).render([split, solid(blue)]))
        assertPixel(left, 270, 675, red)
        assertPixel(left, 530, 675, red)
        let right = try XCTUnwrap(Collage(offsets: [CGPoint(x: 1, y: 0), .zero]).render([split, solid(blue)]))
        assertPixel(right, 10, 675, green)
        assertPixel(right, 270, 675, green)
        assertPixel(right, 810, 675, blue)
    }

    func testJPEGIsSRGBWithoutGPS() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "collage-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try XCTUnwrap(Collage(canvas: .square, border: true).render([solid(red), solid(blue)]))
        try Collage.writeJPEG(image, to: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 1080)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 1080)
        XCTAssertTrue((props[kCGImagePropertyProfileName] as? String ?? "").contains("sRGB"), "\(props)")
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        assertPixel(decoded, 270, 540, red, tolerance: 6)
        assertPixel(decoded, 4, 540, black, tolerance: 6)
    }

    // MARK: Fixtures

    private func solid(_ colour: RGB) -> CGImage { halves(colour, colour, width: 64, height: 48) }

    private func halves(_ left: RGB, _ right: RGB, width: Int, height: Int) -> CGImage {
        let context = Self.context(width: width, height: height)
        for (colour, x) in [(left, 0), (right, width / 2)] {
            context.setFillColor(red: CGFloat(colour.r) / 255, green: CGFloat(colour.g) / 255, blue: CGFloat(colour.b) / 255, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: width / 2, height: height))
        }
        return context.makeImage()!
    }

    private static func context(width: Int, height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    }

    /// x, y from the top-left.
    private func assertPixel(_ image: CGImage, _ x: Int, _ y: Int, _ expected: RGB, tolerance: Int = 1,
                             file: StaticString = #filePath, line: UInt = #line) {
        let context = Self.context(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let i = y * context.bytesPerRow + x * 4
        let got = (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
        let ok = abs(got.0 - Int(expected.r)) <= tolerance && abs(got.1 - Int(expected.g)) <= tolerance && abs(got.2 - Int(expected.b)) <= tolerance
        XCTAssertTrue(ok, "pixel (\(x), \(y)) is \(got), expected \(expected)", file: file, line: line)
    }
}
