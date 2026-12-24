import ComposableArchitecture
import CoreGraphics
import XCTest
@testable import LightTableMobile

@MainActor
final class EditionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "ltm-edition-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private let sha = String(repeating: "ab", count: 32)

    private func register(_ prints: String, key: String? = nil, version: String = "1") -> Data {
        Data(#"{"version": \#(version), "future": {"x": 1}, "editions": {"\#(key ?? sha)": {"paths": ["/Volumes/a.raf"], "importedSold": {}, "prints": [\#(prints)]}}}"#.utf8)
    }

    // MARK: Wording (copied from the Mac's EditionLine and EditionWords)

    func testSoldReservedAndProofs() {
        let data = register("""
            {"id": "1", "kind": "public", "number": 1, "state": "sold", "channel": "marketplace", "unknownKey": true},
            {"id": "2", "kind": "public", "number": 2, "state": "sold"},
            {"id": "3", "kind": "public", "number": 3, "state": "reserved"},
            {"id": "4", "kind": "public", "number": 4, "state": "returned"},
            {"id": "5", "kind": "ap", "number": 1, "state": "held"}
            """)
        XCTAssertEqual(EditionRegister.line(data: data, hash: sha), "Edition: 2 of 7 sold \u{00B7} 1 reserved or held \u{00B7} 1 of 3 AP")
    }

    func testSoldOutCountsUnknownStatesAndMissingKindAsHeld() {
        let prints = (1...5).map { #"{"id": "p\#($0)", "number": \#($0)}"# } + [
            #"{"id": "p6", "kind": "public", "state": "consigned"}"#,
            #"{"id": "p7", "kind": "public", "state": "sold"}"#,
            #"{"id": "p8", "kind": "public", "state": "cancelled"}"#,
        ]
        XCTAssertEqual(EditionRegister.line(data: register(prints.joined(separator: ",")), hash: sha), "Edition sold out (7 of 7)")
    }

    func testProofsOnly() {
        XCTAssertEqual(EditionRegister.line(data: register(#"{"id": "a", "kind": "ap", "number": 2}"#), hash: sha),
                       "Edition: 0 of 7 sold \u{00B7} 1 of 3 AP")
    }

    // MARK: Show nothing rather than guess

    func testNothingForAnotherPhotoNoPrintsOrOnlyFreedPrints() {
        let data = register(#"{"id": "1", "state": "sold"}"#)
        XCTAssertNil(EditionRegister.line(data: data, hash: String(repeating: "cd", count: 32)))
        XCTAssertNil(EditionRegister.line(data: register(""), hash: sha))
        XCTAssertNil(EditionRegister.line(data: register(#"{"id": "1", "state": "returned"}"#), hash: sha))
        XCTAssertNil(EditionRegister.line(data: register(#"{"state": "sold"}"#), hash: sha), "a print needs an id")
    }

    func testNothingForNewerOrUnreadableFiles() {
        let sold = #"{"id": "1", "state": "sold"}"#
        XCTAssertNil(EditionRegister.line(data: register(sold, version: "2"), hash: sha))
        XCTAssertNil(EditionRegister.line(data: register(sold, version: #""one""#), hash: sha))
        XCTAssertNil(EditionRegister.line(data: Data("not json".utf8), hash: sha))
        XCTAssertNil(EditionRegister.line(data: Data(#"{"version": 1, "editions": []}"#.utf8), hash: sha))
        XCTAssertNotNil(EditionRegister.line(data: register(sold), hash: sha))
    }

    func testFileReadKeysByTheOriginalsContentHashAndNeverWrites() throws {
        let original = root.appending(path: "original.raf")
        try Data("camera bytes".utf8).write(to: original)
        let sha = RecipeFolder.sha256(try Data(contentsOf: original))
        let settings = root.appending(path: "Settings", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        let file = settings.appending(path: EditionRegister.fileName)

        XCTAssertNil(EditionRegister.line(file: file, original: original), "no editions.json: nothing")

        try register(#"{"id": "1", "state": "sold"}"#, key: sha).write(to: file)
        let before = try Data(contentsOf: file)
        XCTAssertEqual(EditionRegister.line(file: file, original: original), "Edition: 1 of 7 sold")
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: settings.path), [EditionRegister.fileName])

        try Data("edited".utf8).write(to: original)
        XCTAssertNil(EditionRegister.line(file: file, original: original), "another file's bytes: no match")
    }

    // MARK: Where the register is read (EDN1e-Mobile)

    func testRecipesCopyIsReadFirstThenSettings() throws {
        let fm = FileManager.default
        let recipes = root.appending(path: "LightTable/Recipes", directoryHint: .isDirectory)
        let settings = root.appending(path: "LightTable/Settings", directoryHint: .isDirectory)
        try fm.createDirectory(at: recipes, withIntermediateDirectories: true)
        XCTAssertNil(EditionRegister.file(inRecipes: recipes), "neither copy: nothing")

        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        try register(#"{"id": "1", "state": "sold"}"#).write(to: settings.appending(path: EditionRegister.fileName))
        XCTAssertEqual(EditionRegister.file(inRecipes: recipes)?.lastPathComponent, EditionRegister.fileName)
        XCTAssertEqual(EditionRegister.file(inRecipes: recipes)?.deletingLastPathComponent().lastPathComponent, "Settings")

        try register(#"{"id": "1", "state": "sold"}"#).write(to: recipes.appending(path: EditionRegister.fileName))
        XCTAssertEqual(EditionRegister.file(inRecipes: recipes)?.deletingLastPathComponent().lastPathComponent, "Recipes")
    }

    func testEditionsInRecipesIsNeverAPreset() throws {
        let fm = FileManager.default
        let recipes = root.appending(path: "Recipes", directoryHint: .isDirectory)
        let records = root.appending(path: "Local/Recipes", directoryHint: .isDirectory)
        try fm.createDirectory(at: recipes, withIntermediateDirectories: true)
        let preset = Data(#"{"format":"lightcraft.preset","version":1,"presets":[{"id":"Keep","name":"Keep","group":"","settings":{"light":{"exposure":0.1}}}]}"#.utf8)
        try preset.write(to: recipes.appending(path: "Keep.lcpreset"))
        let editions = register(#"{"id": "1", "state": "sold"}"#)
        try editions.write(to: recipes.appending(path: EditionRegister.fileName))
        // As the Mac writes it: only presets are listed; a stray editions.json entry is refused by name and kind.
        let index = """
            {"version": 1, "generation": 3, "files": [
              {"kind": "preset", "name": "Keep.lcpreset", "path": "Photos/LightTable/Recipes/Keep.lcpreset", "sha256": "\(RecipeFolder.sha256(preset))"},
              {"kind": "preset", "name": "editions.json", "sha256": "\(RecipeFolder.sha256(editions))"},
              {"kind": "settings", "name": "editions.json", "sha256": "\(RecipeFolder.sha256(editions))"}
            ]}
            """
        try Data(index.utf8).write(to: recipes.appending(path: RecipeFolder.indexName))

        XCTAssertEqual(try RecipeFolder.refresh(from: recipes, into: records), 0)
        XCTAssertEqual(RecipeFolder.Index(Data(index.utf8))?.presets.map(\.name), ["Keep.lcpreset"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: RecipeFolder.presets(in: records).path), ["Keep.lcpreset"])
    }

    // MARK: Editor

    func testEditorShowsTheLineFromTheClient() async throws {
        let item = try PhotoLibrary(root: root.appending(path: "Library")).importData(Self.jpeg(), fileExtension: "jpg")
        let store = TestStore(initialState: EditorFeature.State(item: item)) {
            EditorFeature()
        } withDependencies: {
            $0.editions.line = { url in url == item.originalURL ? "Edition sold out (7 of 7)" : nil }
        }
        store.exhaustivity = .off
        await store.send(.task)
        await store.receive(\.editionLoaded) { $0.edition = "Edition sold out (7 of 7)" }
        await store.skipReceivedActions()
    }

    func testEditorShowsNothingWithoutAnEdition() async throws {
        let item = try PhotoLibrary(root: root.appending(path: "Library")).importData(Self.jpeg(), fileExtension: "jpg")
        let store = TestStore(initialState: EditorFeature.State(item: item)) { EditorFeature() }
        store.exhaustivity = .off
        await store.send(.task)
        await store.receive(\.prepared)
        await store.skipReceivedActions()
        XCTAssertNil(store.state.edition)
    }

    private static func jpeg() throws -> Data {
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let url = URL.temporaryDirectory.appending(path: "edition-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try ImageIOCodec.write(context.makeImage()!, as: .jpeg(quality: 0.9), to: url)
        return try Data(contentsOf: url)
    }
}
