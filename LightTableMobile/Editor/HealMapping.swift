import CoreGraphics
import LightTableKit

/// HEAL-M: a point on the developed picture (cropped, straightened, flipped) to a spot position and back, through Kit's
/// EditGeometry, as the Mac's loupe does. Picture points are
/// 0...1 of its width and height; spot positions 0...1 of the oriented photo before the crop. `source` is the decoded
/// photo's size (camera orientation applied); only its aspect matters.
enum HealMapping {
    private static let unit = CGSize(width: 1, height: 1)

    private static func geometry(_ crop: EditRecipe.Crop?, _ source: CGSize) -> EditGeometry? {
        guard source.width > 0, source.height > 0 else { return nil }
        return EditGeometry(settings: (crop ?? EditRecipe.Crop()).document, source: source)
    }

    /// Nil when the point falls off the photo (a straightened crop's corner can reach past it).
    static func spot(fromPicture point: CGPoint, crop: EditRecipe.Crop?, source: CGSize) -> CGPoint? {
        guard let g = geometry(crop, source) else { return nil }
        let spot = g.normalised(fromOriented: g.oriented(fromStraightened: g.straightened(fromOutput: point, size: unit)))
        guard (0...1).contains(spot.x), (0...1).contains(spot.y) else { return nil }
        return spot
    }

    static func picture(fromSpot spot: CGPoint, crop: EditRecipe.Crop?, source: CGSize) -> CGPoint? {
        guard let g = geometry(crop, source) else { return nil }
        return g.output(fromStraightened: g.straightened(fromOriented: g.oriented(fromNormalised: spot)), size: unit)
    }

    /// The circle a spot covers, in picture units (an ellipse's box when the picture is not square).
    static func mark(_ spot: EditRecipe.Spot, crop: EditRecipe.Crop?, source: CGSize) -> CGRect? {
        guard let first = spot.points.first, first.count == 2, let g = geometry(crop, source),
              let centre = picture(fromSpot: CGPoint(x: first[0], y: first[1]), crop: crop, source: source) else { return nil }
        let cropped = g.cropInStraightened
        guard cropped.width > 0, cropped.height > 0 else { return nil }
        let radius = spot.size * max(g.oriented.width, g.oriented.height)
        let (rx, ry) = (radius / cropped.width, radius / cropped.height)
        return CGRect(x: centre.x - rx, y: centre.y - ry, width: 2 * rx, height: 2 * ry)
    }

    /// The spot whose circle holds a picture point, the last drawn first; tiny spots answer within a 0.02 reach so a finger finds them.
    static func hit(_ point: CGPoint, spots: [EditRecipe.Spot], crop: EditRecipe.Crop?, source: CGSize) -> Int? {
        spots.indices.reversed().first { index in
            guard let mark = mark(spots[index], crop: crop, source: source) else { return false }
            let (rx, ry) = (max(mark.width / 2, 0.02), max(mark.height / 2, 0.02))
            let (dx, dy) = ((point.x - mark.midX) / rx, (point.y - mark.midY) / ry)
            return dx * dx + dy * dy <= 1
        }
    }
}
