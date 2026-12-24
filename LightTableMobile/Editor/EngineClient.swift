import ComposableArchitecture
import CoreGraphics
import Foundation
import LightTableKit
import os

/// A rendered picture and, for the non-draft sizes, the engine's value for every control.
struct EngineRender: @unchecked Sendable {
    var image: CGImage
    var controls: [String: Double] = [:]
}

/// What the engine did on its last render, for the Diagnostics screen.
struct RenderStats: Equatable, Sendable {
    var seconds: Double
    /// True when the engine fell back from Metal to the CPU for that render.
    var usedCPU: Bool
}

struct EngineClient: Sendable {
    enum Quality: Equatable, Sendable {
        /// Dragging: the engine's draft path at this long edge.
        case draft(Int)
        case proxy(Int)
        /// One render at the photo's own size, or capped to `maxEdge`.
        case full(maxEdge: Int?)
    }

    /// `noCrop`: the crop tool's picture, the whole oriented photo unturned (flips kept).
    var render: @Sendable (_ original: URL, _ recipe: EditRecipe, _ quality: Quality, _ noCrop: Bool) async throws -> EngineRender
    /// Only `region` of the frame at `fullWidth x fullHeight` (the photo at the zoom on screen); a newer region request drops this one.
    var renderRegion: @Sendable (_ original: URL, _ recipe: EditRecipe, _ region: RegionRequest, _ draft: Bool, _ noCrop: Bool) async throws -> EngineRender
    /// One engine command on the photo at `recipe` (`crop.*`, `photo.rotate*`, `photo.flip*`, `spot.*`; `params` a JSON
    /// object): the recipe with the framing and spots the engine holds after it.
    var perform: @Sendable (_ original: URL, _ recipe: EditRecipe, _ command: String, _ params: String) async throws -> EditRecipe
    /// A small render for a preset tile: it neither drops nor is dropped by the editor's own renders.
    var thumbnail: @Sendable (_ original: URL, _ recipe: EditRecipe, _ edge: Int) async throws -> CGImage
    /// The full-size file, rendered and encoded by the engine.
    var export: @Sendable (_ original: URL, _ recipe: EditRecipe, _ request: ExportRequest) async throws -> ExportedFile
    var presets: @Sendable () async -> RecipeListing
    /// Frees everything the engine caches; the next render reopens it.
    var trim: @Sendable () async -> Void
    var availableMemory: @Sendable () -> Int
    var lastRender: @Sendable () -> RenderStats?
}

extension EngineClient: DependencyKey {
    static let liveValue = EngineClient(
        render: { try await EngineHost.shared.render($0, $1, $2, noCrop: $3) },
        renderRegion: { try await EngineHost.shared.renderRegion($0, $1, $2, draft: $3, noCrop: $4) },
        perform: { try await EngineHost.shared.edit($0, $1, $2, $3) },
        thumbnail: { try await EngineHost.shared.thumbnail($0, $1, edge: $2) },
        export: { try await EngineHost.shared.export($0, $1, $2) },
        presets: {
            let listing = await RecipeFolder.load()
            await EngineHost.shared.importPresets(listing.presets.map(\.file))
            return listing
        },
        trim: { await EngineHost.shared.trim() },
        availableMemory: { Int(os_proc_available_memory()) },
        lastRender: { EngineHost.shared.lastRender }
    )

    /// Deterministic stand-in: a flat grey whose brightness follows the exposure value, sized to the request.
    static let testValue = EngineClient(
        render: { _, recipe, quality, noCrop in
            let edge: Int
            switch quality {
            case .draft(let n), .proxy(let n): edge = n
            case .full(let cap): edge = cap ?? 64
            }
            let shade = 0.5 + (recipe.values["light.exposure"] ?? 0) / 10
            let side = Double(max(edge / 8, 4))
            let r = noCrop ? [0, 0, 1, 1] : (recipe.crop?.rect ?? [0, 0, 1, 1])
            return EngineRender(image: .flat(shade: shade, width: max(Int(side * (r[2] - r[0])), 1), height: max(Int(side * (r[3] - r[1])), 1)),
                                controls: AdjustControl.all.reduce(into: [:]) { $0[$1.id] = $1.fallback })
        },
        renderRegion: { _, recipe, region, _, _ in
            let shade = 0.5 + (recipe.values["light.exposure"] ?? 0) / 10
            return EngineRender(image: .flat(shade: shade, width: max(min(region.width, 64), 4), height: max(min(region.height, 64), 4)))
        },
        perform: { _, recipe, command, params in
            var next = recipe
            if command.hasPrefix("spot.") { next.spots = try fakeSpot(recipe.spots ?? [], command, params) } else {
                next.crop = try fakePerform(recipe.crop ?? .init(), command, params)
            }
            return next
        },
        thumbnail: { _, recipe, edge in .flat(shade: recipe.presetID == nil ? 0.5 : 0.3, width: edge, height: edge * 3 / 4) },
        export: { _, recipe, request in
            let image = CGImage.flat(shade: 0.5 + (recipe.values["light.exposure"] ?? 0) / 10, width: 64, height: 48)
            let format: ImageIOCodec.ExportFormat = request.format == .jpeg ? .jpeg(quality: 0.92) : .png
            return ExportedFile(url: try ImageIOCodec.write(image, as: format, to: request.target), width: 64, height: 48)
        },
        presets: { RecipeListing(presets: [EditPreset(id: "lt.fake", name: "Fake", group: "Examples", file: URL(fileURLWithPath: "/dev/null"))]) },
        trim: {},
        availableMemory: { 0 },
        lastRender: { nil }
    )

    struct FakeRefusal: Error {}

    /// The test engine's crop commands, enough to tell one from another: a drag moves its `start` by `to - from` (any
    /// handle), a set or straighten stores what it is given, flips toggle, Reset is the default.
    static func fakePerform(_ crop: EditRecipe.Crop, _ command: String, _ params: String) throws -> EditRecipe.Crop {
        let p = (try? JSONSerialization.jsonObject(with: Data(params.utf8))) as? [String: Any] ?? [:]
        var next = crop
        switch command {
        case "crop.drag":
            guard let start = p["start"] as? [Double], let from = p["from"] as? [Double], let to = p["to"] as? [Double] else { throw FakeRefusal() }
            let (dx, dy) = (to[0] - from[0], to[1] - from[1])
            next.rect = [start[0] + dx, start[1] + dy, start[2] + dx, start[3] + dy]
        case "crop.set":
            if let rect = p["rect"] as? [Double] { next.rect = rect }
            if let angle = p["angle"] as? Double { next.angle = angle }
        case "crop.straighten": next.angle = min(max(p["angle"] as? Double ?? 0, -45), 45)
        case "crop.aspect": next.aspect = (p["aspect"] as? String) == "free" ? nil : [4, 5]
        case "crop.rotateAspect":
            guard let aspect = next.aspect, aspect.count == 2 else { throw FakeRefusal() }
            next.aspect = [aspect[1], aspect[0]]
        case "crop.reset": next = .init()
        case "photo.flipHorizontal": next.flipH.toggle()
        case "photo.flipVertical": next.flipV.toggle()
        case "photo.rotateRight": next.orientation = next.orientation == "Rotate90" ? "Rotate180" : "Rotate90"
        default: throw FakeRefusal()
        }
        return next
    }

    /// The test engine's spot commands: add appends a spot at `points[0]` with the given size, delete drops `index`.
    static func fakeSpot(_ spots: [EditRecipe.Spot], _ command: String, _ params: String) throws -> [EditRecipe.Spot] {
        let p = (try? JSONSerialization.jsonObject(with: Data(params.utf8))) as? [String: Any] ?? [:]
        var next = spots
        switch command {
        case "spot.add":
            guard let points = p["points"] as? [[Double]], !points.isEmpty else { throw FakeRefusal() }
            next.append(EditRecipe.Spot(points: points, size: p["size"] as? Double ?? 0.02, source: [0.05, 0]))
        case "spot.delete":
            guard let index = p["index"] as? Int, next.indices.contains(index) else { throw FakeRefusal() }
            next.remove(at: index)
        default: throw FakeRefusal()
        }
        return next
    }
}

extension DependencyValues {
    var engine: EngineClient {
        get { self[EngineClient.self] }
        set { self[EngineClient.self] = newValue }
    }
}

extension CGImage {
    static func flat(shade: Double, width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: shade, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}
