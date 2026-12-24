import CoreGraphics
import CoreImage
import Foundation
import PhotoSense
import XCTest

/// Synthetic fixtures only, drawn here: no photos. Vision's answers on drawings are not pinned, only their shape.
final class PhotoSenseTests: XCTestCase {
    /// Coloured blocks and discs on a light ground: hard edges everywhere.
    static func shapes(width: Int = 640, height: Int = 480) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.92, green: 0.9, blue: 0.85, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for i in 0 ..< 12 {
            let x = Double((i * 97) % width), y = Double((i * 61) % height), side = Double(30 + (i * 17) % 70)
            context.setFillColor(CGColor(red: Double(i % 3) / 2, green: Double(i % 4) / 3, blue: Double(i % 5) / 4, alpha: 1))
            if i.isMultiple(of: 2) { context.fill(CGRect(x: x, y: y, width: side, height: side)) }
            else { context.fillEllipse(in: CGRect(x: x, y: y, width: side, height: side)) }
        }
        return context.makeImage()!
    }

    /// A smooth diagonal gradient with soft stripes: nothing like `shapes`.
    static func gradient(width: Int = 640, height: Int = 480) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colours = [CGColor(red: 0.05, green: 0.1, blue: 0.4, alpha: 1), CGColor(red: 0.9, green: 0.5, blue: 0.1, alpha: 1)] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colours, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.15))
        for stripe in stride(from: 0, to: height, by: 60) { context.fill(CGRect(x: 0, y: stripe, width: width, height: 20)) }
        return context.makeImage()!
    }

    static func blurred(_ image: CGImage, sigma: Double) -> CGImage {
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
        return CIContext().createCGImage(output, from: input.extent)!
    }

    static func resized(_ image: CGImage, scale: Double) -> CGImage {
        let width = Int(Double(image.width) * scale), height = Int(Double(image.height) * scale)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    // MARK: Sharpness

    func testSharpIsSharperThanBlurred() {
        let sharp = Self.shapes()
        let soft = Sharpness.laplacianVariance(Self.blurred(sharp, sigma: 2))
        let softer = Sharpness.laplacianVariance(Self.blurred(sharp, sigma: 5))
        let crisp = Sharpness.laplacianVariance(sharp)
        XCTAssertGreaterThan(crisp, soft * 5)
        XCTAssertGreaterThan(soft, softer)
        XCTAssertGreaterThan(softer, 0)
    }

    func testFlatImageHasNoSharpness() {
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        XCTAssertEqual(Sharpness.laplacianVariance(context.makeImage()!), 0, accuracy: 1e-12)
    }

    /// A region over the sharp half reads sharper than one over the blurred half (Vision boxes: lower-left origin).
    func testRegionIsMeasuredOnItsOwn() {
        let width = 400, height = 200
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let sharp = Self.shapes(width: 200, height: 200)
        context.draw(sharp, in: CGRect(x: 0, y: 0, width: 200, height: 200))
        context.draw(Self.blurred(sharp, sigma: 4), in: CGRect(x: 200, y: 0, width: 200, height: 200))
        let image = context.makeImage()!
        let left = Sharpness.laplacianVariance(image, region: .init(x: 0, y: 0, width: 0.5, height: 1))
        let right = Sharpness.laplacianVariance(image, region: .init(x: 0.5, y: 0, width: 0.5, height: 1))
        XCTAssertGreaterThan(left, right * 3)
    }

    // MARK: Record

    func testRecordRoundTripKeepsUnknownKeys() throws {
        let json = """
            {"visionVersion": 7, "labels": ["wall", "tile"], "people": 0, "sharpness": 0.0021,
             "faces": [{"box": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.4}, "quality": 0.5, "eyes": 0.3}],
             "attention": [{"x": 0, "y": 0, "width": 1, "height": 1}],
             "aesthetics": {"overallScore": 0.39, "isUtility": true},
             "horizon": {"degrees": -2, "confidence": 1},
             "smudge": {"confidence": 0.8, "tags": ["lens", null, true]}, "futureCount": 3}
            """
        let record = try JSONDecoder().decode(VisionRecord.self, from: Data(json.utf8))
        XCTAssertEqual(record.visionVersion, 7)
        XCTAssertEqual(record.labels, ["wall", "tile"])
        XCTAssertEqual(record.faces?.first?.quality, 0.5)
        XCTAssertEqual(record.horizon?.degrees, -2)
        XCTAssertNil(record.text)
        XCTAssertEqual(record.unknown["futureCount"], .number(3))
        XCTAssertEqual(record.unknown["smudge"], .object(["confidence": .number(0.8), "tags": .array([.string("lens"), .null, .bool(true)])]))

        let again = try JSONDecoder().decode(VisionRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(again, record)
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        XCTAssertNotNil(written["smudge"])
        XCTAssertNil(written["text"], "absent fields stay absent")
    }

    func testNewRecordCarriesTheCurrentVersion() throws {
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(VisionRecord())) as! [String: Any]
        XCTAssertEqual(written["visionVersion"] as? Int, VisionRecord.currentVersion)
        XCTAssertEqual(written.count, 1)
    }

    // MARK: Subject matte (LB1)

    /// A shaded red ball on a flat pale wall, the ball's centre at (`cx`, `cy`) from the top left, radius `r`.
    static func ball(width: Int = 640, height: Int = 480, cx: Double = 400, cy: Double = 180, r: Double = 120) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.93, green: 0.92, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let centre = CGPoint(x: cx, y: Double(height) - cy)
        let colours = [CGColor(red: 1, green: 0.55, blue: 0.5, alpha: 1), CGColor(red: 0.55, green: 0.02, blue: 0.05, alpha: 1)] as CFArray
        let shading = CGGradient(colorsSpace: space, colors: colours, locations: [0, 1])!
        context.addEllipse(in: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
        context.clip()
        context.drawRadialGradient(shading, startCenter: CGPoint(x: centre.x - r / 3, y: centre.y + r / 3), startRadius: 0,
                                   endCenter: centre, endRadius: r, options: [])
        return context.makeImage()!
    }

    /// Mean of a grey matte over the pixels `inside` picks (x, y from the top left).
    static func mean(_ matte: CGImage, where inside: (Int, Int) -> Bool) -> Double {
        let context = CGContext(data: nil, width: matte.width, height: matte.height, bitsPerComponent: 8, bytesPerRow: matte.width,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.draw(matte, in: CGRect(x: 0, y: 0, width: matte.width, height: matte.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0, count = 0.0
        for y in 0 ..< matte.height { for x in 0 ..< matte.width where inside(x, y) {
            sum += Double(bytes[y * matte.width + x])
            count += 1
        } }
        return sum / max(count, 1)
    }

    func testSubjectMatteCoversTheBallAndNotTheWall() async throws {
        let (cx, cy, r) = (400.0, 180.0, 120.0)
        let image = Self.ball(cx: cx, cy: cy, r: r)
        let found = try await VisionRequests.subjectMatte(image)
        let matte = try XCTUnwrap(found, "the ball is a subject")
        XCTAssertEqual([matte.width, matte.height], [image.width, image.height])
        XCTAssertEqual(matte.bitsPerPixel, 8, "one grey byte per pixel")
        let distance = { (x: Int, y: Int) in hypot(Double(x) - cx, Double(y) - cy) }
        let ball = Self.mean(matte) { distance($0, $1) < r * 0.8 }
        let wall = Self.mean(matte) { distance($0, $1) > r * 1.3 }
        XCTAssertGreaterThan(ball, 200, "white on the ball")
        XCTAssertLessThan(wall, 30, "black on the wall")
        // rows top first: the ball is in the upper half, the lower half is wall
        XCTAssertLessThan(Self.mean(matte) { _, y in y > 360 }, 10)
    }

    func testAFlatWallHasNoSubject() async throws {
        let context = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        let matte = try await VisionRequests.subjectMatte(context.makeImage()!)
        XCTAssertNil(matte)
    }

    // MARK: Vision runners (shape only)

    func testFeaturePrintDistanceSameIsCloserThanDifferent() async throws {
        let shapes = Self.shapes()
        let a = try await VisionRequests.featurePrint(shapes)
        let same = try await VisionRequests.featurePrint(Self.resized(shapes, scale: 0.75))
        let other = try await VisionRequests.featurePrint(Self.gradient())
        let near = try VisionRequests.distance(a, same)
        let far = try VisionRequests.distance(a, other)
        XCTAssertLessThan(near, far)
        let itself = try VisionRequests.distance(a, a)
        XCTAssertEqual(itself, 0, accuracy: 1e-6)
    }

    func testRunnersAnswerInShape() async throws {
        let image = Self.shapes()
        let labels = try await VisionRequests.labels(image)
        XCTAssertLessThanOrEqual(labels.count, 12)
        XCTAssertFalse(labels.contains { $0.contains("_") })
        let unit = 0.0 ... 1.0
        func inside(_ box: VisionRecord.Box) -> Bool {
            unit.contains(box.x) && unit.contains(box.y) && box.width >= 0 && box.height >= 0 && box.x + box.width <= 1.0001 && box.y + box.height <= 1.0001
        }
        let humans = try await VisionRequests.humans(image)
        XCTAssertTrue(humans.allSatisfy(inside))
        let faces = try await VisionRequests.faces(image)
        XCTAssertTrue(faces.allSatisfy { inside($0.box) && ($0.quality.map { (0 ... 1).contains($0) } ?? true) })
        let eyes = try await VisionRequests.eyes(image)
        XCTAssertTrue(eyes.allSatisfy { inside($0.box) && ($0.eyes ?? 0) >= 0 })
        let saliency = try await VisionRequests.saliency(image)
        XCTAssertTrue((saliency.attention + saliency.objectness).allSatisfy(inside))
        let aesthetics = try await VisionRequests.aesthetics(image)
        XCTAssertTrue((-1 ... 1).contains(aesthetics.overallScore))
        let text = try await VisionRequests.text(image)
        XCTAssertLessThanOrEqual(text.count, VisionRecord.textLimit)
        let horizon = try await VisionRequests.horizon(image)
        if let horizon { XCTAssertTrue((-90 ... 90).contains(horizon.degrees)) }
    }
}
