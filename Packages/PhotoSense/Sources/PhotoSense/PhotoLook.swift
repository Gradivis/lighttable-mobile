//
//  PhotoLook.swift
//  PhotoSense
//
//  Moved unchanged from LightTable (Mac) `Model/FinalsDescriber.swift` in V1. The Mac adds `nameWords(_:)` and `read(_:)`
//  in its own extension, as they lean on its caption words and error type.
//

import CoreGraphics
import Foundation
import ImageIO

/// What Vision and a look at the pixels say of a photo: the model's only view of it.
public struct PhotoLook: Equatable, Sendable {
    /// Vision's scene labels, likeliest first, as words (`night_sky` is "night sky").
    public var labels: [String]
    public var people: Int
    public var colours: [String]
    public var palette: Palette
    public var dark: Bool
    /// Words from the file's name that look like a title ("Nova Nights 5DM39758" gives "neon", "nights").
    public var nameWords: [String]

    public init(labels: [String] = [], people: Int = 0, colours: [String] = [], palette: Palette = .colour, dark: Bool = false,
                nameWords: [String] = []) {
        self.labels = labels
        self.people = people
        self.colours = colours
        self.palette = palette
        self.dark = dark
        self.nameWords = nameWords
    }

    /// Whether a picture is in colour, black and white, or a toned monochrome (one tint, as sepia, or a split tone whose
    /// tint follows brightness).
    public enum Palette: String, Equatable, Sendable { case colour, blackAndWhite, toned }

    /// CAP1: colour is measured on the pixels that are not black (brightest channel 0.04 or
    /// more), so a dark, low-key frame lit red and blue is colour. It is black and white only when under 2% of those
    /// carry any chroma (channels 0.02 or more apart, 8% relative saturation), and toned when what chroma there is stays
    /// weak (90% of it under 0.5 saturation) and of one hue at each brightness. The main colours are those over 8% of the
    /// lit pixels and vivid enough to name (0.35 saturation); dark is mean brightness under 0.28. From a 32 by 32 copy.
    public static func tones(_ image: CGImage) -> (colours: [String], palette: Palette, dark: Bool) {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return ([], .colour, false) }
        var counts: [String: Int] = [:]
        var lit = 0
        var chroma: [(hue: Double, saturation: Double, brightness: Double)] = []
        var brightness = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let maxC = max(r, g, b), minC = min(r, g, b), delta = maxC - minC
            brightness += maxC
            guard maxC >= 0.04 else { continue }
            lit += 1
            let saturation = delta / maxC
            guard delta >= 0.02, saturation >= 0.08 else { continue }
            var hue = maxC == r ? (g - b) / delta : maxC == g ? 2 + (b - r) / delta : 4 + (r - g) / delta
            hue = (hue * 60).truncatingRemainder(dividingBy: 360)
            if hue < 0 { hue += 360 }
            chroma.append((hue, saturation, maxC))
            if saturation >= 0.35 { counts[name(hue: hue), default: 0] += 1 }
        }
        let dark = brightness / Double(side * side) < 0.28
        guard lit > 0, Double(chroma.count) / Double(lit) >= 0.02 else { return ([], .blackAndWhite, dark) }
        if isToned(chroma) { return ([], .toned, dark) }
        let colours = counts.filter { Double($0.value) / Double(lit) >= 0.08 }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
        return (colours, .colour, dark)
    }

    /// Weak chroma of one hue in each quarter of brightness (saturation-weighted hues agreeing to 0.8 or more).
    private static func isToned(_ chroma: [(hue: Double, saturation: Double, brightness: Double)]) -> Bool {
        let saturations = chroma.map(\.saturation).sorted()
        guard saturations[Int(Double(saturations.count - 1) * 0.9)] < 0.5 else { return false }
        let bands = Dictionary(grouping: chroma) { min(3, Int($0.brightness * 4)) }
        return bands.values.allSatisfy { band in
            guard band.count >= 4 else { return true }
            let x = band.reduce(0) { $0 + $1.saturation * cos($1.hue * .pi / 180) }
            let y = band.reduce(0) { $0 + $1.saturation * sin($1.hue * .pi / 180) }
            return (x * x + y * y).squareRoot() / band.reduce(0) { $0 + $1.saturation } >= 0.8
        }
    }

    public static func name(hue: Double) -> String {
        switch hue {
        case ..<15, 345...: "red"
        case ..<45: "orange"
        case ..<70: "yellow"
        case ..<165: "green"
        case ..<200: "teal"
        case ..<255: "blue"
        case ..<290: "purple"
        default: "pink"
        }
    }

    /// The photo at no more than 1024 pixels on its long side, turned upright. Nil when it can't be decoded.
    public static func image(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1024,
                                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Words worth keeping as keywords whatever the model says: the labels and the colours.
    public var keywords: [String] {
        let palette: [String] = switch self.palette {
        case .colour: colours + (colours.count >= 3 ? ["multicoloured"] : [])
        case .blackAndWhite: ["black and white"]
        case .toned: ["monochrome", "toned"]
        }
        return labels + palette + (dark ? ["low key"] : [])
    }
}
