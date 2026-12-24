//
//  DepthEstimator.swift
//  PhotoSense
//
//  LB3: the photo's depth for Lens Blur, from Depth Anything V2 Small (Apple's
//  Core ML conversion, Apache-2.0). The model is never bundled: the caller hands in where it installed it. The map is
//  what the engine stores with the photo (`lensBlur.setDepth`): bytes over the whole picture it was given, rows top
//  first, 0 the farthest and 255 the nearest, the picture's aspect, long side 512.
//

import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import Vision

/// A depth map: `width` x `height` bytes, rows top first, 0 far .. 255 near.
public struct DepthMap: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let bytes: [UInt8]

    public init(width: Int, height: Int, bytes: [UInt8]) {
        self.width = width
        self.height = height
        self.bytes = bytes
    }
}

public final class DepthEstimator: @unchecked Sendable {
    /// The stored map's long side: the model works at 518 x 392, so more would only store interpolation (LB-BENCH).
    public static let longSide = 512
    /// The share of values left out at each end before stretching to 0...255, so a few stray pixels don't set the range.
    static let tail = 0.01

    private let model: VNCoreMLModel

    /// `modelURL`: the compiled model (`.mlmodelc`), or the `.mlpackage`, which is then compiled on every load.
    public init(modelURL: URL) throws {
        let compiled = modelURL.pathExtension == "mlmodelc" ? modelURL : try MLModel.compileModel(at: modelURL)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        model = try VNCoreMLModel(for: MLModel(contentsOf: compiled, configuration: configuration))
    }

    /// Compiles `package` once into `destination` (a `.mlmodelc` path, replaced if there), for `init(modelURL:)`.
    public static func compile(_ package: URL, to destination: URL) async throws {
        let compiled = try await MLModel.compileModel(at: package)
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: compiled)
        } else {
            try fm.moveItem(at: compiled, to: destination)
        }
    }

    /// The depth of `image`, upright as given. The model's input is a fixed landscape 518 x 392, so a portrait picture
    /// is turned a quarter clockwise first and its map turned back: otherwise its long side would get only 392 pixels.
    public func depthMap(_ image: CGImage) throws -> DepthMap {
        let portrait = image.height > image.width
        guard let input = portrait ? Self.turnedClockwise(image) : image else { throw DepthEstimatorError.unreadable }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        try VNImageRequestHandler(cgImage: input).perform([request])
        guard let buffer = (request.results?.first as? VNPixelBufferObservation)?.pixelBuffer,
              let raw = Self.values(buffer) else { throw DepthEstimatorError.noDepth }
        let (w, h) = Self.fitted(width: input.width, height: input.height)
        guard let sized = Self.resized(Self.normalised(raw.values), width: raw.width, height: raw.height, to: w, h) else {
            throw DepthEstimatorError.noDepth
        }
        return portrait ? Self.turnedBack(DepthMap(width: w, height: h, bytes: sized)) : DepthMap(width: w, height: h, bytes: sized)
    }

    // MARK: Steps (internal for the tests)

    /// The stored size for a picture of `width` x `height`: its aspect, the long side `longSide`.
    static func fitted(width: Int, height: Int) -> (Int, Int) {
        let long = max(width, height), short = min(width, height)
        let side = max(1, Int((Double(short) * Double(longSide) / Double(long)).rounded()))
        return width >= height ? (longSide, side) : (side, longSide)
    }

    /// Relative inverse depth (bigger is nearer) to bytes: the 1st..99th percentile stretched to 0...255.
    static func normalised(_ values: [Float]) -> [UInt8] {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return [UInt8](repeating: 0, count: values.count) }
        let lo = sorted[Int(Double(sorted.count - 1) * tail)], hi = sorted[Int(Double(sorted.count - 1) * (1 - tail))]
        let span = max(hi - lo, 1e-6)
        return values.map { $0.isFinite ? UInt8(max(0, min(255, (($0 - lo) / span * 255).rounded()))) : 0 }
    }

    /// `image` turned a quarter clockwise (its top row becomes its right column).
    static func turnedClockwise(_ image: CGImage) -> CGImage? {
        let (w, h) = (image.width, image.height)
        guard let context = CGContext(data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // Core Graphics' origin is bottom left: a quarter turn clockwise, then the picture moved back into the frame.
        context.translateBy(x: 0, y: CGFloat(w))
        context.rotate(by: -.pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }

    /// A map of the clockwise-turned picture, turned back a quarter anticlockwise to the picture as given.
    static func turnedBack(_ map: DepthMap) -> DepthMap {
        let (w, h) = (map.height, map.width)
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0 ..< h {
            for x in 0 ..< w { out[y * w + x] = map.bytes[x * map.width + (map.width - 1 - y)] }
        }
        return DepthMap(width: w, height: h, bytes: out)
    }

    static func resized(_ bytes: [UInt8], width: Int, height: Int, to w: Int, _ h: Int) -> [UInt8]? {
        greyImage(bytes, width: width, height: height).flatMap { resized($0, to: w, h) }
    }

    /// `bytes` (`width` x `height`, rows top first) as an 8-bit grey picture.
    static func greyImage(_ bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A grey `source` drawn at `w` x `h`, as bytes, rows top first.
    static func resized(_ source: CGImage, to w: Int, _ h: Int) -> [UInt8]? {
        let grey = CGColorSpaceCreateDeviceGray()
        var out = [UInt8](repeating: 0, count: w * h)
        let drawn = out.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: grey,
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? out : nil
    }

    static func values(_ buffer: CVPixelBuffer) -> (width: Int, height: Int, values: [Float])? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        var out = [Float](repeating: 0, count: w * h)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        for y in 0 ..< h {
            let row = base + y * stride
            for x in 0 ..< w {
                switch format {
                case kCVPixelFormatType_OneComponent16Half, kCVPixelFormatType_DisparityFloat16, kCVPixelFormatType_DepthFloat16:
                    out[y * w + x] = Float(row.assumingMemoryBound(to: Float16.self)[x])
                case kCVPixelFormatType_OneComponent32Float, kCVPixelFormatType_DisparityFloat32, kCVPixelFormatType_DepthFloat32:
                    out[y * w + x] = row.assumingMemoryBound(to: Float.self)[x]
                case kCVPixelFormatType_OneComponent8:
                    out[y * w + x] = Float(row.assumingMemoryBound(to: UInt8.self)[x])
                default:
                    return nil
                }
            }
        }
        return (w, h, out)
    }
}

public enum DepthEstimatorError: Error {
    case unreadable
    case noDepth
}
