import Foundation

/// What the user has done to a photo: an optional preset, then slider values over it, then the crop. Persisted in the
/// photo's `edit.json` (v3 adds `crop`, and later `spots`; v1, v2 and v3 files without spots still load).
struct EditRecipe: Codable, Hashable, Sendable {
    var version = 3
    var presetID: String?
    var presetAmount = 100
    /// Engine control id (`light.exposure`) to value, applied after the preset.
    var values: [String: Double] = [:]
    /// Mobile only (never written to XMP): the engine's crop as the last crop command left it; nil keeps the photo's own.
    var crop: Crop?
    /// HEAL-M: the engine's heal spots as the last spot command left them, in its order; nil keeps the photo's own.
    var spots: [Spot]?

    static let empty = EditRecipe()

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        presetID = try c.decodeIfPresent(String.self, forKey: .presetID)
        presetAmount = try c.decodeIfPresent(Int.self, forKey: .presetAmount) ?? 100
        values = try c.decodeIfPresent([String: Double].self, forKey: .values) ?? [:]
        crop = try c.decodeIfPresent(Crop.self, forKey: .crop)
        spots = try c.decodeIfPresent([Spot].self, forKey: .spots)
    }

    /// One of the settings document's `spots` (Kit `HealSpot`): positions normalised to
    /// the oriented photo before crop, straighten and flips; `size` the radius as a fraction of its long edge.
    struct Spot: Codable, Hashable, Sendable {
        var mode = "heal"
        var points: [[Double]] = []
        var size = 0.02
        var feather = 50.0
        var opacity = 100.0
        /// `[dx, dy]` from the target to where the patch is read; nil for a fill.
        var source: [Double]?

        init(mode: String = "heal", points: [[Double]], size: Double = 0.02, feather: Double = 50, opacity: Double = 100, source: [Double]? = nil) {
            self.mode = mode
            self.points = points
            self.size = size
            self.feather = feather
            self.opacity = opacity
            self.source = source
        }

        /// The spots `develop.get` holds; empty when it has none.
        static func list(document: Any?) -> [Spot] {
            guard let list = (document as? [String: Any])?["spots"] as? [[String: Any]] else { return [] }
            return list.compactMap(Spot.init(json:))
        }

        private init?(json: [String: Any]) {
            guard let mode = json["mode"] as? String else { return nil }
            func xy(_ any: Any?) -> [Double]? {
                guard let p = any as? [String: Any], let x = (p["x"] as? NSNumber)?.doubleValue, let y = (p["y"] as? NSNumber)?.doubleValue else { return nil }
                return [x, y]
            }
            self.mode = mode
            points = (json["points"] as? [Any] ?? []).compactMap(xy)
            size = (json["size"] as? NSNumber)?.doubleValue ?? 0
            feather = (json["feather"] as? NSNumber)?.doubleValue ?? 0
            opacity = (json["opacity"] as? NSNumber)?.doubleValue ?? 0
            source = xy(json["source_offset"])
        }

        var json: [String: Any] {
            ["mode": mode, "points": points.map { ["x": $0[0], "y": $0[1]] }, "size": size, "feather": feather, "opacity": opacity,
             "source_offset": source.map { ["x": $0[0], "y": $0[1]] } ?? NSNull()]
        }
    }

    /// Writes the crop and the spots this recipe holds into a settings document; a nil one keeps the document's.
    func patch(_ document: inout [String: Any]) {
        crop?.patch(&document)
        if let spots { document["spots"] = spots.map(\.json) }
    }

    /// The engine settings document's framing (`orientation` and `crop`), as numbers. The rect is `[x0, y0, x1, y1]`,
    /// normalised to the oriented size in the straightened frame; `aspect` is the engine's lock (`[w, h]`), nil when free.
    struct Crop: Codable, Hashable, Sendable {
        var rect: [Double] = [0, 0, 1, 1]
        var angle = 0.0
        var aspect: [Double]?
        var orientation = "Normal"
        var flipH = false
        var flipV = false

        /// What `develop.get` holds; nil when it is not a settings object.
        init?(document: Any?) {
            guard let object = document as? [String: Any] else { return nil }
            let crop = object["crop"] as? [String: Any]
            let geometry = crop?["geometry"] as? [String: Any]
            let r = geometry?["rect"] as? [String: Any]
            func number(_ key: String, _ fallback: Double) -> Double { (r?[key] as? NSNumber)?.doubleValue ?? fallback }
            rect = [number("x0", 0), number("y0", 0), number("x1", 1), number("y1", 1)]
            angle = (geometry?["angle"] as? NSNumber)?.doubleValue ?? 0
            aspect = (crop?["aspect"] as? [NSNumber]).flatMap { $0.count == 2 ? $0.map(\.doubleValue) : nil }
            orientation = object["orientation"] as? String ?? "Normal"
            flipH = crop?["flip_h"] as? Bool ?? false
            flipV = crop?["flip_v"] as? Bool ?? false
        }

        init() {}

        /// Writes this framing into a settings document, keeping every other crop field the engine holds.
        func patch(_ document: inout [String: Any]) {
            var crop = document["crop"] as? [String: Any] ?? [:]
            var geometry = crop["geometry"] as? [String: Any] ?? [:]
            geometry["rect"] = ["x0": rect[0], "y0": rect[1], "x1": rect[2], "y1": rect[3]]
            geometry["angle"] = angle
            crop["geometry"] = geometry
            crop["aspect"] = aspect ?? NSNull()
            crop["flip_h"] = flipH
            crop["flip_v"] = flipV
            document["crop"] = crop
            document["orientation"] = orientation
        }

        /// A settings document holding only this framing: what LightTableKit's CropFrame and EditGeometry read.
        var document: String {
            var object: [String: Any] = [:]
            patch(&object)
            let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
            return String(decoding: data, as: UTF8.self)
        }

        var swapsAxes: Bool { ["Rotate90", "Rotate270", "Transpose", "Transverse"].contains(orientation) }

        /// The developed picture's long edge at full size, for a source of `sourceLongEdge` px and aspect `sourceAspect`.
        func outputLongEdge(sourceLongEdge: Int, sourceAspect: Double) -> Int {
            guard sourceLongEdge > 0, sourceAspect > 0, rect.count == 4 else { return sourceLongEdge }
            let aspect = swapsAxes ? 1 / sourceAspect : sourceAspect
            let (w, h) = aspect >= 1 ? (1.0, 1 / aspect) : (aspect, 1.0)
            let long = max((rect[2] - rect[0]) * w, (rect[3] - rect[1]) * h)
            return max(Int((Double(sourceLongEdge) * long).rounded()), 1)
        }
    }

    /// A missing or unreadable sidecar (or the v1 stub) is an unedited photo.
    static func load(from sidecar: URL) -> EditRecipe {
        (try? JSONDecoder().decode(EditRecipe.self, from: Data(contentsOf: sidecar))) ?? .empty
    }

    /// `.atomic` replaces the file in one step, never delete-then-create (iCloud-safe habit, and no half-written sidecar).
    func save(to sidecar: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(self).write(to: sidecar, options: .atomic)
    }
}

/// The Adjust sliders, with the engine's own ids, ranges and defaults (the pinned engine's control table,
/// `develop/src/controls.rs`). Only these are offered: engine-only controls such as `optics.aiDefringe` (it needs a
/// model the phone does not have) stay hidden.
struct AdjustControl: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let range: ClosedRange<Double>
    let fallback: Double
    let step: Double

    /// Lightroom's Basic panel order, except Temperature and Tint sit under Saturation.
    static let core: [AdjustControl] = [
        .init(id: "light.exposure", label: "Exposure", range: -5...5, fallback: 0, step: 0.01),
        .init(id: "light.contrast", label: "Contrast", range: -100...100, fallback: 0, step: 1),
        .init(id: "light.highlights", label: "Highlights", range: -100...100, fallback: 0, step: 1),
        .init(id: "light.shadows", label: "Shadows", range: -100...100, fallback: 0, step: 1),
        .init(id: "light.whites", label: "Whites", range: -100...100, fallback: 0, step: 1),
        .init(id: "light.blacks", label: "Blacks", range: -100...100, fallback: 0, step: 1),
        .init(id: "effects.texture", label: "Texture", range: -100...100, fallback: 0, step: 1),
        .init(id: "effects.clarity", label: "Clarity", range: -100...100, fallback: 0, step: 1),
        .init(id: "effects.dehaze", label: "Dehaze", range: -100...100, fallback: 0, step: 1),
        .init(id: "color.vibrance", label: "Vibrance", range: -100...100, fallback: 0, step: 1),
        .init(id: "color.saturation", label: "Saturation", range: -100...100, fallback: 0, step: 1),
        // The engine allows 2000-50000 K; the phone slider covers the useful span.
        .init(id: "wb.temp", label: "Temperature", range: 2000...12000, fallback: 6500, step: 50),
        .init(id: "wb.tint", label: "Tint", range: -150...150, fallback: 0, step: 1),
    ]

    /// After the Basic list, under its own heading.
    static let effects: [AdjustControl] = [
        .init(id: "vignette.amount", label: "Vignette", range: -100...100, fallback: 0, step: 1),
    ]

    static let all = core + effects
}

/// One export through the engine's `app.export`: always the photo's
/// own size, never shrunk for memory. `strips` has the engine render a photo past 8 Mpx in full-width strips, which
/// keeps a 24 MP photo with heavy edits near 1.3 GB instead of the whole render's 3.2 GB peak that iOS killed.
struct ExportRequest: Equatable, Sendable {
    enum Format: String, Sendable {
        case jpeg, png
        var fileExtension: String { self == .jpeg ? "jpg" : "png" }
    }

    /// What the Swift encoder used before (ImageIO at 0.92).
    static let jpegQuality = 92

    var format: Format
    /// The file to write. The engine never replaces a file: a taken name gets `-2`, `-3`.
    var target: URL

    func params(id: UInt64) -> [String: Any] {
        var params: [String: Any] = ["id": id, "target": target.path, "format": format.rawValue, "colorSpace": "srgb",
                                     "bitDepth": 8, "removeLocation": true, "strips": true]
        if format == .jpeg { params["quality"] = Self.jpegQuality }
        return params
    }
}

/// What `app.export` wrote.
struct ExportedFile: Equatable, Sendable {
    var url: URL
    var width: Int
    var height: Int
}
