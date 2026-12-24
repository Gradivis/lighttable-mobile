//
//  SubjectMatte.swift
//  PhotoSense
//
//  LB1: the photo's subject as a grey matte, for Lens Blur's focus. Vision's
//  foreground instance mask (any salient subject) united with its accurate person segmentation (the cleanest hair
//  edges on device). All on-device; nothing is kept.
//

import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Vision

extension VisionRequests {
    /// A matte below this everywhere (0...255) is no subject.
    private static let subjectFound: UInt8 = 128

    /// The subject of `image` as an 8-bit grey picture of the same size, white on the subject and black elsewhere, its
    /// rows top first; nil when Vision finds neither a foreground object nor a person.
    public static func subjectMatte(_ image: CGImage) async throws -> CGImage? {
        let handler = ImageRequestHandler(image)
        let size = CGSize(width: image.width, height: image.height)
        var mattes: [CIImage] = []
        if let foreground = try await handler.perform(GenerateForegroundInstanceMaskRequest()), !foreground.allInstances.isEmpty {
            let buffer = try foreground.generateScaledMask(for: foreground.allInstances, scaledToImageFrom: handler)
            mattes.append(scaledMatte(CIImage(cvPixelBuffer: buffer), to: size))
        }
        let people = GeneratePersonSegmentationRequest()
        people.qualityLevel = .accurate
        mattes.append(scaledMatte(CIImage(cgImage: try await handler.perform(people).cgImage), to: size))
        let union = mattes.dropFirst().reduce(mattes[0]) { $1.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0]) }
        guard let matte = greyMatte(union, size: size), coversSubject(matte) else { return nil }
        return matte
    }

    private static func scaledMatte(_ image: CIImage, to size: CGSize) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        return image.transformed(by: CGAffineTransform(scaleX: size.width / extent.width, y: size.height / extent.height))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    static func greyMatte(_ image: CIImage, size: CGSize) -> CGImage? {
        CIContext(options: [.workingColorSpace: NSNull()])
            .createCGImage(image, from: CGRect(origin: .zero, size: size), format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
    }

    static func coversSubject(_ matte: CGImage) -> Bool {
        guard let data = matte.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
        for y in 0 ..< matte.height {
            let row = bytes + y * matte.bytesPerRow
            for x in 0 ..< matte.width where row[x] >= subjectFound { return true }
        }
        return false
    }
}
