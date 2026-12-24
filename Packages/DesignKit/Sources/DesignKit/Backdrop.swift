//
//  Backdrop.swift
//  DesignKit
//
//  The app background behind the glass: a mesh-gradient preset or the user's own image, blurred, under a contrast
//  scrim. The default preset is neutral dark.
//

import ImageIO
import SwiftUI
import UniformTypeIdentifiers

public enum BackdropPreset: String, CaseIterable, Sendable {
    case neutral, ember, dusk, tide, aurora, lime

    public var title: String {
        switch self {
        case .neutral: "Neutral"
        case .ember: "Ember"
        case .dusk: "Dusk"
        case .tide: "Tide"
        case .aurora: "Aurora"
        case .lime: "Lime"
        }
    }

    /// 3x3 mesh, row by row from the top left. The centre stays dark; colour bleeds in from the edges.
    public var points: [SIMD2<Float>] {
        [[0, 0], [0.5, 0], [1, 0],
         [0, 0.5], [0.42, 0.56], [1, 0.5],
         [0, 1], [0.5, 1], [1, 1]]
    }

    public var colors: [Color] {
        let k = Color(white: 0.04), d = Color(white: 0.07)
        switch self {
        case .neutral:
            return [Color(white: 0.13), Color(white: 0.08), Color(white: 0.11),
                    d, k, Color(white: 0.06),
                    Color(white: 0.09), d, Color(white: 0.14)]
        case .ember:
            return [k, d, Self.muted(red: 0.55, green: 0.18, blue: 0.08),
                    d, k, Self.muted(red: 0.75, green: 0.32, blue: 0.10),
                    Self.muted(red: 0.42, green: 0.06, blue: 0.20), d, Self.muted(red: 0.85, green: 0.45, blue: 0.15)]
        case .dusk:
            return [Self.muted(red: 0.30, green: 0.10, blue: 0.45), d, k,
                    Self.muted(red: 0.55, green: 0.15, blue: 0.40), k, d,
                    Self.muted(red: 0.20, green: 0.10, blue: 0.50), d, Self.muted(red: 0.70, green: 0.25, blue: 0.45)]
        case .tide:
            return [k, Self.muted(red: 0.05, green: 0.20, blue: 0.40), Self.muted(red: 0.05, green: 0.35, blue: 0.55),
                    d, k, Self.muted(red: 0.05, green: 0.40, blue: 0.45),
                    Self.muted(red: 0.04, green: 0.12, blue: 0.30), d, k]
        case .aurora:
            return [Self.muted(red: 0.05, green: 0.35, blue: 0.30), d, Self.muted(red: 0.20, green: 0.15, blue: 0.45),
                    Self.muted(red: 0.08, green: 0.50, blue: 0.40), k, d,
                    k, d, Self.muted(red: 0.15, green: 0.45, blue: 0.55)]
        case .lime:
            return [k, d, Self.muted(red: 0.45, green: 0.50, blue: 0.15),
                    d, k, Self.muted(red: 0.70, green: 0.75, blue: 0.30),
                    Self.muted(red: 0.40, green: 0.45, blue: 0.12), d, Self.muted(red: 0.55, green: 0.62, blue: 0.20)]
        }
    }

    /// How much of each coloured preset's chroma is kept ("much less saturated").
    public static let saturation = 0.4

    /// The colour pulled towards its own grey, keeping `saturation` of its chroma.
    public static func muted(red: Double, green: Double, blue: Double) -> Color {
        let grey = 0.299 * red + 0.587 * green + 0.114 * blue
        func m(_ c: Double) -> Double { grey + (c - grey) * saturation }
        return Color(red: m(red), green: m(green), blue: m(blue))
    }

    /// The contrast scrim over it.
    public var scrim: Color {
        self == .neutral ? .clear : Theme.Glass.scrim
    }
}

public enum BackdropChoice: Equatable, Sendable {
    case preset(BackdropPreset)
    /// The image at `BackdropSettings.imageURL`.
    case image

    public init?(stored: String) {
        if stored == "image" { self = .image; return }
        guard stored.hasPrefix("preset:"), let preset = BackdropPreset(rawValue: String(stored.dropFirst(7))) else { return nil }
        self = .preset(preset)
    }

    public var stored: String {
        switch self {
        case .preset(let preset): "preset:" + preset.rawValue
        case .image: "image"
        }
    }
}

public final class BackdropSettings: @unchecked Sendable {
    public static let key = "design.backdrop"
    /// Bumped whenever a new image is saved, so views showing the old one reload it.
    public static let imageVersionKey = "design.backdrop.imageVersion"
    /// How soft the user's image is, as a blur radius in points; the presets ignore it.
    public static let imageBlurKey = "design.backdrop.imageBlur"
    public static let defaultImageBlur: Double = 28
    /// From just softened to a wash of colour.
    public static let imageBlurRange: ClosedRange<Double> = 4...72

    nonisolated(unsafe) public private(set) static var current = BackdropSettings(
        defaults: .standard,
        imageDirectory: URL.applicationSupportDirectory.appending(path: "Design", directoryHint: .isDirectory))

    public let defaults: UserDefaults
    public let imageDirectory: URL

    public init(defaults: UserDefaults, imageDirectory: URL) {
        self.defaults = defaults
        self.imageDirectory = imageDirectory
    }

    public var imageURL: URL { imageDirectory.appending(path: "backdrop.jpg") }

    public var choice: BackdropChoice {
        get { defaults.string(forKey: Self.key).flatMap(BackdropChoice.init(stored:)) ?? .preset(.neutral) }
        set { defaults.set(newValue.stored, forKey: Self.key) }
    }

    public var imageBlur: Double {
        get { defaults.object(forKey: Self.imageBlurKey) == nil ? Self.defaultImageBlur : Self.clampedBlur(defaults.double(forKey: Self.imageBlurKey)) }
        set { defaults.set(Self.clampedBlur(newValue), forKey: Self.imageBlurKey) }
    }

    public static func clampedBlur(_ radius: Double) -> Double {
        min(max(radius, imageBlurRange.lowerBound), imageBlurRange.upperBound)
    }

    /// What to draw: an image choice whose file has gone falls back to the neutral preset.
    public var effectiveChoice: BackdropChoice {
        Self.effective(choice, imageExists: FileManager.default.fileExists(atPath: imageURL.path))
    }

    public static func effective(_ choice: BackdropChoice, imageExists: Bool) -> BackdropChoice {
        choice == .image && !imageExists ? .preset(.neutral) : choice
    }

    /// Saves the image (already downscaled by the caller, see `downscaled`) and chooses it.
    public func setImage(_ data: Data) throws {
        try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
        try data.write(to: imageURL, options: .atomic)
        defaults.set(defaults.integer(forKey: Self.imageVersionKey) + 1, forKey: Self.imageVersionKey)
        choice = .image
    }

    /// A photo straight from the library can be 48 MP; a blurred backdrop needs ~2k on the long side.
    public static func downscaled(_ data: Data, maxPixels: Int = 2048) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    public static func loadImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

extension View {
    /// The stored backdrop behind a whole page or sheet. A Form, List or sheet draws its own opaque ground over
    /// anything behind it, so this hides a Form's or List's and puts the backdrop under it.
    public func backdropPage() -> some View {
        scrollContentBackground(.hidden)
            .background { AppBackdrop().ignoresSafeArea() }
    }
}

/// Fills its frame with the backdrop. Put it behind everything with `.ignoresSafeArea()`.
/// `choice` overrides the stored setting (previews and swatches use it).
public struct AppBackdrop: View {
    public var choice: BackdropChoice?

    @AppStorage(BackdropSettings.key, store: BackdropSettings.current.defaults) private var stored = BackdropChoice.preset(.neutral).stored
    @AppStorage(BackdropSettings.imageVersionKey, store: BackdropSettings.current.defaults) private var imageVersion = 0
    @AppStorage(BackdropSettings.imageBlurKey, store: BackdropSettings.current.defaults) private var imageBlur = BackdropSettings.defaultImageBlur
    @State private var image: CGImage?

    public init(choice: BackdropChoice? = nil) {
        self.choice = choice
    }

    private var shown: BackdropChoice {
        let wanted = choice ?? BackdropChoice(stored: stored) ?? .preset(.neutral)
        return BackdropSettings.effective(wanted, imageExists: wanted != .image || image != nil)
    }

    public var body: some View {
        ZStack {
            Theme.background
            switch shown {
            case .preset(let preset):
                MeshGradient(width: 3, height: 3, points: preset.points, colors: preset.colors, smoothsColors: true)
                preset.scrim
            case .image:
                if let image {
                    GeometryReader { proxy in
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                            .blur(radius: BackdropSettings.clampedBlur(imageBlur), opaque: true)
                    }
                }
                Theme.Glass.imageScrim
            }
        }
        .task(id: imageVersion) {
            let url = BackdropSettings.current.imageURL
            image = await Task.detached { BackdropSettings.loadImage(at: url) }.value
        }
    }
}
