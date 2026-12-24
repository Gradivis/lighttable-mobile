import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
@testable import PhotoSense
import XCTest

/// LB6. Synthetic JPEGs with auxiliary data written here, and the two PUBLIC Openize Portrait HEICs LB-BENCH left in
/// the samples folder (no stated licence for the photos, so never in the repo; those tests skip without them).
final class RecordedAuxTests: XCTestCase {
    private static let bench = (ProcessInfo.processInfo.environment["LT_SAMPLES"] ?? FileManager.default.homeDirectoryForCurrentUser.path + "/LightTable-samples") + "/lb-bench/inputs"
    private static let portrait = URL(fileURLWithPath: bench + "/heic-portrait/iphone_portrait_photo.heic")
    private static let ios18 = URL(fileURLWithPath: bench + "/heic-ios18/iphone_iOS18_tmap+MatteMaps.heic")
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "PhotoSenseLB6-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    private struct Aux {
        let type: CFString
        let width: Int
        let height: Int
        let format: OSType
        let data: Data
    }

    /// A `width` x `height` JPEG stored with `orientation`, carrying `aux`.
    private func jpeg(width: Int = 60, height: Int = 40, orientation: Int = 1, _ aux: [Aux]) throws -> URL {
        let url = folder.appending(path: "\(UUID().uuidString).jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        for plane in aux {
            let bytesPerRow = plane.data.count / plane.height
            let info: [CFString: Any] = [
                kCGImageAuxiliaryDataInfoData: plane.data,
                kCGImageAuxiliaryDataInfoDataDescription: ["Width": plane.width, "Height": plane.height, "BytesPerRow": bytesPerRow,
                                                           "PixelFormat": plane.format],
            ]
            CGImageDestinationAddAuxiliaryDataInfo(destination, plane.type, info as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    /// Floats over `width` x `height`, the left half `left`, the right half `right`.
    private func halves(width: Int, height: Int, left: Float, right: Float) -> Data {
        let values = (0 ..< width * height).map { $0 % width < width / 2 ? left : right }
        return values.withUnsafeBytes { Data($0) }
    }

    private func mean(_ map: DepthMap, rows: Range<Double>) -> Double {
        let y0 = Int(rows.lowerBound * Double(map.height)), y1 = Int(rows.upperBound * Double(map.height))
        let slice = map.bytes[(y0 * map.width) ..< (y1 * map.width)]
        return Double(slice.reduce(0) { $0 + Int($1) }) / Double(slice.count)
    }

    private func grey(_ image: CGImage, side: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: side * side)
        out.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return out
    }

    // MARK: Synthetic

    /// A disparity stored sideways (orientation 6: the stored left edge is the picture's top) comes out upright, near on
    /// top, in the stored map's contract: the picture's aspect, long side 512.
    func testRecordedDisparityIsUprightAndStoredLikeTheEstimate() throws {
        let url = try jpeg(orientation: 6, [Aux(type: kCGImageAuxiliaryDataTypeDisparity, width: 30, height: 20,
                                                format: kCVPixelFormatType_DisparityFloat32, data: halves(width: 30, height: 20, left: 2, right: 0.25))])
        XCTAssertTrue(RecordedAux.hasDepth(url))
        let map = try XCTUnwrap(RecordedAux.depthMap(url))
        XCTAssertEqual([map.width, map.height], [341, 512], "upright 40 x 60, long side 512")
        XCTAssertGreaterThan(mean(map, rows: 0.05 ..< 0.4), 230, "near on top")
        XCTAssertLessThan(mean(map, rows: 0.6 ..< 0.95), 25, "far below")

        let turned = try XCTUnwrap(RecordedAux.depthMap(url, then: .down), "the user's Rotate 180 after the photo's own")
        XCTAssertLessThan(mean(turned, rows: 0.05 ..< 0.4), 25)
        XCTAssertGreaterThan(mean(turned, rows: 0.6 ..< 0.95), 230)
    }

    /// A recorded depth (metres) is turned into nearness: the smaller distance is the nearer.
    func testRecordedDepthInMetresBecomesNearness() throws {
        let url = try jpeg([Aux(type: kCGImageAuxiliaryDataTypeDepth, width: 30, height: 20, format: kCVPixelFormatType_DepthFloat32,
                                data: halves(width: 30, height: 20, left: 4, right: 0.5))])
        XCTAssertTrue(RecordedAux.hasDepth(url))
        let map = try XCTUnwrap(RecordedAux.depthMap(url))
        XCTAssertEqual([map.width, map.height], [512, 341], "the photo's 60 x 40")
        let left = map.bytes[100 * 512 + 50], right = map.bytes[100 * 512 + 460]
        XCTAssertLessThan(left, 25, "4 m is far")
        XCTAssertGreaterThan(right, 230, "0.5 m is near")
    }

    /// The portrait matte comes back as a grey matte at its own size, upright; an empty one is no subject.
    func testRecordedPortraitMatteIsUprightAndEmptyIsNone() throws {
        let matte = Data((0 ..< 16 * 8).map { $0 % 16 < 8 ? 255 : 0 })
        let url = try jpeg(orientation: 3, [Aux(type: kCGImageAuxiliaryDataTypePortraitEffectsMatte, width: 16, height: 8,
                                                format: kCVPixelFormatType_OneComponent8, data: matte)])
        XCTAssertFalse(RecordedAux.hasDepth(url), "a matte alone is no depth")
        XCTAssertNil(RecordedAux.depthMap(url))
        let found = try XCTUnwrap(RecordedAux.portraitMatte(url))
        XCTAssertEqual([found.width, found.height], [16, 8])
        let bytes = grey(found, side: 16)
        XCTAssertLessThan(bytes[8 * 16 + 2], 10, "turned 180: the stored left half is now on the right")
        XCTAssertGreaterThan(bytes[8 * 16 + 13], 245)

        let empty = try jpeg([Aux(type: kCGImageAuxiliaryDataTypePortraitEffectsMatte, width: 16, height: 8,
                                  format: kCVPixelFormatType_OneComponent8, data: Data(count: 16 * 8))])
        XCTAssertNil(RecordedAux.portraitMatte(empty))
    }

    /// The hair matte, when recorded, is added to the person.
    func testTheHairMatteJoinsThePerson() throws {
        let person = Data((0 ..< 16 * 8).map { $0 % 16 < 4 ? 255 : 0 })
        let hair = Data((0 ..< 8 * 4).map { $0 % 8 >= 6 ? 255 : 0 })
        let url = try jpeg([Aux(type: kCGImageAuxiliaryDataTypePortraitEffectsMatte, width: 16, height: 8, format: kCVPixelFormatType_OneComponent8, data: person),
                            Aux(type: kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte, width: 8, height: 4, format: kCVPixelFormatType_OneComponent8, data: hair)])
        let bytes = grey(try XCTUnwrap(RecordedAux.portraitMatte(url)), side: 16)
        XCTAssertGreaterThan(bytes[8 * 16 + 1], 245, "the person")
        XCTAssertLessThan(bytes[8 * 16 + 8], 10, "neither")
        XCTAssertGreaterThan(bytes[8 * 16 + 14], 245, "the hair")
    }

    func testAPhotoWithNothingRecordedHasNeither() throws {
        let url = try jpeg([])
        XCTAssertFalse(RecordedAux.hasDepth(url))
        XCTAssertNil(RecordedAux.depthMap(url))
        XCTAssertNil(RecordedAux.portraitMatte(url))
    }

    // MARK: Public Portrait HEICs (skip without them)

    /// The tea-glass Portrait photo: disparity only (no person, so no matte), stored like the estimate.
    func testPortraitHEICDisparityOnly() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.portrait.path), "LB-BENCH's Openize Portrait HEIC is not on this Mac")
        XCTAssertTrue(RecordedAux.hasDepth(Self.portrait))
        let map = try XCTUnwrap(RecordedAux.depthMap(Self.portrait))
        XCTAssertEqual([map.width, map.height], [384, 512], "3024 x 4032 upright")
        XCTAssertGreaterThan(Set(map.bytes).count, 100, "a real spread of depths")
        XCTAssertNil(RecordedAux.portraitMatte(Self.portrait))
    }

    /// The iOS 18 photo (stored sideways, orientation 6): a portrait matte only, turned upright to the picture, and lying
    /// where Vision finds the subject rather than turned the other way.
    func testIOS18HEICMatteOnlyAndUpright() async throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.ios18.path), "LB-BENCH's Openize iOS 18 HEIC is not on this Mac")
        XCTAssertFalse(RecordedAux.hasDepth(Self.ios18))
        XCTAssertNil(RecordedAux.depthMap(Self.ios18))
        let matte = try XCTUnwrap(RecordedAux.portraitMatte(Self.ios18))
        let picture = try XCTUnwrap(PhotoLook.image(Self.ios18))
        XCTAssertEqual(matte.width < matte.height, picture.width < picture.height, "the picture's orientation")
        guard let vision = try await VisionRequests.subjectMatte(picture) else { throw XCTSkip("Vision found no subject to compare with") }
        let side = 64
        let recorded = grey(matte, side: side), found = grey(vision, side: side)
        let turned = Array(recorded.reversed())
        func difference(_ a: [UInt8]) -> Int { zip(a, found).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } }
        XCTAssertLessThan(difference(recorded), difference(turned), "upright agrees with Vision better than turned 180")
    }
}
