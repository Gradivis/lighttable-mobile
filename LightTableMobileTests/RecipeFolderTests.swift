import LightTableKit
import XCTest
@testable import LightTableMobile

final class RecipeFolderTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private let suite = "ltm-recipes-" + UUID().uuidString

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-recipes-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "Recipes"), withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private var folder: URL { root.appending(path: "Recipes") }
    private var records: URL { root.appending(path: "Records") }

    private func preset(_ id: String, group: String = "", look: Double = 0.1) -> Data {
        Data(#"{"format":"lightcraft.preset","version":1,"presets":[{"id":"\#(id)","name":"\#(id)","group":"\#(group)","settings":{"light":{"exposure":\#(look)}}}]}"#.utf8)
    }

    @discardableResult
    private func write(_ name: String, id: String, group: String = "", look: Double = 0.1) throws -> Data {
        let data = preset(id, group: group, look: look)
        try data.write(to: folder.appending(path: name))
        return data
    }

    /// The Mac's Recipes/index.json (RecordMirror.writeIndex): `listed` by name, with the sha256 of `shas` (default: the file's own).
    private func index(_ generation: Int, _ listed: [String], shas: [String: String] = [:], version: Int = 1) throws {
        let files: [[String: Any]] = try listed.map { name in
            ["name": name, "path": "Photos/LightTable/Recipes/\(name)", "kind": "preset", "size": 1,
             "sha256": try shas[name] ?? RecipeFolder.sha256(Data(contentsOf: folder.appending(path: name)))]
        }
        let json: [String: Any] = ["version": version, "generation": generation, "written": "2026-12-04T10:00:00Z", "files": files]
        try JSONSerialization.data(withJSONObject: json).write(to: folder.appending(path: "index.json"))
    }

    private func local() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: RecipeFolder.presets(in: records).path).sorted()
    }

    func testReadsWhatTheIndexListsAndLeavesTheFolderUntouched() throws {
        try write("b.lcpreset", id: "lt.b")
        try write("a.lcpreset", id: "lt.a")
        try write("stray.lcpreset", id: "lt.stray")
        try Data("x".utf8).write(to: folder.appending(path: "a.lcpreset.icloud-edit-2026-12-04.bak"))
        try index(1, ["a.lcpreset", "b.lcpreset"])
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()

        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 0)

        XCTAssertEqual(try local(), ["a.lcpreset", "b.lcpreset"], "only what the index lists")
        XCTAssertEqual(EditPresetLibrary.read(folder: RecipeFolder.presets(in: records)).presets.map(\.id), ["lt.a", "lt.b"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), before, "iCloud is only read")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Records.staging").path))
    }

    func testAPresetDeletedOnTheMacIsGoneAtTheNextGeneration() throws {
        try write("a.lcpreset", id: "lt.a")
        try write("b.lcpreset", id: "lt.b")
        try index(1, ["a.lcpreset", "b.lcpreset"])
        _ = try RecipeFolder.refresh(from: folder, into: records)
        // The Mac took b's copy away; its file may linger in iCloud a while, but the index no longer lists it.
        try index(2, ["a.lcpreset"])
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 0)
        XCTAssertEqual(try local(), ["a.lcpreset"])
    }

    func testTheSameGenerationIsNotReadAgain() throws {
        try write("a.lcpreset", id: "lt.a")
        try index(1, ["a.lcpreset"])
        _ = try RecipeFolder.refresh(from: folder, into: records)
        // A file changed in iCloud without the Mac's index changing is not the Mac's: the local copy stays.
        try write("a.lcpreset", id: "lt.a", look: 0.9)
        _ = try RecipeFolder.refresh(from: folder, into: records)
        XCTAssertEqual(try Data(contentsOf: RecipeFolder.presets(in: records).appending(path: "a.lcpreset")), preset("lt.a"))
    }

    func testTheSameGenerationWithOtherPresetsIsReadAgain() throws {
        try write("a.lcpreset", id: "lt.a")
        try index(5, ["a.lcpreset"])
        _ = try RecipeFolder.refresh(from: folder, into: records)
        // A Mac whose mirror-state was reset counts again and reaches 5 with other presets.
        try write("b.lcpreset", id: "lt.b")
        try index(5, ["b.lcpreset"])
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 0)
        XCTAssertEqual(try local(), ["b.lcpreset"])
    }

    func testANewGenerationWithTheSamePresetsTouchesNoPresetAndAnAddedOneLeavesTheOthersTimes() throws {
        try write("a.lcpreset", id: "lt.a")
        try index(1, ["a.lcpreset"])
        _ = try RecipeFolder.refresh(from: folder, into: records)
        let a = RecipeFolder.presets(in: records).appending(path: "a.lcpreset")
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: a.path)

        try index(2, ["a.lcpreset"])
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 0)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: a.path)[.modificationDate] as? Date, old)
        XCTAssertEqual(RecipeFolder.Index(try Data(contentsOf: records.appending(path: "index.json")))?.generation, 2)

        try write("b.lcpreset", id: "lt.b")
        try index(3, ["a.lcpreset", "b.lcpreset"])
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 0)
        XCTAssertEqual(try local(), ["a.lcpreset", "b.lcpreset"])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: a.path)[.modificationDate] as? Date, old)
    }

    func testAPresetNotArrivedKeepsThePreviousCopyAndIsCountedThenSwapsIn() throws {
        try write("a.lcpreset", id: "lt.a")
        try index(1, ["a.lcpreset"])
        _ = try RecipeFolder.refresh(from: folder, into: records)

        // Generation 2: a edited, c new; the index has arrived before the files (iCloud brings them separately).
        let editedA = preset("lt.a", look: 0.5), newC = preset("lt.c")
        try write("c.lcpreset", id: "lt.c-old")
        try index(2, ["a.lcpreset", "c.lcpreset"], shas: ["a.lcpreset": RecipeFolder.sha256(editedA), "c.lcpreset": RecipeFolder.sha256(newC)])
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 2)
        XCTAssertEqual(try local(), ["a.lcpreset"], "the previous complete copy stays")
        XCTAssertEqual(try Data(contentsOf: RecipeFolder.presets(in: records).appending(path: "a.lcpreset")), preset("lt.a"))

        try editedA.write(to: folder.appending(path: "a.lcpreset"))
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 1)
        try newC.write(to: folder.appending(path: "c.lcpreset"))
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 0)
        XCTAssertEqual(try local(), ["a.lcpreset", "c.lcpreset"])
        XCTAssertEqual(try Data(contentsOf: RecipeFolder.presets(in: records).appending(path: "a.lcpreset")), editedA)
    }

    func testABadFileNeverReachesTheEngine() throws {
        try write("a.lcpreset", id: "lt.a")
        try Data("not json".utf8).write(to: folder.appending(path: "bad.lcpreset"))
        try index(1, ["a.lcpreset", "bad.lcpreset"])
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 0)
        XCTAssertEqual(try local(), ["a.lcpreset"])
    }

    func testAnIndexFromANewerMacKeepsTheCopyInUse() throws {
        try write("a.lcpreset", id: "lt.a")
        try index(1, ["a.lcpreset"])
        _ = try RecipeFolder.refresh(from: folder, into: records)
        try index(2, [], version: 2)
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 0)
        XCTAssertEqual(try local(), ["a.lcpreset"])
    }

    func testTheSwapReplacesTheWholeCopyInOneRename() throws {
        try FileManager.default.createDirectory(at: RecipeFolder.presets(in: records), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: RecipeFolder.presets(in: records).appending(path: "old.lcpreset"))
        let staging = root.appending(path: "Records.staging")
        try FileManager.default.createDirectory(at: RecipeFolder.presets(in: staging), withIntermediateDirectories: true)
        try Data("new".utf8).write(to: RecipeFolder.presets(in: staging).appending(path: "new.lcpreset"))
        try RecipeFolder.swap(staging, into: records)
        XCTAssertEqual(try local(), ["new.lcpreset"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    }

    func testALeftoverStagingFolderIsStartedAfresh() throws {
        try FileManager.default.createDirectory(at: RecipeFolder.presets(in: root.appending(path: "Records.staging")), withIntermediateDirectories: true)
        try Data("half".utf8).write(to: RecipeFolder.presets(in: root.appending(path: "Records.staging")).appending(path: "half.lcpreset"))
        try write("a.lcpreset", id: "lt.a")
        try index(1, ["a.lcpreset"])
        XCTAssertEqual(try RecipeFolder.refresh(from: folder, into: records), 0)
        XCTAssertEqual(try local(), ["a.lcpreset"])
    }

    func testBundledPresetsCarryTheirGroup() {
        XCTAssertFalse(RecipeFolder.bundled().isEmpty)
        XCTAssertTrue(RecipeFolder.bundled().allSatisfy { $0.group == "Examples" })
    }

    func testUnreadableFolderThrows() {
        XCTAssertThrowsError(try RecipeFolder.refresh(from: root.appending(path: "Missing"), into: records))
    }

    func testBookmarkResolves() throws {
        XCTAssertEqual(RecipeFolder.resolve(defaults: defaults), .none)
        let folder = root.appending(path: "Recipes")
        try RecipeFolder.saveBookmark(for: folder, defaults: defaults)
        guard case .folder(let url) = RecipeFolder.resolve(defaults: defaults) else { return XCTFail("did not resolve") }
        XCTAssertEqual(url.resolvingSymlinksInPath().path, folder.resolvingSymlinksInPath().path)
    }

    func testUnresolvableBookmarkIsDroppedAndAsksAgain() async {
        defaults.set(Data("garbage".utf8), forKey: RecipeFolder.bookmarkKey)
        XCTAssertEqual(RecipeFolder.resolve(defaults: defaults), .stale)
        XCTAssertNil(defaults.data(forKey: RecipeFolder.bookmarkKey))

        defaults.set(Data("garbage".utf8), forKey: RecipeFolder.bookmarkKey)
        let listing = await RecipeFolder.load(defaults: defaults, records: records)
        XCTAssertNotNil(listing.error)
        XCTAssertEqual(listing.presets.count, RecipeFolder.bundled().count)
    }

    func testLoadUsesTheMacsPresetsSaysWhatIsWaitingAndFallsBackWhenThereIsNoIndex() async throws {
        try RecipeFolder.saveBookmark(for: folder, defaults: defaults)
        try write("a.lcpreset", id: "lt.a")
        let none = await RecipeFolder.load(defaults: defaults, records: records)
        XCTAssertEqual(none.source, "Bundled", "no index.json yet: the Mac has not copied its presets")
        XCTAssertEqual(none.pending, 0)
        XCTAssertNotNil(none.error)

        try index(1, ["a.lcpreset"])
        let listing = await RecipeFolder.load(defaults: defaults, records: records)
        XCTAssertEqual(listing.presets.map(\.id), ["lt.a"])
        XCTAssertEqual(listing.source, "1 preset, from \(folder.pathComponents.suffix(2).joined(separator: "/"))")
        XCTAssertNil(listing.error)

        try index(2, ["a.lcpreset", "b.lcpreset"], shas: ["b.lcpreset": "not-there-yet"])
        let waiting = await RecipeFolder.load(defaults: defaults, records: records)
        XCTAssertEqual(waiting.presets.map(\.id), ["lt.a"])
        XCTAssertEqual(waiting.pending, 1)
        XCTAssertTrue(waiting.source.hasSuffix(", 1 waiting for iCloud"), waiting.source)
    }
}
