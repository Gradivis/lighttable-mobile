import ComposableArchitecture
import DesignKit
import LightTableKit
import SwiftUI
import XCTest
@testable import LightTableMobile

/// Renders the editor chrome to PNGs (no assertions) so a layout change can be looked at without tapping the app.
@MainActor
final class EditorSnapshotTests: XCTestCase {
    func testRenderEditorChrome() async throws {
        let root = URL.temporaryDirectory.appending(path: "ltm-snap-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let item = PhotoItem(id: UUID(), root: root, originalName: "original.jpg", importedAt: Date(timeIntervalSince1970: 1_800_000_000))
        for tool in [EditorFeature.Tool.adjust, .presets, .info] {
            var state = EditorFeature.State(item: item)
            state.tool = tool
            state.photoLongEdge = 6000
            let file = URL(fileURLWithPath: "/dev/null")
            state.presets = ["Examples", "Fernhill", "Meadow"].flatMap { group in
                (1...3).map { EditPreset(id: "\(group).\($0)", name: "\(group) \($0)", group: group, file: file) }
            }
            state.recipe.presetID = "Fernhill.1"
            state.presetTiles = Dictionary(uniqueKeysWithValues: (["", "Examples.1", "Examples.2", "Fernhill.1"]).enumerated().map {
                ($1, Frame(image: .flat(shade: 0.25 + Double($0) * 0.15, width: 160, height: 120)))
            })
            let store: StoreOf<EditorFeature> = Store(initialState: state) { EmptyReducer() }
            let image = try await snapshot(EditorView(store: store))
            let url = root.appending(path: "editor-\(tool.title).png")
            try XCTUnwrap(image.pngData()).write(to: url)
            print("SNAPSHOT \(url.path)")
        }
    }

    /// A real window in the host app, so ScrollViews, glass and UIKit-backed views draw (ImageRenderer leaves them out).
    private func snapshot(_ view: some View) async throws -> UIImage {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(600))
        defer { window.isHidden = true }
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
    }
}
