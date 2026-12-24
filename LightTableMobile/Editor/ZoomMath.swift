import CoreGraphics

/// Where the photo is being looked at: the visible part of the photo in 0...1 units.
struct Viewport: Equatable, Sendable {
    var visible = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// The view shows more detail than the 2048 px proxy holds, so the visible part wants its own render.
    var pastProxy = false
    /// A pinch, pan or zoom animation is under way (draft quality); false once it has settled.
    var moving = false

    static let fit = Viewport()
}

/// One `renderRegion` call: the frame is `fullWidth x fullHeight` and only the pixel rectangle at x, y is drawn.
struct RegionRequest: Equatable, Sendable {
    var fullWidth: Int
    var fullHeight: Int
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    /// The rectangle this render covers, in the photo's 0...1 units.
    var normalized: CGRect {
        CGRect(x: Double(x) / Double(fullWidth), y: Double(y) / Double(fullHeight),
               width: Double(width) / Double(fullWidth), height: Double(height) / Double(fullHeight))
    }
}

enum ZoomMath {
    /// The longest side of one region render, which bounds the memory of a tile (2048 x 2048 x 4 bytes = 16 MB).
    static let maxTile = 2048

    static func pastProxy(zoom: CGFloat, fitLongPixels: CGFloat, proxyEdge: Int) -> Bool {
        zoom * fitLongPixels > CGFloat(proxyEdge) * 1.05
    }

    /// The zoom, relative to fit, at which one photo pixel is one screen pixel.
    static func oneToOneZoom(photoLongEdge: Int, fitLongPixels: CGFloat) -> CGFloat {
        guard fitLongPixels > 0, photoLongEdge > 0 else { return 4 }
        return max(CGFloat(photoLongEdge) / fitLongPixels, 1)
    }

    /// The visible part of the content, in 0...1 units, from the scroll view's offset, zoom and the fit-size content.
    static func visibleRect(offset: CGPoint, zoom: CGFloat, bounds: CGSize, fitContent: CGSize) -> CGRect {
        let scaled = CGSize(width: fitContent.width * zoom, height: fitContent.height * zoom)
        guard scaled.width > 0, scaled.height > 0 else { return Viewport.fit.visible }
        let seen = CGRect(origin: offset, size: bounds).intersection(CGRect(origin: .zero, size: scaled))
        guard !seen.isNull, seen.width > 0, seen.height > 0 else { return Viewport.fit.visible }
        return CGRect(x: seen.minX / scaled.width, y: seen.minY / scaled.height,
                      width: seen.width / scaled.width, height: seen.height / scaled.height)
    }

    /// The region to render for what is on screen: at the photo's own pixels, or scaled down so no side is over `maxTile`.
    static func region(visible: CGRect, photo: CGSize, maxTile: Int = ZoomMath.maxTile) -> RegionRequest? {
        guard photo.width >= 1, photo.height >= 1, visible.width > 0, visible.height > 0 else { return nil }
        let wantW = visible.width * photo.width, wantH = visible.height * photo.height
        let scale = min(1, Double(maxTile) / max(wantW, wantH))
        let fullW = max(Int((photo.width * scale).rounded()), 1), fullH = max(Int((photo.height * scale).rounded()), 1)
        let x = min(max(Int((visible.minX * Double(fullW)).rounded()), 0), fullW - 1)
        let y = min(max(Int((visible.minY * Double(fullH)).rounded()), 0), fullH - 1)
        let w = min(max(Int((visible.width * Double(fullW)).rounded()), 1), fullW - x)
        let h = min(max(Int((visible.height * Double(fullH)).rounded()), 1), fullH - y)
        return RegionRequest(fullWidth: fullW, fullHeight: fullH, x: x, y: y, width: w, height: h)
    }

    /// The photo's pixel size from its long edge and the aspect of a rendered frame (orientation already applied).
    static func photoSize(longEdge: Int, frameWidth: Int, frameHeight: Int) -> CGSize {
        let long = max(frameWidth, frameHeight)
        guard long > 0, longEdge > 0 else { return .zero }
        return CGSize(width: Double(longEdge) * Double(frameWidth) / Double(long),
                      height: Double(longEdge) * Double(frameHeight) / Double(long))
    }
}
