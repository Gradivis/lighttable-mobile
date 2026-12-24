//
//  RecordedAux.swift
//  PhotoSense
//
//  LB6: what an iPhone recorded with a Portrait photo, read through ImageIO's
//  auxiliary data (HEIC or JPEG), so Lens Blur can use it instead of an estimate. The depth (disparity, else depth)
//  comes out in the map `DepthEstimator` makes; the portrait matte (with the hair matte when there is one) as the
//  grey matte `subjectMatte` makes. Each is optional on its own: Apple writes the portrait matte only for people.
//

import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO

public enum RecordedAux {
    /// Whether `file` carries a recorded disparity or depth.
    public static func hasDepth(_ file: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return false }
        return [kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypeDepth].contains {
            CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, $0) != nil
        }
    }

    /// The recorded depth of `file` as `DepthEstimator` stores it: over the whole picture upright by its own orientation
    /// and then `orientation`, 0 far .. 255 near, the picture's aspect, long side 512. nil when none was recorded.
    public static func depthMap(_ file: URL, then orientation: CGImagePropertyOrientation = .up) -> DepthMap? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let disparity = plane(source, kCGImageAuxiliaryDataTypeDisparity)
        guard let recorded = disparity ?? plane(source, kCGImageAuxiliaryDataTypeDepth),
              let raw = DepthEstimator.values(recorded.buffer) else { return nil }
        let nearness = disparity != nil ? raw.values : raw.values.map { $0 > 0 ? 1 / $0 : .nan }
        guard let grey = DepthEstimator.greyImage(DepthEstimator.normalised(nearness), width: raw.width, height: raw.height),
              let upright = upright(CIImage(cgImage: grey), recorded.orientation, then: orientation) else { return nil }
        let (w, h) = DepthEstimator.fitted(width: upright.width, height: upright.height)
        return DepthEstimator.resized(upright, to: w, h).map { DepthMap(width: w, height: h, bytes: $0) }
    }

    /// The recorded portrait matte of `file` (united with the hair matte when there is one), white on the person, as an
    /// 8-bit grey picture at its recorded size, upright by its own orientation and then `orientation`. nil when none.
    public static func portraitMatte(_ file: URL, then orientation: CGImagePropertyOrientation = .up) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let person = plane(source, kCGImageAuxiliaryDataTypePortraitEffectsMatte) else { return nil }
        var matte = CIImage(cvPixelBuffer: person.buffer)
        if let hair = plane(source, kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte) {
            let image = CIImage(cvPixelBuffer: hair.buffer)
            let scaled = image.transformed(by: CGAffineTransform(scaleX: matte.extent.width / image.extent.width,
                                                                 y: matte.extent.height / image.extent.height))
            matte = scaled.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: matte]).cropped(to: matte.extent)
        }
        guard let upright = upright(matte, person.orientation, then: orientation), VisionRequests.coversSubject(upright) else { return nil }
        return upright
    }

    // MARK: Reading

    private struct Plane {
        let buffer: CVPixelBuffer
        let orientation: CGImagePropertyOrientation
    }

    /// One auxiliary picture of the first image, copied into a pixel buffer of its own format; its orientation is its
    /// own when it records one, else the photo's.
    private static func plane(_ source: CGImageSource, _ type: CFString) -> Plane? {
        guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type) as? [CFString: Any],
              let data = info[kCGImageAuxiliaryDataInfoData] as? Data,
              let description = info[kCGImageAuxiliaryDataInfoDataDescription] as? [String: Any],
              let width = (description["Width"] as? NSNumber)?.intValue, let height = (description["Height"] as? NSNumber)?.intValue,
              let rowBytes = (description["BytesPerRow"] as? NSNumber)?.intValue,
              let format = (description["PixelFormat"] as? NSNumber)?.uint32Value,
              width > 0, height > 0, data.count >= rowBytes * height else { return nil }
        var made: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, format, nil, &made) == kCVReturnSuccess, let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer), row = min(stride, rowBytes)
        data.withUnsafeBytes { bytes in
            for y in 0 ..< height { memcpy(base + y * stride, bytes.baseAddress! + y * rowBytes, row) }
        }
        let photo = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? NSNumber
        let raw = (description["Orientation"] as? NSNumber ?? photo)?.uint32Value ?? 1
        return Plane(buffer: buffer, orientation: CGImagePropertyOrientation(rawValue: raw) ?? .up)
    }

    /// `image` turned upright by `own`, then by `then`, as an 8-bit grey picture.
    private static func upright(_ image: CIImage, _ own: CGImagePropertyOrientation, then: CGImagePropertyOrientation) -> CGImage? {
        let turned = image.oriented(own).oriented(then)
        let placed = turned.transformed(by: CGAffineTransform(translationX: -turned.extent.minX, y: -turned.extent.minY))
        return VisionRequests.greyMatte(placed, size: placed.extent.size)
    }
}
