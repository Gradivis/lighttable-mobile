import CoreGraphics
import Foundation
import ImageIO

/// A two-photo collage: platform-neutral so the Mac app can link it later.
public struct Collage: Equatable, Sendable {
    public enum Layout: Sendable { case sideBySide, stacked }

    public enum Canvas: CaseIterable, Sendable {
        case portrait, square, story

        public var size: (width: Int, height: Int) {
            switch self {
            case .portrait: (1080, 1350)
            case .square: (1080, 1080)
            case .story: (1080, 1920)
            }
        }
    }

    public enum Background: Sendable { case black, white }

    public var layout: Layout
    public var canvas: Canvas
    public var background: Background
    /// Gutter and outer border, 1% of the canvas width in the background colour.
    public var border: Bool
    /// Pan per cell, each axis -1...1: 0 centres the photo, -1 shows its left/top edge, +1 its right/bottom edge.
    public var offsets: [CGPoint]
    /// Zoom per cell, 1 (just fills the cell) up to `CollageCell.maxZoom`.
    public var zooms: [Double]

    public init(layout: Layout = .sideBySide, canvas: Canvas = .portrait, background: Background = .black,
                border: Bool = false, offsets: [CGPoint] = [.zero, .zero], zooms: [Double] = [1, 1]) {
        self.layout = layout
        self.canvas = canvas
        self.background = background
        self.border = border
        self.offsets = offsets
        self.zooms = zooms
    }

    public static let borderFraction = 0.01
    public static let jpegQuality = 0.98

    /// The same collage as an N-cell recipe (diptych layouts, border and gutter both 1% or both 0).
    public var recipe: CollageRecipe {
        let layoutID = layout == .sideBySide ? "diptych-landscape" : "diptych-portrait"
        let (aspect, longEdge): (CollageAspect, Int) = switch canvas {
        case .portrait: (.portrait4x5, 1350)
        case .square: (.square, 1080)
        case .story: (.story9x16, 1920)
        }
        var recipe = CollageRecipe(layout: CollageLayout.named(layoutID)!, canvas: CollageCanvas(aspect: aspect, longEdge: longEdge))
        recipe.background = background == .black ? .black : .white
        recipe.borderPercent = border ? Self.borderFraction * 100 : 0
        recipe.gutterPercent = recipe.borderPercent
        for (index, offset) in offsets.prefix(recipe.cells.count).enumerated() { recipe.cells[index].offset = offset }
        for (index, zoom) in zooms.prefix(recipe.cells.count).enumerated() { recipe.cells[index].zoom = zoom }
        return recipe
    }

    /// Cell rects in top-left-origin pixel coordinates.
    public var cells: [CGRect] { recipe.cellRects }

    /// The cell whose own rect holds `point` (canvas pixels), nil over the gutter or border.
    public func cellIndex(at point: CGPoint) -> Int? { cells.firstIndex { $0.contains(point) } }

    /// Draws the two photos, each filling its cell. Nil only when the context cannot be made.
    public func render(_ images: [CGImage]) -> CGImage? { recipe.render(images) }

    /// The same collage at a smaller canvas (long edge in pixels), for an on-screen preview.
    public func render(_ images: [CGImage], longEdge: Int) -> CGImage? {
        var scaled = recipe
        scaled.canvas.longEdge = longEdge
        return scaled.render(images)
    }

    /// Writes a JPEG at quality 0.98 with the image's colour profile embedded (sRGB or Display P3).
    /// No source metadata is carried over, so no GPS (as the editor's export).
    public static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)
        else { throw CollageError.cannotEncode }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CollageError.cannotEncode }
    }
}

public enum CollageError: Error { case cannotEncode }
