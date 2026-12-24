import ComposableArchitecture
import DesignKit
import LightTableKit
import SwiftUI

/// The crop tool's picture: the whole oriented photo, unturned (the engine's crop off), with the crop drawn over it as
/// Kit's CropFrame quad. Drags go through CropDragDriver; there is no pinch zoom here.
struct CropCanvas: View {
    let store: StoreOf<EditorFeature>
    let session: MobileEditSession
    let model: CropToolModel
    @State private var grabbed: String?

    /// How far from a handle a touch still takes hold of it.
    static let hitRadius: CGFloat = 22

    var body: some View {
        GeometryReader { proxy in
            if let frame = store.frame, frame.noCrop {
                let picture = CGSize(width: frame.image.width, height: frame.image.height)
                let rect = Self.fitted(picture, in: CGRect(origin: .zero, size: proxy.size).insetBy(dx: Self.hitRadius, dy: Self.hitRadius))
                let crop = CropFrame(document: (store.recipe.crop ?? EditRecipe.Crop()).document, picture: picture, in: rect)
                ZStack(alignment: .topLeading) {
                    Image(decorative: frame.image, scale: 1).resizable()
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    if let crop { CropOverlay(frame: crop, grid: store.cropGrid).allowsHitTesting(false) }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .gesture(drag(crop))
            } else {
                ProgressView().frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .accessibilityLabel("Crop frame. Drag a corner or an edge to crop, or drag inside to move it.")
    }

    private func drag(_ crop: CropFrame?) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard let crop else { return }
                let driver = model.driver(for: session)
                if grabbed == nil {
                    guard let handle = crop.hit(at: value.startLocation, radius: Self.hitRadius) else { return }
                    grabbed = handle
                    driver.begin(handle: handle, at: crop.straightened(fromScreen: value.startLocation))
                }
                driver.move(to: crop.straightened(fromScreen: value.location))
            }
            .onEnded { _ in
                if grabbed != nil { model.driver(for: session).end() }
                grabbed = nil
            }
    }

    /// The largest rect of `size`'s aspect inside `bounds`, centred.
    static func fitted(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let (w, h) = (size.width * scale, size.height * scale)
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
}

/// The crop frame drawn: the outside dimmed, a hairline edge with a faint RGB split, the thirds, white handles.
struct CropOverlay: View {
    let frame: CropFrame
    let grid: Bool

    var body: some View {
        Canvas { context, size in
            let quad = frame.quad
            var edge = Path()
            edge.addLines(quad)
            edge.closeSubpath()

            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addPath(edge)
            context.fill(outside, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))

            if grid {
                var thirds = Path()
                for (a, b) in frame.thirds { thirds.move(to: a); thirds.addLine(to: b) }
                context.stroke(thirds, with: .color(.white.opacity(0.45)), lineWidth: Theme.Glass.hairlineWidth)
            }
            context.stroke(edge.offsetBy(dx: -0.75, dy: 0), with: .color(.red.opacity(0.5)), lineWidth: 1)
            context.stroke(edge.offsetBy(dx: 0.75, dy: 0), with: .color(.cyan.opacity(0.5)), lineWidth: 1)
            context.stroke(edge, with: .color(.white), lineWidth: 1)
            context.stroke(Self.handles(quad), with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .square))
        }
    }

    /// An L at each corner along its two edges, and a short bar at the middle of each edge.
    static func handles(_ quad: [CGPoint], arm: CGFloat = 16) -> Path {
        func toward(_ a: CGPoint, _ b: CGPoint, _ length: CGFloat) -> CGPoint {
            let d = hypot(b.x - a.x, b.y - a.y)
            guard d > 0 else { return a }
            let t = min(length, d / 3) / d
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        var path = Path()
        for i in quad.indices {
            let (corner, next, previous) = (quad[i], quad[(i + 1) % 4], quad[(i + 3) % 4])
            path.move(to: toward(corner, previous, arm))
            path.addLine(to: corner)
            path.addLine(to: toward(corner, next, arm))
            let middle = CGPoint(x: (corner.x + next.x) / 2, y: (corner.y + next.y) / 2)
            path.move(to: toward(middle, corner, arm / 2))
            path.addLine(to: toward(middle, next, arm / 2))
        }
        return path
    }
}
