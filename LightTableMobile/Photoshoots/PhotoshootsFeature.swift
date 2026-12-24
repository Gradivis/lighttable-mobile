import ComposableArchitecture
import Foundation

/// MOBILE-SHOOTS: the Mac's photoshoots, read-only, by persona.
@Reducer
struct PhotoshootsFeature {
    @ObservableState
    struct State: Equatable {
        enum Access: Equatable {
            case unknown
            case needsFolder
            case moved
            /// The `.MobileMirror` folder.
            case ready(URL)
        }

        var access: Access = .unknown
        var index: MirrorIndex?
        var persona: MirrorIndex.Persona.ID?
        var isLoading = false
        var error: String?
        /// An incoming photo is held until the full-screen viewer has finished going away: presenting the editor's cover
        /// while this one is still dismissing can make UIKit drop the editor.
        var waitingForViewer = false
        @Presents var photoshoot: PhotoshootFeature.State?

        var shown: [PhotoshootSummary] { index?.photoshoots.filter { $0.persona == persona } ?? [] }
        var root: URL? { if case .ready(let url) = access { url } else { nil } }
    }

    enum Action {
        case onAppear
        case refresh
        case located(RecipeFolder.Resolution)
        case indexLoaded(Result<MirrorIndex, any Error>)
        case folderPicked(Result<URL, any Error>)
        case personaSelected(MirrorIndex.Persona.ID)
        case photoshootTapped(PhotoshootSummary)
        case closeViewerForIncoming
        case photoshoot(PresentationAction<PhotoshootFeature.Action>)
    }

    @Dependency(\.photoshootMirror) var mirror

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .onAppear, .refresh:
                state.isLoading = true
                return .run { [mirror] send in
                    let location = mirror.locate()
                    await send(.located(location))
                    guard case .folder(let root) = location else { return }
                    do {
                        await send(.indexLoaded(.success(try await mirror.index(root))))
                    } catch {
                        await send(.indexLoaded(.failure(error)))
                    }
                }

            case .located(let location):
                switch location {
                case .none:
                    state.access = .needsFolder
                    state.isLoading = false
                case .stale:
                    state.access = .moved
                    state.isLoading = false
                case .folder(let root):
                    state.access = .ready(root)
                }
                return .none

            case .indexLoaded(.success(let index)):
                state.isLoading = false
                state.error = nil
                state.index = index
                if !index.personas.contains(where: { $0.id == state.persona }) {
                    let used = Set(index.photoshoots.map(\.persona))
                    state.persona = (index.personas.first { used.contains($0.id) } ?? index.personas.first)?.id
                }
                return .none

            case .indexLoaded(.failure(let error)):
                state.isLoading = false
                state.error = (error as? MirrorError ?? .unreadable).errorDescription
                return .none

            case .folderPicked(.success(let folder)):
                do {
                    try mirror.remember(folder)
                } catch {
                    state.error = "Could not remember that folder."
                    return .none
                }
                return .send(.refresh)

            case .folderPicked(.failure):
                state.error = "Could not open that folder."
                return .none

            case .personaSelected(let id):
                state.persona = id
                return .none

            case .photoshootTapped(let summary):
                guard let root = state.root else { return .none }
                state.photoshoot = PhotoshootFeature.State(root: root, summary: summary)
                return .none

            case .closeViewerForIncoming:
                guard state.photoshoot?.viewer != nil else { return .none }
                state.waitingForViewer = true
                return .send(.photoshoot(.presented(.viewerClosed)))

            case .photoshoot(.presented(.viewerDismissed)), .photoshoot(.dismiss):
                state.waitingForViewer = false
                return .none

            case .photoshoot:
                return .none
            }
        }
        .ifLet(\.$photoshoot, action: \.photoshoot) { PhotoshootFeature() }
    }
}

/// One photoshoot's grid (Originals or Finals) and the full-screen viewer over it.
@Reducer
struct PhotoshootFeature {
    @ObservableState
    struct State: Equatable {
        enum Section: Equatable, CaseIterable { case finals, originals }

        let root: URL
        let summary: PhotoshootSummary
        var manifest: PhotoshootManifest?
        var section: Section
        /// The photo shown full screen, as an index into `photos`.
        var viewer: Int?
        var isLoading = false
        var error: String?

        init(root: URL, summary: PhotoshootSummary) {
            self.root = root
            self.summary = summary
            section = summary.finals > 0 ? .finals : .originals
        }

        var photos: [MirrorPhoto] {
            switch section {
            case .finals: manifest?.finals ?? []
            case .originals: manifest?.originals ?? []
            }
        }

        func url(for photo: MirrorPhoto) -> URL? {
            MirrorReader.folder(of: summary, in: root).flatMap { MirrorReader.file(photo.file, in: $0) }
        }
    }

    enum Action {
        case onAppear
        case manifestLoaded(Result<PhotoshootManifest, any Error>)
        case sectionChanged(State.Section)
        case photoTapped(Int)
        case viewerIndexChanged(Int)
        case viewerClosed
        /// The viewer's cover has finished its dismissal.
        case viewerDismissed
    }

    @Dependency(\.photoshootMirror) var mirror

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .onAppear:
                state.isLoading = true
                return .run { [mirror, root = state.root, summary = state.summary] send in
                    do {
                        await send(.manifestLoaded(.success(try await mirror.manifest(root, summary))))
                    } catch {
                        await send(.manifestLoaded(.failure(error)))
                    }
                }

            case .manifestLoaded(.success(let manifest)):
                let first = state.manifest == nil
                state.manifest = manifest
                state.isLoading = false
                state.error = nil
                // The index's counts chose the section before the manifest came; the manifest has the last word once.
                if first { state.section = manifest.finals.isEmpty ? .originals : .finals }
                return .none

            case .manifestLoaded(.failure(let error)):
                state.isLoading = false
                state.error = (error as? MirrorError ?? .unreadable).errorDescription
                return .none

            case .sectionChanged(let section):
                state.section = section
                state.viewer = nil
                return .none

            case .photoTapped(let index), .viewerIndexChanged(let index):
                guard state.photos.indices.contains(index) else { return .none }
                state.viewer = index
                return .none

            case .viewerClosed:
                state.viewer = nil
                return .none

            case .viewerDismissed:
                return .none
            }
        }
    }
}
