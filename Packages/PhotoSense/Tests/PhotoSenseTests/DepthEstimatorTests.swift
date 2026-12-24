import CoreGraphics
import Foundation
import ImageIO
@testable import PhotoSense
import XCTest

/// LB3. The model is never in the repo: the model tests run only where LB-BENCH left a compiled copy (or
/// `PHOTOSENSE_DEPTH_MODEL` names one), on the PUBLIC pixls sample `5G4A9394.CR2`.
final class DepthEstimatorTests: XCTestCase {
    private static let samples = (ProcessInfo.processInfo.environment["LT_SAMPLES"] ?? FileManager.default.homeDirectoryForCurrentUser.path + "/LightTable-samples")
    private static let model = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PHOTOSENSE_DEPTH_MODEL"]
        ?? samples + "/lb-bench/models/DepthAnythingV2SmallF16.mlmodelc")
    private static let sample = URL(fileURLWithPath: samples + "/0-lrtest/pixls/5G4A9394.CR2")

    private func grey(_ image: CGImage) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: image.width * image.height)
        out.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return out
    }

    /// A grey picture whose every pixel says where it is, rows top first.
    private func labelled(width: Int, height: Int) -> (CGImage, [UInt8]) {
        let bytes = (0 ..< width * height).map { UInt8($0 * 5 % 251) }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return (image, bytes)
    }

    func testTurningBackUndoesTheTurnBeforeTheModel() throws {
        let (portrait, bytes) = labelled(width: 6, height: 10)
        let turned = try XCTUnwrap(DepthEstimator.turnedClockwise(portrait))
        XCTAssertEqual([turned.width, turned.height], [10, 6], "landscape for the model")
        let turnedBytes = grey(turned)
        XCTAssertEqual(turnedBytes[9], bytes[0], "the top left corner goes to the top right")
        let back = DepthEstimator.turnedBack(DepthMap(width: 10, height: 6, bytes: turnedBytes))
        XCTAssertEqual([back.width, back.height], [6, 10])
        XCTAssertEqual(back.bytes, bytes)
    }

    func testStoredSizeKeepsTheAspectAtLongSide512() {
        XCTAssertTrue(DepthEstimator.fitted(width: 6000, height: 4000) == (512, 341))
        XCTAssertTrue(DepthEstimator.fitted(width: 4000, height: 6000) == (341, 512))
        XCTAssertTrue(DepthEstimator.fitted(width: 10, height: 10) == (512, 512))
    }

    func testNormalisingStretchesThePercentilesNearIsBright() {
        let values = (0 ..< 1000).map { Float($0) } + [.nan, 1e9]
        let bytes = DepthEstimator.normalised(values)
        XCTAssertEqual(bytes[0], 0)
        XCTAssertEqual(bytes[999], 255)
        XCTAssertEqual(bytes[1000], 0, "not a number is far")
        XCTAssertEqual(bytes[1001], 255, "an outlier is clamped")
        XCTAssertLessThan(bytes[200], bytes[800])
    }

    // MARK: With the model

    private func photo(longSide: Int) throws -> CGImage {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.sample.path), "the public pixls sample is not on this Mac")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(Self.sample as CFURL, nil))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: longSide,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
    }

    private func estimator() throws -> DepthEstimator {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.model.path), "no compiled Depth Anything V2 Small on this Mac")
        return try DepthEstimator(modelURL: Self.model)
    }

    private static func meanDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count)
    }

    /// The same photo given upright and turned to portrait: the portrait's map, turned back, matches the upright one (so
    /// the turn before the model and the turn after agree), and the wrong way round does not.
    func testAPortraitPictureGetsTheSameDepthTurned() throws {
        let estimator = try estimator()
        let landscape = try photo(longSide: 1024)
        let map = try estimator.depthMap(landscape)
        XCTAssertEqual([map.width, map.height], [512, 342], "1024 x 683 at long side 512")
        XCTAssertGreaterThan(Set(map.bytes).count, 100, "a real spread of depths")

        // Three quarter turns clockwise: the photo stood up anticlockwise, as a camera held on its side records it.
        let portrait = try XCTUnwrap(DepthEstimator.turnedClockwise(landscape).flatMap(DepthEstimator.turnedClockwise)
            .flatMap(DepthEstimator.turnedClockwise))
        let portraitMap = try estimator.depthMap(portrait)
        XCTAssertEqual([portraitMap.width, portraitMap.height], [342, 512], "the portrait's own shape, long side 512")
        // Turned back clockwise (three anticlockwise quarters) to lie like the landscape.
        let upright = DepthEstimator.turnedBack(DepthEstimator.turnedBack(DepthEstimator.turnedBack(portraitMap)))
        let same = Self.meanDifference(upright.bytes, map.bytes)
        let flipped = Self.meanDifference(upright.bytes.reversed(), map.bytes)
        print(String(format: "LB3 PORTRAIT mean difference turned back %.2f, upside down %.2f", same, flipped))
        XCTAssertLessThan(same, 12, "the portrait's depth lines up with the landscape's")
        XCTAssertGreaterThan(flipped, 2 * same)
    }
}
