import LightTableKit
import XCTest
@testable import LightTableMobile

/// ST1e: a preset deleted on the Mac leaves the engine too. The Mac's Recipes folder (with its index.json) is read into
/// the local copy, the engine imports it, then the Mac deletes one preset and edits another: after the next read and
/// import the engine lists neither the deleted one nor a stale copy of the edited one. Temporary folders only.
final class PresetDeletionTests: XCTestCase {
    private var root: URL!
    private var folder: URL { root.appending(path: "Recipes") }
    private var records: URL { root.appending(path: "Records") }

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-st1e-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func write(_ name: String, id: String, exposure: Double) throws {
        let json = #"{"format":"lightcraft.preset","version":1,"presets":[{"id":"\#(id)","name":"\#(id)","group":"Mine","settings":{"light":{"exposure":\#(exposure)}}}]}"#
        try Data(json.utf8).write(to: folder.appending(path: name))
    }

    private func index(_ generation: Int, _ names: [String]) throws {
        let files: [[String: Any]] = try names.map {
            ["name": $0, "kind": "preset", "sha256": RecipeFolder.sha256(try Data(contentsOf: folder.appending(path: $0)))]
        }
        try JSONSerialization.data(withJSONObject: ["version": 1, "generation": generation, "files": files])
            .write(to: folder.appending(path: "index.json"))
    }

    /// What the editor does on load: read the Mac's copy, then hand the local presets to the engine.
    private func load(into host: EngineHost) async throws {
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 0)
        let local = EditPresetLibrary.read(folder: RecipeFolder.presets(in: records)).presets
        await host.importPresets(local.map(\.file))
    }

    func testADeletedPresetLeavesTheEngineAndAnEditedOneIsNotKeptTwice() async throws {
        try write("keep.lcpreset", id: "user.st1e-keep", exposure: 0.1)
        try write("drop.lcpreset", id: "user.st1e-drop", exposure: 0.2)
        try index(1, ["keep.lcpreset", "drop.lcpreset"])
        let host = EngineHost(presetMirror: RecipeFolder.presets(in: records))
        try await load(into: host)
        var ids = await host.presetIDs()
        let before = ids.count
        XCTAssertTrue(ids.contains("user.st1e-keep"))
        XCTAssertTrue(ids.contains("user.st1e-drop"))

        // On the Mac: drop deleted (its iCloud copy goes, and the index no longer lists it), keep edited.
        try FileManager.default.moveItem(at: folder.appending(path: "drop.lcpreset"), to: root.appending(path: "drop.lcpreset"))
        try write("keep.lcpreset", id: "user.st1e-keep", exposure: 0.7)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)],
                                              ofItemAtPath: folder.appending(path: "keep.lcpreset").path)
        try index(2, ["keep.lcpreset"])
        try await load(into: host)

        ids = await host.presetIDs()
        XCTAssertFalse(ids.contains("user.st1e-drop"), "the deleted preset is gone from the engine")
        XCTAssertTrue(ids.contains("user.st1e-keep"))
        XCTAssertEqual(ids.count, before - 1, "the edited preset once, never beside its old copy under a fresh id")
        XCTAssertTrue(ids.contains { $0.hasPrefix("lt.example") }, "the bundled presets stay")
    }
}
