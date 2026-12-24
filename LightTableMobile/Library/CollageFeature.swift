import CollageKit
import ComposableArchitecture
import CoreGraphics
import Foundation

/// COL1b: two library photos into one collage, saved to Photos. The layout core is CollageKit (shared with the Mac later).
@Reducer
struct CollageFeature {
    @ObservableState
    struct State: Equatable {
        var items: [PhotoItem]
        /// In tap order: the first fills the left (or top) cell.
        var picked: [PhotoItem.ID] = []
        var collage = Collage()
        /// The two pictures being arranged; empty while picking.
        var images: [CGImage] = []
        var isLoading = false
        var isSaving = false
        var message: String?
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case photoTapped(PhotoItem)
        case nextTapped
        case imagesLoaded(Result<[CGImage], any Error>)
        case backTapped
        case panned(cell: Int, offset: CGPoint)
        case zoomed(cell: Int, zoom: Double)
        case saveTapped
        case saved(Result<PhotoSaver.Receipt, any Error>)
        case messageDismissed
    }

    /// Enough for the tallest cell (a landscape photo in a 9:16 side-by-side cell needs 2880 across) without a 40 MP render.
    static let sourceMaxEdge = 2880

    /// The on-screen preview: half the canvas, and nothing is drawn once the task has been cancelled (a newer drag superseded it).
    static func preview(_ collage: Collage, images: [CGImage]) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let size = collage.canvas.size
        return collage.render(images, longEdge: max(size.width, size.height) / 2)
    }

    @Dependency(\.engine) var engine
    @Dependency(\.photoSaver) var photoSaver
    @Dependency(\.diagnosticsLog) var diagnosticsLog

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding:
                return .none
            case .photoTapped(let item):
                if let index = state.picked.firstIndex(of: item.id) {
                    state.picked.remove(at: index)
                } else if state.picked.count < 2 {
                    state.picked.append(item.id)
                }
                return .none
            case .nextTapped:
                let items = state.picked.compactMap { id in state.items.first { $0.id == id } }
                guard items.count == 2, !state.isLoading else { return .none }
                state.isLoading = true
                return .run { [engine, diagnosticsLog] send in
                    await send(.imagesLoaded(Result {
                        var images: [CGImage] = []
                        for item in items {
                            images.append(try await Self.sourceImage(item, engine: engine, log: diagnosticsLog))
                            await engine.trim()
                        }
                        return images
                    }))
                }
            case .imagesLoaded(.success(let images)):
                state.isLoading = false
                state.images = images
                state.collage.offsets = [.zero, .zero]
                state.collage.zooms = [1, 1]
                return .none
            case .imagesLoaded(.failure(let error)):
                state.isLoading = false
                diagnosticsLog.record("collage load failed: \(error)")
                state.message = "Could not open a photo: \(error.localizedDescription)"
                return .none
            case .backTapped:
                state.images = []
                return .none
            case let .panned(cell, offset):
                guard state.collage.offsets.indices.contains(cell) else { return .none }
                state.collage.offsets[cell] = offset
                return .none
            case let .zoomed(cell, zoom):
                guard state.collage.zooms.indices.contains(cell) else { return .none }
                state.collage.zooms[cell] = min(max(zoom, 1), CollageCell.maxZoom)
                return .none
            case .saveTapped:
                guard state.images.count == 2, !state.isSaving else { return .none }
                state.isSaving = true
                let collage = state.collage
                let images = state.images
                return .run { [photoSaver] send in
                    await send(.saved(Result {
                        let file = try Self.write(collage, images: images)
                        defer { try? FileManager.default.removeItem(at: file) }
                        return try await photoSaver.save(file)
                    }))
                }
            case .saved(.success(let receipt)):
                state.isSaving = false
                diagnosticsLog.record("Collage saved to Photos: \(receipt.assetID)")
                state.message = "Saved to Photos"
                return .none
            case .saved(.failure(let error)):
                state.isSaving = false
                diagnosticsLog.record("Collage save failed: \(error.localizedDescription)")
                state.message = "Not saved: \(error.localizedDescription)"
                return .none
            case .messageDismissed:
                state.message = nil
                return .none
            }
        }
    }

    /// The edited version when the photo has an edit (the engine's render of its recipe), else the original.
    /// A preset this phone's engine does not know (an imported one not yet synced) is left out, not fatal: the collage
    /// gets the photo with the rest of its recipe.
    static func sourceImage(_ item: PhotoItem, engine: EngineClient, log: DiagnosticsLog) async throws -> CGImage {
        let recipe = EditRecipe.load(from: item.sidecarURL)
        if recipe == .empty {
            return try await PreviewLoader.image(item.originalURL, maxPixels: sourceMaxEdge, engine: engine)
        }
        do {
            return try await engine.render(item.originalURL, recipe, .full(maxEdge: sourceMaxEdge), false).image
        } catch where recipe.presetID != nil {
            log.record("collage: preset \(recipe.presetID ?? "") skipped for \(item.originalURL.lastPathComponent): \(error)")
            var rest = recipe
            rest.presetID = nil
            return try await engine.render(item.originalURL, rest, .full(maxEdge: sourceMaxEdge), false).image
        }
    }

    /// Renders and writes the JPEG to the temp Export folder; the caller removes it once Photos has its copy.
    static func write(_ collage: Collage, images: [CGImage]) throws -> URL {
        guard let image = collage.render(images) else { throw CollageError.cannotEncode }
        let folder = URL.temporaryDirectory.appending(path: "Export", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Date.now.formatted(.iso8601.year().month().day().dateSeparator(.omitted)
            .time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let file = folder.appending(path: "Collage-\(stamp).jpg")
        try Collage.writeJPEG(image, to: file)
        return file
    }

    /// The pan after dragging a cell's photo by `translation` canvas pixels from `start`: the photo follows the finger.
    /// An axis where the photo exactly fits its cell has nothing to pan and stays put.
    static func pan(from start: CGPoint, by translation: CGSize, imageSize: CGSize, cell: CGRect, zoom: Double = 1) -> CGPoint {
        let scale = max(cell.width / imageSize.width, cell.height / imageSize.height) * zoom
        let slackX = (imageSize.width * scale - cell.width) / 2
        let slackY = (imageSize.height * scale - cell.height) / 2
        func moved(_ value: CGFloat, _ delta: CGFloat, _ slack: CGFloat) -> CGFloat {
            slack < 0.5 ? value : min(max(value - delta / slack, -1), 1)
        }
        return CGPoint(x: moved(start.x, translation.width, slackX), y: moved(start.y, translation.height, slackY))
    }

    /// The zoom after a pinch of `magnification` from `start`; never below filling the cell.
    static func zoom(from start: Double, magnification: Double) -> Double {
        min(max(start * magnification, 1), CollageCell.maxZoom)
    }
}
