import ComposableArchitecture
import Foundation

/// The photo's limited-edition line, read from the Mac's edition register: `editions.json`, which the Mac copies into
/// the bookmarked Recipes folder (`<iCloud>/Photos/LightTable/Recipes/`, the only folder the bookmark is sure to
/// cover) and also mirrors to `Settings/` beside it, read only when Recipes has none.
///
/// Source of truth is the Mac app: `LightTable/Model/Editions.swift` (`EditionFile`, `EditionRules`, `EditionWords`) and
/// `EditionSale.swift` (`EditionLine`); shape in its This is a read-only copy of only what the
/// line needs. Nothing is ever written. A missing, unreadable, newer or still-downloading file, a photo whose original
/// bytes don't hash to a key in it, or one with no print holding a place: no line.
enum EditionRegister {
    static let fileName = "editions.json"
    static let version = 1
    static let settingsName = "Settings"

    // Mirrors EditionRules/WebshopEdition: one edition of 7 across all sizes, AP 1 to 3.
    static let publicPrints = 7
    static let artistProofs = 3

    private struct File: Decodable {
        var editions: [String: Edition]
    }

    private struct Edition: Decodable {
        var prints: [Print]?
    }

    private struct Print: Decodable {
        var id: String?
        var kind: String?
        var state: String?

        /// As the Mac reads it: a missing kind is a public print, a missing state sold, and an unknown state holds its place.
        var resolvedKind: String { kind.flatMap { $0.isEmpty ? nil : $0 } ?? "public" }
        var resolvedState: String { state.flatMap { $0.isEmpty ? nil : $0 } ?? "sold" }
        var isActive: Bool { !["returned", "cancelled"].contains(resolvedState) }
    }

    /// The line for the photo whose original's content sha256 is `hash`, or nil.
    static func line(data: Data, hash: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        switch object["version"] {
        case nil: break
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID() && number.intValue <= version: break
        default: return nil
        }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        let prints = (file.editions[hash]?.prints ?? []).filter { !($0.id ?? "").isEmpty && $0.isActive }
        let held = prints.filter { $0.resolvedKind == "public" }
        let proofs = prints.filter { $0.resolvedKind == "ap" }.count
        guard !held.isEmpty || proofs > 0 else { return nil }
        // Wording copied from the Mac's EditionWords (placeholder there too, for the user to confirm).
        var parts: [String]
        if held.count >= publicPrints {
            parts = ["Edition sold out (\(publicPrints) of \(publicPrints))"]
        } else {
            let sold = held.filter { $0.resolvedState == "sold" }.count
            parts = ["Edition: \(sold) of \(publicPrints) sold"]
            if held.count > sold { parts.append("\(held.count - sold) reserved or held") }
        }
        if proofs > 0 { parts.append("\(proofs) of \(artistProofs) AP") }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// Reads `file` (only once iCloud has it downloaded) and keys it by the sha256 of `original`'s bytes, the same
    /// content hash the Mac records at ingest (an import whose bytes differ from the camera file simply matches nothing).
    static func line(file: URL, original: URL) -> String? {
        guard arrived(file), let data = coordinatedData(file),
              let bytes = try? Data(contentsOf: original, options: .mappedIfSafe) else { return nil }
        return line(data: data, hash: RecipeFolder.sha256(bytes))
    }

    /// Live: `editions.json` in the bookmarked Recipes folder, else `Settings/editions.json` beside it.
    static func line(for original: URL, defaults: UserDefaults = .standard) -> String? {
        guard case .folder(let recipes) = RecipeFolder.resolve(defaults: defaults) else { return nil }
        let scoped = recipes.startAccessingSecurityScopedResource()
        defer { if scoped { recipes.stopAccessingSecurityScopedResource() } }
        return file(inRecipes: recipes).flatMap { line(file: $0, original: original) }
    }

    /// The first copy that has arrived: Recipes' own, then the Settings one beside it; nil when neither has.
    static func file(inRecipes recipes: URL) -> URL? {
        [recipes.appending(path: fileName), recipes.deletingLastPathComponent().appending(path: settingsName).appending(path: fileName)]
            .first(where: arrived)
    }

    /// Downloaded and current; never asks iCloud for it (the Mac's copy arrives on its own, and lag is fine).
    private static func arrived(_ url: URL) -> Bool {
        let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
        return status == .current || (status == nil && FileManager.default.fileExists(atPath: url.path))
    }

    private static func coordinatedData(_ url: URL) -> Data? {
        var data: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { data = try? Data(contentsOf: $0) }
        return data
    }
}

struct EditionClient: Sendable {
    var line: @Sendable (_ original: URL) async -> String?
}

extension EditionClient: DependencyKey {
    static let liveValue = EditionClient { original in EditionRegister.line(for: original) }
    static let testValue = EditionClient { _ in nil }
}

extension DependencyValues {
    var editions: EditionClient {
        get { self[EditionClient.self] }
        set { self[EditionClient.self] = newValue }
    }
}
