import CollageKit
import CoreGraphics
import Foundation
import ImageIO
import XCTest

final class CollageRecipeTests: XCTestCase {
    typealias RGB = (r: UInt8, g: UInt8, b: UInt8)
    let red: RGB = (255, 0, 0), blue: RGB = (0, 0, 255), green: RGB = (0, 255, 0)
    let black: RGB = (0, 0, 0)

    // MARK: Layouts

    func testCatalogueHasEveryFamilyInEveryOrientation() {
        let families = ["diptych": 2, "triptych": 3, "grid4": 4, "grid6": 6, "grid9": 9, "grid12": 12]
        XCTAssertEqual(CollageLayout.all.count, 18)
        XCTAssertEqual(Set(CollageLayout.all.map(\.id)).count, 18)
        for (family, count) in families {
            for orientation in CollageLayout.Orientation.allCases {
                let layout = CollageLayout.named("\(family)-\(orientation.rawValue)")
                XCTAssertEqual(layout?.cells.count, count, "\(family)-\(orientation)")
                XCTAssertEqual(layout?.orientation, orientation)
            }
        }
    }

    func testLayoutFractionsTileTheUnitSquareWithoutOverlap() {
        for layout in CollageLayout.all {
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            XCTAssertTrue(layout.cells.allSatisfy { unit.contains($0) }, layout.id)
            XCTAssertEqual(layout.cells.map { $0.width * $0.height }.reduce(0, +), 1, accuracy: 1e-9, layout.id)
            assertNoOverlap(layout.cells, layout.id)
        }
    }

    func testOrientationShapesTheGrid() {
        XCTAssertEqual(CollageLayout.named("diptych-portrait")?.cells[1], CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
        XCTAssertEqual(CollageLayout.named("diptych-landscape")?.cells[1], CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        XCTAssertEqual(CollageLayout.named("grid6-portrait")?.cells[1].width, 0.5)
        XCTAssertEqual(CollageLayout.named("grid6-landscape")?.cells[1].width ?? 0, 1.0 / 3, accuracy: 1e-12)
        XCTAssertEqual(CollageLayout.named("grid12-square")?.defaultAspect, .square)
    }

    // MARK: Canvas

    func testPixelSizeComesFromTheLongEdge() {
        let cases: [(CollageAspect, Int, [Int])] = [
            (.portrait4x5, 3000, [2400, 3000]), (.square, 2048, [2048, 2048]), (.story9x16, 1920, [1080, 1920]),
            (.wide16x9, 1920, [1920, 1080]), (.landscape3x2, 3000, [3000, 2000]), (.portrait2x3, 3000, [2000, 3000]),
            (CollageAspect(width: 2000, height: 1300), 2000, [2000, 1300]),
        ]
        for (aspect, longEdge, size) in cases {
            let pixels = CollageCanvas(aspect: aspect, longEdge: longEdge).pixelSize
            XCTAssertEqual([pixels.width, pixels.height], size, "\(aspect)")
        }
        XCTAssertEqual(CollageAspect.presets, [.portrait4x5, .square, .story9x16, .wide16x9, .landscape3x2, .portrait2x3])
    }

    // MARK: Geometry

    func testBorderAndGutterArePercentOfWidthAndExact() {
        var recipe = CollageRecipe(layout: CollageLayout.named("grid4-portrait")!,
                                   canvas: CollageCanvas(aspect: .story9x16, longEdge: 1920))
        recipe.borderPercent = 1
        recipe.gutterPercent = 2
        let rects = recipe.cellRects
        XCTAssertEqual(rects[0], CGRect(x: 11, y: 11, width: (1080 - 22 - 22) / 2, height: (1920 - 22 - 22) / 2))
        XCTAssertEqual(rects[1].minX - rects[0].maxX, 22)
        XCTAssertEqual(rects[2].minY - rects[0].maxY, 22)
        XCTAssertEqual(rects[3].maxX, 1080 - 11)
        XCTAssertEqual(rects[3].maxY, 1920 - 11)
    }

    func testEveryLayoutOnEveryCanvasStaysInsideTheMarginWithEqualGutters() {
        for layout in CollageLayout.all {
            for aspect in CollageAspect.presets {
                var recipe = CollageRecipe(layout: layout, canvas: CollageCanvas(aspect: aspect, longEdge: 2000))
                recipe.borderPercent = 3
                recipe.gutterPercent = 1.5
                let size = recipe.canvas.pixelSize
                let border = (Double(size.width) * 0.03).rounded(), gutter = (Double(size.width) * 0.015).rounded()
                let rects = recipe.cellRects
                let tag = "\(layout.id) on \(aspect)"
                assertNoOverlap(rects, tag)
                XCTAssertEqual(rects.map(\.minX).min()!, border, accuracy: 1e-9, tag)
                XCTAssertEqual(rects.map(\.minY).min()!, border, accuracy: 1e-9, tag)
                XCTAssertEqual(rects.map(\.maxX).max()!, Double(size.width) - border, accuracy: 1e-9, tag)
                XCTAssertEqual(rects.map(\.maxY).max()!, Double(size.height) - border, accuracy: 1e-9, tag)
                for a in rects {
                    XCTAssertEqual(a.width, rects[0].width, accuracy: 1e-9, tag)
                    XCTAssertEqual(a.height, rects[0].height, accuracy: 1e-9, tag)
                    if let right = rects.filter({ $0.minX > a.maxX && abs($0.minY - a.minY) < 1e-9 }).map(\.minX).min() {
                        XCTAssertEqual(right - a.maxX, gutter, accuracy: 1e-9, tag)
                    }
                }
            }
        }
    }

    // MARK: Cells

    func testPanAndZoomAreClampedSoTheCellIsAlwaysFilled() {
        let cell = CollageCell(source: "a", offset: CGPoint(x: 3, y: -2), zoom: 0.4).clamped
        XCTAssertEqual(cell.offset, CGPoint(x: 1, y: -1))
        XCTAssertEqual(cell.zoom, 1)
        XCTAssertEqual(CollageCell(zoom: 50).clamped.zoom, CollageCell.maxZoom)
    }

    func testZoomAndPanShowPartOfThePhoto() throws {
        let split = halves(red, green, width: 100, height: 100)
        var recipe = CollageRecipe(layout: CollageLayout.named("diptych-landscape")!,
                                   canvas: CollageCanvas(aspect: .landscape3x2, longEdge: 600))
        recipe.borderPercent = 0
        recipe.gutterPercent = 0
        recipe.cells[0] = CollageCell(source: "s")
        let plain = try XCTUnwrap(recipe.render([split, nil]))
        assertPixel(plain, 10, 200, red)
        assertPixel(plain, 290, 200, green)
        recipe.cells[0] = CollageCell(source: "s", offset: CGPoint(x: -1, y: 0), zoom: 2)
        let zoomed = try XCTUnwrap(recipe.render([split, nil]))
        assertPixel(zoomed, 10, 200, red)
        assertPixel(zoomed, 290, 200, red)
        recipe.cells[0] = CollageCell(source: "s", offset: CGPoint(x: 9, y: 0), zoom: 0.1)
        let clamped = try XCTUnwrap(recipe.render([split, nil]))
        assertPixel(clamped, 1, 1, red)
        assertPixel(clamped, 298, 398, green)
    }

    func testSwapMovesPhotoAndItsPan() {
        var recipe = CollageRecipe(layout: CollageLayout.named("triptych-landscape")!)
        recipe.cells[0] = CollageCell(source: "a", offset: CGPoint(x: 0.5, y: 0), zoom: 2)
        recipe.cells[2] = CollageCell(source: "c")
        recipe.swapCells(0, 2)
        XCTAssertEqual(recipe.cells[0], CollageCell(source: "c"))
        XCTAssertEqual(recipe.cells[2], CollageCell(source: "a", offset: CGPoint(x: 0.5, y: 0), zoom: 2))
        recipe.swapCells(0, 7)
        XCTAssertEqual(recipe.cells[0].source, "c")
    }

    // MARK: Recipe

    func testDefaults() {
        let recipe = CollageRecipe(layout: CollageLayout.named("grid9-square")!)
        XCTAssertEqual(recipe.layoutID, "grid9-square")
        XCTAssertEqual(recipe.canvas, CollageCanvas(aspect: .square, longEdge: CollageCanvas.defaultLongEdge))
        XCTAssertEqual(recipe.borderPercent, 1)
        XCTAssertEqual(recipe.gutterPercent, 1)
        XCTAssertEqual(recipe.background, .black)
        XCTAssertEqual(recipe.colorSpace, .sRGB)
        XCTAssertEqual(recipe.cells, Array(repeating: CollageCell(), count: 9))
    }

    func testCodableRoundTrip() throws {
        var recipe = CollageRecipe(layout: CollageLayout.named("grid6-portrait")!,
                                   canvas: CollageCanvas(aspect: CollageAspect(width: 7, height: 5), longEdge: 4200))
        recipe.background = CollageColor(red: 0.2, green: 0.4, blue: 0.6)
        recipe.borderPercent = 2.5
        recipe.gutterPercent = 0.5
        recipe.colorSpace = .displayP3
        recipe.cells[3] = CollageCell(source: "Shoot/Finals/x.jpg", offset: CGPoint(x: -0.25, y: 1), zoom: 1.75)
        let data = try JSONEncoder().encode(recipe)
        XCTAssertEqual(try JSONDecoder().decode(CollageRecipe.self, from: data), recipe)
    }

    // MARK: Rendering

    func testGridRendersEachPhotoInItsCellAndLeavesEmptyCellsBackground() throws {
        var recipe = CollageRecipe(layout: CollageLayout.named("grid4-square")!,
                                   canvas: CollageCanvas(aspect: .square, longEdge: 400))
        recipe.background = CollageColor(red: 0, green: 0, blue: 0)
        let image = try XCTUnwrap(recipe.render([solid(red), solid(green), solid(blue), nil]))
        XCTAssertEqual([image.width, image.height], [400, 400])
        assertPixel(image, 100, 100, red)
        assertPixel(image, 300, 100, green)
        assertPixel(image, 100, 300, blue)
        assertPixel(image, 300, 300, black)
        assertPixel(image, 200, 100, black)
        assertPixel(image, 1, 1, black)
    }

    func testDisplayP3JPEGEmbedsTheProfileWithoutGPS() throws {
        var recipe = CollageRecipe(layout: CollageLayout.named("diptych-square")!,
                                   canvas: CollageCanvas(aspect: .square, longEdge: 300))
        recipe.colorSpace = .displayP3
        let image = try XCTUnwrap(recipe.render([solid(red), solid(blue)]))
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.displayP3)
        let url = FileManager.default.temporaryDirectory.appending(path: "collage-p3-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try Collage.writeJPEG(image, to: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertTrue((props[kCGImagePropertyProfileName] as? String ?? "").contains("P3"), "\(props)")
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        XCTAssertNil(props[kCGImagePropertyExifDictionary].flatMap { ($0 as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] })
    }

    func testTwoCellCollageIsTheDiptychRecipe() {
        let collage = Collage(layout: .stacked, canvas: .story, background: .white, border: true, offsets: [CGPoint(x: 0.5, y: 0), .zero])
        let recipe = collage.recipe
        XCTAssertEqual(recipe.layoutID, "diptych-portrait")
        XCTAssertEqual(recipe.canvas.pixelSize.width, 1080)
        XCTAssertEqual(recipe.canvas.pixelSize.height, 1920)
        XCTAssertEqual(recipe.background, .white)
        XCTAssertEqual(recipe.cellRects, collage.cells)
        XCTAssertEqual(recipe.cells[0].offset, CGPoint(x: 0.5, y: 0))
        XCTAssertEqual(Collage(layout: .sideBySide).recipe.layoutID, "diptych-landscape")
    }

    // MARK: Fixtures

    private func assertNoOverlap(_ rects: [CGRect], _ tag: String, file: StaticString = #filePath, line: UInt = #line) {
        for (i, a) in rects.enumerated() {
            for b in rects[(i + 1)...] {
                let overlap = a.intersection(b)
                XCTAssertTrue(overlap.isNull || overlap.width * overlap.height < 1e-12, "\(tag): \(a) overlaps \(b)", file: file, line: line)
            }
        }
    }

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

    /// x, y from the top-left, read back in sRGB.
    private func assertPixel(_ image: CGImage, _ x: Int, _ y: Int, _ expected: RGB, tolerance: Int = 2,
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
