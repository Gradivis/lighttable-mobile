#if DEBUG
import ComposableArchitecture
import CoreGraphics
import Foundation

/// Screenshot hook, DEBUG builds only: `-ltmFixture empty|list|grid|viewer|select` opens a screen on a synthetic mirror
/// in the temp folder, without touching the real Photography bookmark.
enum DebugFixture {
    static let mode = UserDefaults.standard.string(forKey: "ltmFixture")

    static var initialTab: LightTableMobileApp.RootTab? {
        switch mode {
        case "empty", "list", "grid", "viewer": .photoshoots
        case "select": .library
        default: nil
        }
    }

    static func library() -> StoreOf<LibraryFeature>? {
        guard mode == "select" else { return nil }
        var state = LibraryFeature.State()
        state.isSelecting = true
        return Store(initialState: state) { LibraryFeature() }
    }

    static func photoshoots() -> StoreOf<PhotoshootsFeature>? {
        guard let mode, ["empty", "list", "grid", "viewer"].contains(mode) else { return nil }
        guard mode != "empty" else {
            return Store(initialState: PhotoshootsFeature.State()) { PhotoshootsFeature() } withDependencies: {
                $0.photoshootMirror.locate = { .none }
            }
        }
        guard let mirror = try? writeMirror(),
              let index = try? JSONDecoder().decode(MirrorIndex.self, from: Data(contentsOf: mirror.appending(path: "index.json"))) else { return nil }
        var state = PhotoshootsFeature.State()
        state.access = .ready(mirror)
        state.index = index
        state.persona = "il"
        if mode != "list", let first = index.photoshoots.first {
            var shoot = PhotoshootFeature.State(root: mirror, summary: first)
            if mode == "viewer" { shoot.viewer = 1 }
            state.photoshoot = shoot
        }
        return Store(initialState: state) { PhotoshootsFeature() } withDependencies: {
            $0.photoshootMirror.locate = { .folder(mirror) }
            $0.photoshootMirror.remember = { _ in }
        }
    }

    private static func writeMirror() throws -> URL {
        let mirror = URL.temporaryDirectory.appending(path: "debug-photography/.MobileMirror", directoryHint: .isDirectory)
        let shoots: [(id: String, name: String, persona: String, finals: Int, originals: Int)] = [
            ("lisbon-roof", "Lisbon Rooftop at Golden Hour", "il", 6, 14),
            ("porto-docks", "Porto Docks", "il", 0, 5),
            ("studio-tests", "Studio Light Tests", "dinidh", 3, 8),
        ]
        var entries: [String] = []
        for (n, shoot) in shoots.enumerated() {
            let finals = (0..<shoot.finals).map { "finals/f\($0).jpg" }
            let originals = (0..<shoot.originals).map { "originals/o\($0).jpg" }
            for (i, file) in (finals + originals).enumerated() {
                try image(hue: CGFloat(n) * 0.3 + CGFloat(i) * 0.05, to: mirror.appending(path: "\(shoot.persona)/\(shoot.id)/\(file)"))
            }
            let list = { (files: [String], edited: Bool) in
                files.enumerated().map { "{\"name\":\"\(($0.element as NSString).lastPathComponent)\",\"file\":\"\($0.element)\",\"edited\":\(edited && $0.offset % 3 == 0)}" }
                    .joined(separator: ",")
            }
            try write("{\"version\":1,\"id\":\"\(shoot.id)\",\"name\":\"\(shoot.name)\",\"persona\":\"\(shoot.persona)\",\"originals\":[\(list(originals, true))],\"finals\":[\(list(finals, false))]}",
                      to: mirror.appending(path: "\(shoot.persona)/\(shoot.id)/manifest.json"))
            let cover = (finals + originals).first.map { "\"\(shoot.persona)/\(shoot.id)/\($0)\"" } ?? "null"
            entries.append("{\"id\":\"\(shoot.id)\",\"name\":\"\(shoot.name)\",\"persona\":\"\(shoot.persona)\",\"created\":\"2026-1\(n)-0\(n + 2)\",\"cover\":\(cover),\"originals\":\(shoot.originals),\"finals\":\(shoot.finals),\"stamp\":\"debug\"}")
        }
        try write("""
        {"version":1,"personas":[{"id":"il","name":"Intrepid Libertine"},{"id":"dinidh","name":"Dinidh O'Brien Photography"},{"id":"unassigned","name":"Unassigned"}],
         "photoshoots":[\(entries.joined(separator: ","))]}
        """, to: mirror.appending(path: "index.json"))
        return mirror
    }

    private static func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static func image(hue: CGFloat, to url: URL) throws {
        let (width, height) = (1200, 800)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let h = hue.truncatingRemainder(dividingBy: 1)
        let colors = [CGColor(red: h, green: 0.3, blue: 1 - h, alpha: 1), CGColor(red: 0.1, green: h * 0.6, blue: 0.2, alpha: 1)] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.8), to: url)
    }
}
#endif
