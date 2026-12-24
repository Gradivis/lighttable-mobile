import CoreGraphics
import Foundation
@testable import PhotoSense
import XCTest

/// V6: crop and level suggestions. Geometry on made-up boxes; one check on the public pixls sample (skipped without it).
final class FramingTests: XCTestCase {
    private static let sample = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["LT_SAMPLES"] ?? FileManager.default.homeDirectoryForCurrentUser.path + "/LightTable-samples") + "/0-lrtest/pixls/5G4A9394.CR2")

    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> VisionRecord.Box { .init(x: x, y: y, width: w, height: h) }

    private func assertInside(_ rect: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(rect.minX, -1e-9, file: file, line: line)
        XCTAssertGreaterThanOrEqual(rect.minY, -1e-9, file: file, line: line)
        XCTAssertLessThanOrEqual(rect.maxX, 1 + 1e-9, file: file, line: line)
        XCTAssertLessThanOrEqual(rect.maxY, 1 + 1e-9, file: file, line: line)
    }

    // MARK: Subject

    func testVisionBoxesTurnTopLeft() {
        XCTAssertEqual(box(0.1, 0.2, 0.3, 0.4).topLeft, CGRect(x: 0.1, y: 0.4, width: 0.3, height: 0.4))
    }

    func testSubjectIsEveryAttentionBoxElseObjectness() throws {
        let both = VisionRecord(attention: [box(0.1, 0.1, 0.2, 0.2), box(0.6, 0.6, 0.2, 0.2)], objectness: [box(0, 0, 1, 1)])
        let subject = try XCTUnwrap(Framing.subject(of: both))
        XCTAssertEqual(subject.minX, 0.1, accuracy: 1e-9)
        XCTAssertEqual(subject.maxX, 0.8, accuracy: 1e-9)
        XCTAssertEqual(subject.minY, 0.2, accuracy: 1e-9)
        XCTAssertEqual(subject.maxY, 0.9, accuracy: 1e-9)
        XCTAssertEqual(Framing.subject(of: VisionRecord(attention: [], objectness: [box(0.1, 0.1, 0.2, 0.2)])), box(0.1, 0.1, 0.2, 0.2).topLeft)
        XCTAssertNil(Framing.subject(of: VisionRecord()))
    }

    // MARK: Crop

    func testFreeCropKeepsTheFramesShapeAndHoldsTheSubjectWithRoom() throws {
        let frame = CGSize(width: 3000, height: 2000)
        let subject = CGRect(x: 0.6, y: 0.3, width: 0.2, height: 0.3)
        let crop = try XCTUnwrap(Framing.crop(around: subject, in: frame))
        XCTAssertEqual(crop.width * 3000 / (crop.height * 2000), 1.5, accuracy: 1e-6)
        let padded = subject.insetBy(dx: -subject.width * Framing.subjectMargin, dy: -subject.height * Framing.subjectMargin)
        XCTAssertTrue(crop.insetBy(dx: -1e-9, dy: -1e-9).contains(padded))
        XCTAssertEqual(crop.midX, subject.midX, accuracy: 1e-6)
        XCTAssertEqual(crop.midY, subject.midY, accuracy: 1e-6)
        assertInside(crop)
    }

    func testASmallSubjectGetsNoTighterThanTheSmallestCrop() throws {
        let crop = try XCTUnwrap(Framing.crop(around: CGRect(x: 0.5, y: 0.5, width: 0.01, height: 0.01), in: CGSize(width: 100, height: 100)))
        XCTAssertEqual(crop.width, Framing.smallestCrop, accuracy: 1e-9)
        XCTAssertEqual(crop.height, Framing.smallestCrop, accuracy: 1e-9)
    }

    func testNothingToSuggestWhenTheSubjectFillsTheFrame() {
        XCTAssertNil(Framing.crop(around: CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9), in: CGSize(width: 3, height: 2)))
        XCTAssertNil(Framing.crop(around: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), in: .zero))
    }

    func testAnAspectLockIsHonouredInEitherOrientation() throws {
        let subject = CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.4)
        for (frame, shape) in [(CGSize(width: 3000, height: 2000), 4.0 / 5), (CGSize(width: 3000, height: 2000), 16.0 / 9),
                               (CGSize(width: 2000, height: 3000), 5.0 / 4), (CGSize(width: 2000, height: 3000), 9.0 / 16)] {
            let crop = try XCTUnwrap(Framing.crop(around: subject, in: frame, shape: shape))
            XCTAssertEqual(crop.width * frame.width / (crop.height * frame.height), shape, accuracy: 1e-6, "\(frame) \(shape)")
            assertInside(crop)
        }
        // A lock is suggested even when the crop is as large as the shape allows.
        XCTAssertNotNil(Framing.crop(around: CGRect(x: 0, y: 0, width: 1, height: 1), in: CGSize(width: 3, height: 2), shape: 1))
    }

    func testASubjectAtTheEdgeIsKeptInsideTheFrame() throws {
        let crop = try XCTUnwrap(Framing.crop(around: CGRect(x: 0.9, y: 0, width: 0.1, height: 0.1), in: CGSize(width: 3000, height: 2000), shape: 1))
        assertInside(crop)
        XCTAssertEqual(crop.maxX, 1, accuracy: 1e-9)
        XCTAssertEqual(crop.minY, 0, accuracy: 1e-9)
    }

    func testASubjectWiderThanTheLockGetsTheLargestCropOfThatShape() throws {
        let crop = try XCTUnwrap(Framing.crop(around: CGRect(x: 0, y: 0.4, width: 1, height: 0.2), in: CGSize(width: 3000, height: 2000), shape: 4.0 / 5))
        XCTAssertEqual(crop.height, 1, accuracy: 1e-9)
        XCTAssertEqual(crop.midX, 0.5, accuracy: 1e-9)
    }

    // MARK: Level

    func testLevelNeedsAHorizonAboveTheThreshold() {
        XCTAssertNil(Framing.level(nil))
        XCTAssertNil(Framing.level(.init(degrees: 0.3, confidence: 1)))
        XCTAssertNil(Framing.level(.init(degrees: -0.49, confidence: 1)))
        XCTAssertNil(Framing.level(.init(degrees: 50, confidence: 1)))
        XCTAssertEqual(Framing.level(.init(degrees: -2, confidence: 1)), 2)
        XCTAssertEqual(Framing.level(.init(degrees: 3.456, confidence: 1)), -3.46)
    }

    /// The public sample's horizon reads -2 (V0), so the suggestion is a 2 degree clockwise straighten; turning it 5 degrees
    /// anticlockwise first makes the suggestion 7 (the sign the engines' straighten uses).
    func testTheSamplesLevelTurnsTheWayTheEnginesStraightenDoes() async throws {
        guard FileManager.default.fileExists(atPath: Self.sample.path) else { throw XCTSkip("public sample not in the samples folder") }
        let image = try XCTUnwrap(PhotoLook.image(Self.sample))
        let horizon = try await VisionRequests.horizon(image)
        XCTAssertEqual(try XCTUnwrap(Framing.level(horizon)), 2, accuracy: 0.2)
        let turned = try XCTUnwrap(Self.turned(image, degrees: 5))
        let turnedHorizon = try await VisionRequests.horizon(turned)
        XCTAssertEqual(try XCTUnwrap(Framing.level(turnedHorizon)), 7, accuracy: 0.5)
        let attention = try await VisionRequests.saliency(image).attention
        let subject = try XCTUnwrap(Framing.subject(of: VisionRecord(attention: attention)))
        if let crop = Framing.crop(around: subject, in: CGSize(width: image.width, height: image.height), shape: 4.0 / 5) { assertInside(crop) }
    }

    /// Turned anticlockwise about its centre and cut to its middle (no empty corners).
    private static func turned(_ image: CGImage, degrees: Double) -> CGImage? {
        let (w, h) = (CGFloat(image.width), CGFloat(image.height))
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.translateBy(x: w / 2, y: h / 2)
        context.rotate(by: degrees * .pi / 180)
        context.scaleBy(x: 1.3, y: 1.3)
        context.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        return context.makeImage()
    }
}
