//
//  Sharpness.swift
//  PhotoSense
//
//  Not Vision: the variance of the 3x3 Laplacian over the luminance, pixels 0...1. Higher is sharper; a Gaussian blur of
//  sigma 2 drops it about 27 times (V0). Plain Swift over a grey bitmap, as Accelerate is outside the package's frameworks.
//

import CoreGraphics

public enum Sharpness {
    /// Over the whole image, or over `region` (Vision's normalised box, lower-left origin), such as the salient box.
    public static func laplacianVariance(_ image: CGImage, region: VisionRecord.Box? = nil) -> Double {
        var source = image
        if let region {
            let w = Double(image.width), h = Double(image.height)
            let rect = CGRect(x: region.x * w, y: (1 - region.y - region.height) * h, width: region.width * w, height: region.height * h).integral
            source = image.cropping(to: rect) ?? image
        }
        let width = source.width, height = source.height
        guard width >= 3, height >= 3 else { return 0 }
        var grey = [UInt8](repeating: 0, count: width * height)
        let drawn = grey.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        var sum = 0.0, sumSquares = 0.0
        for y in 1 ..< height - 1 {
            for x in 1 ..< width - 1 {
                let i = y * width + x
                let laplacian = Int(grey[i - width]) + Int(grey[i + width]) + Int(grey[i - 1]) + Int(grey[i + 1]) - 4 * Int(grey[i])
                let value = Double(laplacian) / 255
                sum += value
                sumSquares += value * value
            }
        }
        let count = Double((width - 2) * (height - 2))
        let mean = sum / count
        return sumSquares / count - mean * mean
    }
}
