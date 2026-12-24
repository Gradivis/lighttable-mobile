import CoreGraphics
import Foundation

public struct CollageAspect: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public static let portrait4x5 = CollageAspect(width: 4, height: 5)
    public static let square = CollageAspect(width: 1, height: 1)
    public static let story9x16 = CollageAspect(width: 9, height: 16)
    public static let wide16x9 = CollageAspect(width: 16, height: 9)
    public static let landscape3x2 = CollageAspect(width: 3, height: 2)
    public static let portrait2x3 = CollageAspect(width: 2, height: 3)
    public static let presets: [CollageAspect] = [.portrait4x5, .square, .story9x16, .wide16x9, .landscape3x2, .portrait2x3]
}

/// A custom size is any aspect; a custom pixel size is that size as the aspect with its long side as the long edge.
public struct CollageCanvas: Codable, Hashable, Sendable {
    public var aspect: CollageAspect
    public var longEdge: Int

    public init(aspect: CollageAspect, longEdge: Int = defaultLongEdge) {
        self.aspect = aspect
        self.longEdge = longEdge
    }

    public static let defaultLongEdge = 3000

    public var pixelSize: (width: Int, height: Int) {
        let w = Double(max(aspect.width, 1)), h = Double(max(aspect.height, 1))
        return w >= h ? (longEdge, Int((Double(longEdge) * h / w).rounded()))
                      : (Int((Double(longEdge) * w / h).rounded()), longEdge)
    }
}

/// sRGB components, 0...1.
public struct CollageColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let black = CollageColor(red: 0, green: 0, blue: 0)
    public static let white = CollageColor(red: 1, green: 1, blue: 1)
}

public enum CollageColorSpace: String, Codable, Sendable {
    case sRGB, displayP3

    var name: CFString { self == .sRGB ? CGColorSpace.sRGB : CGColorSpace.displayP3 }
}

/// One cell's photo and how it sits in the cell. Offset per axis -1...1: 0 centres the photo,
/// -1 shows its left/top edge, +1 its right/bottom edge. Zoom 1 just fills the cell.
public struct CollageCell: Codable, Equatable, Sendable {
    public var source: String?
    public var offset: CGPoint
    public var zoom: Double

    public init(source: String? = nil, offset: CGPoint = .zero, zoom: Double = 1) {
        self.source = source
        self.offset = offset
        self.zoom = zoom
    }

    public static let maxZoom = 8.0

    public var clamped: CollageCell {
        CollageCell(source: source, offset: CGPoint(x: unit(offset.x), y: unit(offset.y)), zoom: min(max(zoom, 1), Self.maxZoom))
    }
}

/// Everything needed to rebuild a collage, so it can be saved beside the JPEG and edited again.
public struct CollageRecipe: Codable, Equatable, Sendable {
    public var layoutID: String
    public var canvas: CollageCanvas
    public var background: CollageColor = .black
    /// Outer margin and space between cells, each a percentage of the canvas width.
    public var borderPercent = 1.0
    public var gutterPercent = 1.0
    public var colorSpace: CollageColorSpace = .sRGB
    public var cells: [CollageCell]

    public init(layout: CollageLayout, canvas: CollageCanvas? = nil) {
        layoutID = layout.id
        self.canvas = canvas ?? CollageCanvas(aspect: layout.defaultAspect)
        cells = Array(repeating: CollageCell(), count: layout.cells.count)
    }

    public var layout: CollageLayout? { CollageLayout.named(layoutID) }

    public mutating func swapCells(_ a: Int, _ b: Int) {
        guard cells.indices.contains(a), cells.indices.contains(b) else { return }
        cells.swapAt(a, b)
    }

    /// Cell rects in top-left-origin pixels. Border and gutter round to whole pixels.
    public var cellRects: [CGRect] {
        let (w, h) = canvas.pixelSize
        let border = (Double(w) * borderPercent / 100).rounded(), gutter = (Double(w) * gutterPercent / 100).rounded()
        // Widen the content by one gutter so the fractions land on cell edges with exactly one gutter between them.
        let spanX = Double(w) - 2 * border + gutter, spanY = Double(h) - 2 * border + gutter
        return (layout?.cells ?? []).map { f in
            let x = border + f.minX * spanX, y = border + f.minY * spanY
            return CGRect(x: x, y: y, width: border + f.maxX * spanX - gutter - x, height: border + f.maxY * spanY - gutter - y)
        }
    }

    /// Draws each image filling its cell, nil images leave the background. Nil only when the context cannot be made.
    public func render(_ images: [CGImage?]) -> CGImage? {
        let (w, h) = canvas.pixelSize
        guard let space = CGColorSpace(name: colorSpace.name), let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let fill = CGColor(colorSpace: sRGB, components: [background.red, background.green, background.blue, 1])
        else { return nil }
        context.setFillColor(fill)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.interpolationQuality = .high
        let flip = { (rect: CGRect) in CGRect(x: rect.minX, y: CGFloat(h) - rect.maxY, width: rect.width, height: rect.height) }
        for (index, (image, rect)) in zip(images, cellRects).enumerated() {
            guard let image else { continue }
            let cell = (index < cells.count ? cells[index] : CollageCell()).clamped
            let scale = max(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height)) * cell.zoom
            let drawn = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            let x = rect.minX - (drawn.width - rect.width) / 2 * (1 + cell.offset.x)
            let top = rect.minY - (drawn.height - rect.height) / 2 * (1 + cell.offset.y)
            context.saveGState()
            context.clip(to: flip(rect))
            context.draw(image, in: flip(CGRect(origin: CGPoint(x: x, y: top), size: drawn)))
            context.restoreGState()
        }
        return context.makeImage()
    }
}

private func unit(_ value: CGFloat) -> CGFloat { min(max(value, -1), 1) }
