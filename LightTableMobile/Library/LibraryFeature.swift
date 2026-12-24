import ComposableArchitecture
import Foundation

extension PhotoLibrary: DependencyKey {
    static let liveValue = PhotoLibrary.live
    static var testValue: PhotoLibrary {
        PhotoLibrary(root: URL.temporaryDirectory.appending(path: "ltm-test-" + UUID().uuidString, directoryHint: .isDirectory))
    }
}

extension DependencyValues {
    var photoLibrary: PhotoLibrary {
        get { self[PhotoLibrary.self] }
        set { self[PhotoLibrary.self] = newValue }
    }
}

/// One photo waiting to be imported. `load` hands back a local file (for the Photos picker that is the slow export from
/// the Photos library); a `consumesFile` source is our own temp copy, so it is moved into the library, not copied again.
struct ImportSource: Equatable, Sendable, Identifiable {
    let id: UUID
    var consumesFile: Bool
    var load: @Sendable () async throws -> URL

    init(id: UUID = UUID(), consumesFile: Bool = false, load: @escaping @Sendable () async throws -> URL) {
        self.id = id
        self.consumesFile = consumesFile
        self.load = load
    }

    static func file(_ url: URL) -> ImportSource { ImportSource(load: { url }) }
    static func == (lhs: ImportSource, rhs: ImportSource) -> Bool { lhs.id == rhs.id && lhs.consumesFile == rhs.consumesFile }
}

/// The grid tile shown from the moment of the pick until the real photo replaces it.
struct PendingImport: Equatable, Identifiable {
    enum Stage: Equatable { case waiting, importing }
    let id: UUID
    var stage: Stage = .waiting
}

@Reducer
struct LibraryFeature {
    @ObservableState
    struct State: Equatable {
        var items: [PhotoItem] = []
        var importError: String?
        var pending: [PendingImport] = []
        var queue: [ImportSource] = []
        var activeImports = 0
        var isSelecting = false
        var selection: Set<PhotoItem.ID> = []
        var confirmingDelete = false
        var deleteError: String?
        @Presents var editor: EditorFeature.State?
        /// Bumped when a photo's edited thumbnail is written or removed, so its grid tile reloads.
        var thumbnailStamps: [UUID: Int] = [:]
        /// The import that "Open with LightTable" brought in; the editor opens on it once it lands.
        var openOnImport: UUID?
    }

    enum Action {
        case onAppear
        case enqueue([ImportSource])
        case openIncoming([ImportSource])
        case importFinished(UUID, Result<PhotoItem, any Error>)
        case photoTapped(PhotoItem)
        case deleteTapped(PhotoItem)
        case dismissError
        case selectTapped
        case cancelSelectTapped
        case deleteSelectedTapped
        case deleteConfirmDismissed
        case confirmDeleteSelected
        case dismissDeleteError
        case editor(PresentationAction<EditorFeature.Action>)
        case editedThumbnailChanged(UUID)
    }

    var maxConcurrentImports = 2

    @Dependency(\.photoLibrary) var library
    @Dependency(\.engine) var engine
    @Dependency(\.diagnosticsLog) var diagnosticsLog

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .onAppear:
                state.items = library.items()
                return .none
            case .enqueue(let sources):
                return enqueue(sources, into: &state)
            case .openIncoming(let sources):
                guard let first = sources.first else { return .none }
                state.openOnImport = first.id
                return enqueue(sources, into: &state)
            case let .importFinished(id, result):
                state.activeImports -= 1
                state.pending.removeAll { $0.id == id }
                state.items = library.items()
                if id == state.openOnImport {
                    state.openOnImport = nil
                    // An editor already open is left alone: replacing it would skip its close (edited thumbnail).
                    if case .success(let item) = result, state.editor == nil { state.editor = EditorFeature.State(item: item) }
                }
                if case .failure(let error) = result {
                    state.importError = [state.importError, error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
                }
                return startQueued(&state)
            case .photoTapped(let item) where state.isSelecting:
                if state.selection.remove(item.id) == nil { state.selection.insert(item.id) }
                return .none
            case .photoTapped(let item):
                state.editor = EditorFeature.State(item: item)
                return .none
            case .deleteTapped(let item):
                try? library.delete(item)
                state.items = library.items()
                return .none
            case .dismissError:
                state.importError = nil
                return .none
            case .selectTapped:
                state.isSelecting = true
                return .none
            case .cancelSelectTapped:
                state.isSelecting = false
                state.selection = []
                return .none
            case .deleteSelectedTapped:
                if !state.selection.isEmpty { state.confirmingDelete = true }
                return .none
            case .deleteConfirmDismissed:
                state.confirmingDelete = false
                return .none
            case .confirmDeleteSelected:
                var failed = 0
                for item in state.items where state.selection.contains(item.id) {
                    do { try library.delete(item) } catch { failed += 1 }
                }
                state.confirmingDelete = false
                state.isSelecting = false
                state.selection = []
                state.items = library.items()
                if failed > 0 { state.deleteError = "\(Self.photos(failed)) could not be deleted." }
                return .none
            case .dismissDeleteError:
                state.deleteError = nil
                return .none
            case .editor(.presented(.closeTapped)):
                guard let editor = state.editor else { return .none }
                let item = editor.item
                let recipe = editor.recipe
                return .run { [library, engine, diagnosticsLog] send in
                    if await Self.refreshEditedThumbnail(item, recipe: recipe, library: library, engine: engine, log: diagnosticsLog) {
                        await send(.editedThumbnailChanged(item.id))
                    }
                }
            case .editedThumbnailChanged(let id):
                state.thumbnailStamps[id, default: 0] += 1
                return .none
            case .editor:
                return .none
            }
        }
        .ifLet(\.$editor, action: \.editor) { EditorFeature() }
    }

    /// Runs here, not in the editor, so closing is instant and dismissal does not cancel the render.
    /// True when `thumb-edit.jpg` was written or removed.
    static func refreshEditedThumbnail(_ item: PhotoItem, recipe: EditRecipe, library: PhotoLibrary, engine: EngineClient, log: DiagnosticsLog) async -> Bool {
        if recipe == .empty {
            guard FileManager.default.fileExists(atPath: item.editedThumbnailURL.path) else { return false }
            library.removeEditedThumbnail(for: item)
            return true
        }
        guard !library.editedThumbnailIsCurrent(for: item) else { return false }
        do {
            let image = try await engine.thumbnail(item.originalURL, recipe, PhotoLibrary.thumbnailPixels)
            try library.storeEditedThumbnail(image, for: item)
            return true
        } catch {
            log.record("edited thumbnail failed: \(error)")
            return false
        }
    }

    static func confirmTitle(count: Int) -> String { "Delete \(photos(count)) from LightTable?" }

    private static func photos(_ count: Int) -> String { count == 1 ? "1 photo" : "\(count) photos" }

    private func enqueue(_ sources: [ImportSource], into state: inout State) -> Effect<Action> {
        state.pending += sources.map { PendingImport(id: $0.id) }
        state.queue += sources
        return startQueued(&state)
    }

    private func startQueued(_ state: inout State) -> Effect<Action> {
        var effects: [Effect<Action>] = []
        while state.activeImports < maxConcurrentImports, !state.queue.isEmpty {
            let source = state.queue.removeFirst()
            state.activeImports += 1
            if let index = state.pending.firstIndex(where: { $0.id == source.id }) { state.pending[index].stage = .importing }
            effects.append(.run { [library, engine, diagnosticsLog] send in
                let result: Result<PhotoItem, any Error>
                do { result = .success(try await Self.process(source, library: library, engine: engine, log: diagnosticsLog)) }
                catch { result = .failure(error) }
                await send(.importFinished(source.id, result))
            })
        }
        return .merge(effects)
    }

    /// Off the main actor (a `.run` effect): load, copy or move, thumbnail, with each stage timed into Diagnostics.
    /// The engine catalogue import is not done here; the engine imports a photo on its first render in the editor.
    /// Only a RAW that ImageIO cannot read needs the engine now, for its thumbnail.
    static func process(_ source: ImportSource, library: PhotoLibrary, engine: EngineClient, log: DiagnosticsLog) async throws -> PhotoItem {
        let clock = ContinuousClock()
        func ms(_ d: Duration) -> Int { Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000) }

        var picked: URL?
        defer { if source.consumesFile, let picked { try? FileManager.default.removeItem(at: picked) } }

        let loadStart = clock.now
        let url = try await source.load()
        picked = url
        let pickMS = ms(clock.now - loadStart)

        let copyStart = clock.now
        let item = try library.importFile(at: url, consuming: source.consumesFile)
        let copyMS = ms(clock.now - copyStart)

        let thumbStart = clock.now
        var engineMS = 0
        if !library.makeThumbnail(for: item) {
            let engineStart = clock.now
            if let render = try? await engine.render(item.originalURL, .empty, .full(maxEdge: PhotoLibrary.thumbnailPixels), false) {
                library.storeThumbnail(render.image, for: item)
            }
            engineMS = ms(clock.now - engineStart)
        }
        let thumbMS = ms(clock.now - thumbStart) - engineMS

        let size = ImageIOCodec.dimensions(of: item.originalURL)
        let ext = (item.originalName as NSString).pathExtension.uppercased()
        log.record("import \(size.width)x\(size.height) \(ext): pick \(pickMS) ms, copy \(copyMS) ms, thumb \(thumbMS) ms, engine \(engineMS) ms")
        return item
    }
}
