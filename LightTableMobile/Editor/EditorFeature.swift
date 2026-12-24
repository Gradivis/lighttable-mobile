import ComposableArchitecture
import CoreGraphics
import Foundation
import LightTableKit

/// A picture for the screen; equality is by identity so it can sit in `State`.
struct Frame: Equatable, @unchecked Sendable {
    let id = UUID()
    let image: CGImage
    /// The crop tool's picture: the whole oriented photo, unturned.
    var noCrop = false
    static func == (lhs: Frame, rhs: Frame) -> Bool { lhs.id == rhs.id }
}

/// The editor: the engine renders a 2048 px proxy (a 1024 px draft while a slider is held), the recipe is persisted to
/// `edit.json`, and export renders once at full size through the engine.
@Reducer
struct EditorFeature {
    enum ExportKind: String, CaseIterable, Equatable, Sendable {
        case jpeg = "JPEG", png = "PNG"

        var format: ExportRequest.Format { self == .jpeg ? .jpeg : .png }
    }

    /// The bottom tool strip, in order.
    enum Tool: CaseIterable, Equatable {
        case presets, adjust, crop, heal, info

        var title: String {
            switch self {
            case .presets: "Presets"
            case .adjust: "Adjust"
            case .crop: "Crop"
            case .heal: "Heal"
            case .info: "Info"
            }
        }

        var symbol: String {
            switch self {
            case .presets: "wand.and.stars"
            case .adjust: "slider.horizontal.3"
            case .crop: "crop"
            case .heal: "bandage"
            case .info: "info.circle"
            }
        }
    }

    /// Where the crop tool was opened from: X puts all of it back.
    struct CropEntry: Equatable {
        let recipe: EditRecipe
        let undoCount: Int
        let redoStack: [EditRecipe]
        let tool: Tool?
    }

    struct ExportResult: Equatable, Sendable {
        let url: URL
        let megapixels: Double
    }

    /// What to do with the rendered file once it exists.
    enum ExportPurpose: Equatable, Sendable { case renderOnly, photos, share, files }

    struct ExportFile: Identifiable, Equatable {
        let id = UUID()
        let url: URL
    }

    struct Toast: Equatable, Identifiable {
        let id = UUID()
        var message: String
        var isError: Bool
        var offersSettings = false
    }

    static let proxyEdge = 2048
    static let draftEdge = 1024
    static let tileEdge = 160
    static let healSizes: ClosedRange<Double> = 0.005...0.1
    static let healSizeDefault = 0.02
    /// The Presets strip's slot for "no preset"; preset ids are never empty.
    static let originalSlot = ""

    /// What tapping a preset (nil = Original) makes of `recipe`; a preset tile shows exactly this.
    static func tapped(_ recipe: EditRecipe, preset: String?) -> EditRecipe {
        var next = recipe
        next.presetID = preset
        next.presetAmount = 100
        next.values = [:]
        return next
    }

    /// A region render the view is waiting for; a result that is not the wanted one is dropped.
    struct RegionWant: Equatable, Sendable {
        let request: RegionRequest
        let draft: Bool
        /// The crop tool's uncropped picture is another picture: a tile of one never stands over the other.
        var noCrop = false
    }

    /// The one sharp window kept while zoomed past the proxy (16 MB at most).
    struct Tile: Equatable {
        let frame: Frame
        let request: RegionRequest
        let draft: Bool
    }

    @ObservableState
    struct State: Equatable {
        let item: PhotoItem
        var recipe = EditRecipe.empty
        var undoStack: [EditRecipe] = []
        var redoStack: [EditRecipe] = []
        var dragStart: EditRecipe?
        var presets: [EditPreset] = []
        var recipeSource = ""
        var recipeError: String?
        var recipeRetries = 0
        /// The engine's value for every control at the last proxy render (what a slider shows until the user moves it).
        var controls: [String: Double] = [:]
        var frame: Frame?
        var original: Frame?
        var tool: Tool? = .adjust
        var exportKind: ExportKind = .jpeg
        var exportedURL: URL?
        var exportMegapixels = 0.0
        var toast: Toast?
        var sharing: ExportFile?
        var filing: ExportFile?
        var errorMessage: String?
        var isExporting = false
        var viewport = Viewport.fit
        var photoLongEdge = 0
        var photoInfo: [ImageIOCodec.InfoRow] = []
        /// The read-only limited-edition line from the Mac's register; nil when there is nothing to show.
        var edition: String?
        var wantedRegion: RegionWant?
        var tile: Tile?
        /// Before/after: a tap latches the original on, holding shows it only while held.
        var compareLatched = false
        var compareHeld = false
        var fullScreen = false
        /// The Presets category tab; nil is All.
        var presetGroup: String?
        /// Rendered tiles by slot (preset id, or `originalSlot`), for the open Presets strip only.
        var presetTiles: [String: Frame] = [:]
        /// Tiles on screen still to render, oldest first; one renders at a time.
        var presetTileQueue: [String] = []
        var presetTileInFlight: String?
        /// Set while the crop tool is open.
        var cropEntry: CropEntry?
        var cropGrid = true
        /// HEAL-M: the next spot's radius, as a fraction of the photo's long edge (the engine allows 0.001...0.25).
        var healSize = EditorFeature.healSizeDefault
        /// A `spot.add` on its way; taps wait for it, so each lands on the recipe it was made for.
        var healing = false
        /// The spot a tap picked (an index into `recipe.spots`): a drag moves it and Size resizes it.
        var selectedSpot: Int?

        /// Category tabs after All, from each preset's group, in listing order.
        var presetGroups: [String] {
            var seen = Set<String>()
            return presets.map(\.group).filter { seen.insert($0).inserted }
        }

        var shownPresets: [EditPreset] {
            guard let presetGroup else { return presets }
            return presets.filter { $0.group == presetGroup }
        }

        var showsOriginal: Bool { compareLatched || compareHeld }

        /// The crop tool draws the whole photo; everywhere else the engine crops.
        var noCrop: Bool { tool == .crop }

        /// The developed picture's long edge at full size: the photo's, less what the crop cuts away.
        var outputLongEdge: Int { noCrop ? photoLongEdge : croppedLongEdge }

        /// The cropped picture's long edge at full size (the photo's when there is no crop or no preview to measure).
        var croppedLongEdge: Int {
            guard let crop = recipe.crop, let original, original.image.height > 0 else { return photoLongEdge }
            return crop.outputLongEdge(sourceLongEdge: photoLongEdge, sourceAspect: Double(original.image.width) / Double(original.image.height))
        }

        mutating func apply(_ listing: RecipeListing) {
            presets = listing.presets
            recipeSource = listing.source == "Bundled" ? "" : listing.source
            recipeError = listing.error
        }

        func value(of control: AdjustControl) -> Double {
            recipe.values[control.id] ?? controls[control.id] ?? control.fallback
        }
    }

    enum Action {
        case task
        case prepared(EditRecipe, RecipeListing, Frame?)
        case recipesLoaded(RecipeListing)
        case editionLoaded(String)
        case recipeFolderPicked(Result<URL, any Error>)
        case toolTapped(Tool)
        case presetTapped(String?)
        case presetGroupTapped(String?)
        case presetTileAppeared(String)
        case presetTileDisappeared(String)
        case presetTileRendered(String, Frame?)
        case sliderChanged(String, Double)
        case presetAmountChanged(Int)
        case sliderReleased
        /// A crop gesture (drag, straighten) opened: everything until it ends is one undo step.
        case cropGestureBegan
        case cropGestureEnded
        /// The state before the gesture comes back, no undo step.
        case cropGestureCancelled
        /// The engine's framing after a crop command: part of an open gesture, or one undo step of its own. `spots`, when
        /// given, are the spots after it (a turn turns them).
        case cropChanged(EditRecipe.Crop, inGesture: Bool, spots: [EditRecipe.Spot]? = nil)
        /// A tap on the edited picture with Heal open, at 0...1 of its width and height.
        case healTapped(CGPoint)
        /// The next spot's size, or the selected spot's while one is picked (released with `sliderReleased`).
        case healSizeChanged(Double)
        /// A drag of the selected spot, from where it began to where the finger is now, in picture units.
        case healSpotDragged(from: CGPoint, to: CGPoint)
        case healSpotDragEnded
        case healRemoveAllTapped
        /// The engine's answer to a `spot.add` made on `basis`.
        case healed(Result<EditRecipe, any Error>, basis: EditRecipe)
        /// The check circle: the crop stays and the tool closes.
        case cropDoneTapped
        /// X: the photo goes back to how it was when the tool opened, and so does the undo history.
        case cropCancelTapped
        case cropGridTapped
        /// Drops this control's own value so it goes back to the preset's (or the engine's neutral).
        case sliderReset(String)
        case resetTapped
        case undoTapped
        case redoTapped
        case rendered(Frame, controls: [String: Double]?)
        case renderFailed(String)
        case viewportChanged(Viewport)
        case tileRendered(Frame, RegionWant)
        case compareTapped
        case compareHoldChanged(Bool)
        case fullScreenTapped
        case fullScreenClosed
        case exportKindChanged(ExportKind)
        case exportTapped
        case exportRequested(ExportKind, ExportPurpose)
        case exported(Result<ExportResult, any Error>, ExportPurpose)
        case exportReady(ExportPurpose)
        case saved(Result<PhotoSaver.Receipt, any Error>)
        case toastDismissed(UUID)
        case sheetDismissed
        case closeTapped
    }

    private enum CancelID { case render, region, toast, recipes, tiles }

    @Dependency(\.dismiss) var dismiss
    @Dependency(\.engine) var engine
    @Dependency(\.photoSaver) var photoSaver
    @Dependency(\.diagnosticsLog) var diagnosticsLog
    @Dependency(\.continuousClock) var clock
    @Dependency(\.thumbnailCache) var thumbnailCache
    @Dependency(\.editions) var editions

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                let item = state.item
                return .merge(
                    .run { send in
                        let presets = await engine.presets()
                        let recipe = EditRecipe.load(from: item.sidecarURL)
                        let original = try? await PreviewLoader.image(item.originalURL, maxPixels: Self.proxyEdge, engine: engine)
                        await send(.prepared(recipe, presets, original.map { Frame(image: $0) }))
                    },
                    .run { [editions] send in
                        if let line = await editions.line(item.originalURL) { await send(.editionLoaded(line)) }
                    }
                )

            case let .editionLoaded(line):
                state.edition = line
                return .none

            case let .prepared(recipe, listing, original):
                state.recipe = recipe
                state.apply(listing)
                state.original = original
                state.photoLongEdge = ImageIOCodec.longEdge(of: state.item.originalURL)
                state.photoInfo = ImageIOCodec.infoRows(of: state.item.originalURL)
                return render(state, .proxy(Self.proxyEdge))

            case .toolTapped(let tool):
                let before = state.tool
                state.selectedSpot = nil
                state.tool = state.tool == tool ? nil : tool
                let tiles = state.tool == .presets ? reloadRecipes(&state) : stopTiles(&state)
                guard (before == .crop) != (state.tool == .crop) else { return tiles }
                // Opening the crop tool remembers where from; leaving it by any other way than X keeps the crop.
                state.cropEntry = state.tool == .crop
                    ? CropEntry(recipe: state.recipe, undoCount: state.undoStack.count, redoStack: state.redoStack, tool: before)
                    : nil
                return .merge(tiles, cropToolSwitched(&state))

            case .cropDoneTapped:
                guard let entry = state.cropEntry else { return .none }
                state.cropEntry = nil
                state.tool = entry.tool
                return cropToolSwitched(&state)

            case .cropCancelTapped:
                guard let entry = state.cropEntry else { return .none }
                state.cropEntry = nil
                state.tool = entry.tool
                state.dragStart = nil
                let changed = state.recipe != entry.recipe
                state.recipe = entry.recipe
                state.undoStack = Array(state.undoStack.prefix(entry.undoCount))
                state.redoStack = entry.redoStack
                return changed ? .merge(persist(state), cropToolSwitched(&state)) : cropToolSwitched(&state)

            case .cropGridTapped:
                state.cropGrid.toggle()
                return .none

            case let .recipesLoaded(listing):
                state.apply(listing)
                guard listing.pending > 0, state.recipeRetries < 10 else { return .none }
                state.recipeRetries += 1
                return .run { send in
                    try await clock.sleep(for: .seconds(2))
                    await send(.recipesLoaded(await engine.presets()))
                }
                .cancellable(id: CancelID.recipes, cancelInFlight: true)

            case .recipeFolderPicked(.success(let folder)):
                let scoped = folder.startAccessingSecurityScopedResource()
                defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
                do { try RecipeFolder.saveBookmark(for: folder) } catch { state.recipeError = "Could not remember that folder." }
                return reloadRecipes(&state)

            case .recipeFolderPicked(.failure):
                state.recipeError = "Could not open that folder."
                return .none

            case .presetTapped(let id):
                guard state.recipe.presetID != id || !state.recipe.values.isEmpty else { return .none }
                return commit(&state) { $0 = Self.tapped($0, preset: id) }

            case .presetGroupTapped(let group):
                state.presetGroup = group
                return .none

            case .presetTileAppeared(let slot):
                guard state.tool == .presets, state.presetTiles[slot] == nil, state.presetTileInFlight != slot,
                      !state.presetTileQueue.contains(slot) else { return .none }
                if let cached = thumbnailCache[tileKey(state, slot)] {
                    state.presetTiles[slot] = cached
                    return .none
                }
                state.presetTileQueue.append(slot)
                return nextTile(&state)

            case .presetTileDisappeared(let slot):
                state.presetTileQueue.removeAll { $0 == slot }
                return .none

            case let .presetTileRendered(slot, frame):
                guard state.presetTileInFlight == slot else { return .none }
                state.presetTileInFlight = nil
                if let frame { state.presetTiles[slot] = frame }
                return nextTile(&state)

            case let .sliderChanged(id, value):
                if state.dragStart == nil { state.dragStart = state.recipe }
                state.recipe.values[id] = value
                state.exportedURL = nil
                state.wantedRegion = nil
                return .merge(render(state, .draft(Self.draftEdge)), zoomRegion(&state))

            case .presetAmountChanged(let amount):
                guard state.recipe.presetID != nil else { return .none }
                if state.dragStart == nil { state.dragStart = state.recipe }
                state.recipe.presetAmount = min(max(amount, 0), 200)
                state.exportedURL = nil
                state.wantedRegion = nil
                return .merge(render(state, .draft(Self.draftEdge)), zoomRegion(&state))

            case .cropGestureBegan:
                if state.dragStart == nil { state.dragStart = state.recipe }
                return .none

            case .cropGestureCancelled:
                guard let start = state.dragStart else { return .none }
                state.dragStart = nil
                // A gesture only moves the frame or the angle, which the crop tool's picture does not show: no render.
                state.recipe = start
                return .none

            case let .cropChanged(crop, inGesture, spots):
                guard inGesture, state.dragStart != nil else {
                    return commit(&state) {
                        $0.crop = crop
                        if let spots { $0.spots = spots }
                    }
                }
                state.recipe.crop = crop
                if let spots { state.recipe.spots = spots }
                state.exportedURL = nil
                return .none

            case let .healTapped(point):
                guard state.tool == .heal, !state.healing, !state.showsOriginal, let original = state.original else { return .none }
                let size = CGSize(width: original.image.width, height: original.image.height)
                if let hit = HealMapping.hit(point, spots: state.recipe.spots ?? [], crop: state.recipe.crop, source: size) {
                    state.selectedSpot = hit
                    return .none
                }
                guard state.selectedSpot == nil else {
                    state.selectedSpot = nil
                    return .none
                }
                guard let spot = HealMapping.spot(fromPicture: point, crop: state.recipe.crop, source: size) else { return .none }
                state.healing = true
                let basis = state.recipe
                let source = state.item.originalURL
                let params = #"{"mode":"heal","points":[[\#(spot.x),\#(spot.y)]],"size":\#(state.healSize)}"#
                return .run { [engine] send in
                    await send(.healed(Result { try await engine.perform(source, basis, "spot.add", params) }, basis: basis))
                }

            case let .healSizeChanged(size):
                let size = min(max(size, Self.healSizes.lowerBound), Self.healSizes.upperBound)
                guard let index = state.selectedSpot, state.recipe.spots?.indices.contains(index) == true else {
                    state.healSize = size
                    return .none
                }
                if state.dragStart == nil { state.dragStart = state.recipe }
                state.recipe.spots?[index].size = size
                state.exportedURL = nil
                return render(state, .draft(Self.draftEdge))

            case let .healSpotDragged(from, to):
                guard let index = state.selectedSpot, let original = state.original,
                      let start = (state.dragStart ?? state.recipe).spots, start.indices.contains(index) else { return .none }
                let size = CGSize(width: original.image.width, height: original.image.height)
                let crop = state.recipe.crop
                guard let a = HealMapping.spot(fromPicture: from, crop: crop, source: size),
                      let b = HealMapping.spot(fromPicture: to, crop: crop, source: size) else { return .none }
                if state.dragStart == nil { state.dragStart = state.recipe }
                let (dx, dy) = (Double(b.x - a.x), Double(b.y - a.y))
                state.recipe.spots?[index].points = start[index].points.map { [min(max($0[0] + dx, 0), 1), min(max($0[1] + dy, 0), 1)] }
                state.exportedURL = nil
                return render(state, .draft(Self.draftEdge))

            case .healRemoveAllTapped:
                guard state.recipe.spots?.isEmpty == false else { return .none }
                state.selectedSpot = nil
                return commit(&state) { $0.spots = [] }

            case let .healed(.success(next), basis):
                state.healing = false
                guard state.recipe == basis else { return .none }
                return commit(&state) { $0.spots = next.spots }

            case let .healed(.failure(error), _):
                state.healing = false
                diagnosticsLog.record("spot.add failed: \(error)")
                state.errorMessage = "Could not heal there: \(error.localizedDescription)"
                return .none

            case .sliderReleased, .cropGestureEnded, .healSpotDragEnded:
                guard let start = state.dragStart else { return .none }
                state.dragStart = nil
                if start != state.recipe {
                    state.undoStack.append(start)
                    state.redoStack = []
                }
                return .merge(persist(state), render(state, .proxy(Self.proxyEdge)))

            case let .sliderReset(id):
                return commit(&state) { $0.values[id] = nil }

            case .resetTapped:
                state.selectedSpot = nil
                return commit(&state) { $0 = .empty }

            case .undoTapped:
                guard let previous = state.undoStack.popLast() else { return .none }
                state.selectedSpot = nil
                state.redoStack.append(state.recipe)
                state.recipe = previous
                state.exportedURL = nil
                return .merge(persist(state), render(state, .proxy(Self.proxyEdge)))

            case .redoTapped:
                guard let next = state.redoStack.popLast() else { return .none }
                state.selectedSpot = nil
                state.undoStack.append(state.recipe)
                state.recipe = next
                state.exportedURL = nil
                return .merge(persist(state), render(state, .proxy(Self.proxyEdge)))

            case let .rendered(frame, controls):
                state.frame = frame
                guard let controls else { return .none }
                state.controls = controls
                // A settled proxy means the recipe or the photo changed: the sharp window is out of date.
                state.tile = nil
                state.wantedRegion = nil
                return zoomRegion(&state)

            case .renderFailed(let message):
                state.errorMessage = message
                state.wantedRegion = nil
                return .none

            case .viewportChanged(let viewport):
                guard viewport != state.viewport else { return .none }
                state.viewport = viewport
                return zoomRegion(&state)

            case let .tileRendered(frame, want):
                guard state.wantedRegion == want else { return .none }
                state.tile = Tile(frame: frame, request: want.request, draft: want.draft)
                return .none

            case .compareTapped:
                state.compareLatched.toggle()
                return .none

            case .compareHoldChanged(let held):
                state.compareHeld = held
                return .none

            case .fullScreenTapped:
                return setFullScreen(&state, true)

            case .fullScreenClosed:
                return setFullScreen(&state, false)

            case .exportKindChanged(let kind):
                state.exportKind = kind
                state.exportedURL = nil
                return .none

            case .exportTapped:
                return .send(.exportRequested(state.exportKind, .renderOnly))

            case let .exportRequested(kind, purpose):
                if state.exportKind != kind {
                    state.exportKind = kind
                    state.exportedURL = nil
                }
                state.errorMessage = nil
                if let url = state.exportedURL, FileManager.default.fileExists(atPath: url.path) {
                    return .send(.exportReady(purpose))
                }
                state.exportedURL = nil
                state.isExporting = true
                let source = state.item.originalURL
                let recipe = state.recipe
                let format = kind.format
                let available = engine.availableMemory()
                return .run { [engine, diagnosticsLog] send in
                    await send(.exported(Result {
                        let name = source.deletingLastPathComponent().lastPathComponent
                        diagnosticsLog.record("export start: \(name), source long edge \(ImageIOCodec.longEdge(of: source)), \(format.fileExtension), strips, spots \(recipe.spots?.count ?? 0), crop \(recipe.crop == nil ? "no" : "yes"), available \(available / 1_000_000) MB")
                        let folder = URL.temporaryDirectory.appending(path: "Export", directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let target = folder.appending(path: "Export-\(name).\(format.fileExtension)")
                        // The engine never replaces a file; the last export of this photo is ours to drop.
                        try? FileManager.default.removeItem(at: target)
                        let peak = PeakMemory()
                        await engine.trim()
                        diagnosticsLog.record("export: engine trimmed, rendering")
                        let file = try await engine.export(source, recipe, ExportRequest(format: format, target: target))
                        let reading = peak.stop()
                        diagnosticsLog.record("export end: \(file.width)x\(file.height) written, peak footprint \(reading.peakMB) MB, lowest available \(reading.lowestAvailableMB.map { "\($0) MB" } ?? "unknown")")
                        return ExportResult(url: file.url, megapixels: Double(file.width * file.height) / 1_000_000)
                    }, purpose))
                }

            case let .exported(.success(result), purpose):
                state.exportedURL = result.url
                state.exportMegapixels = result.megapixels
                return .send(.exportReady(purpose))

            case let .exported(.failure(error), _):
                state.isExporting = false
                diagnosticsLog.record("Export failed: \(error)")
                return showToast(&state, "Export failed: \(error.localizedDescription)", isError: true)

            case let .exportReady(purpose):
                guard let url = state.exportedURL else { return .none }
                switch purpose {
                case .renderOnly:
                    state.isExporting = false
                    return .none
                case .share:
                    state.isExporting = false
                    state.sharing = ExportFile(url: url)
                    return .none
                case .files:
                    state.isExporting = false
                    state.filing = ExportFile(url: url)
                    return .none
                case .photos:
                    state.isExporting = true
                    return .run { [photoSaver] send in
                        await send(.saved(Result { try await photoSaver.save(url) }))
                    }
                }

            case .saved(.success(let receipt)):
                state.isExporting = false
                diagnosticsLog.record("Saved to Photos: \(receipt.assetID) (\(receipt.verified.map { $0 ? "verified" : "NOT found" } ?? "not checkable with add-only access"))")
                let mp = state.exportMegapixels
                let size = String(format: mp < 10 ? "%.1f" : "%.0f", mp)
                return showToast(&state, "Saved to Photos, \(size) MP \(state.exportKind.rawValue)", isError: false)

            case .saved(.failure(let error)):
                state.isExporting = false
                diagnosticsLog.record("Save to Photos failed: \(error.localizedDescription)")
                let denied = (error as? PhotoSaver.SaveError) == .accessDenied
                return showToast(&state, "Not saved: \(error.localizedDescription)", isError: true, offersSettings: denied)

            case .toastDismissed(let id):
                if state.toast?.id == id { state.toast = nil }
                return .none

            case .sheetDismissed:
                state.sharing = nil
                state.filing = nil
                return .none

            case .closeTapped:
                return .merge(stopTiles(&state), .run { _ in await dismiss() })
            }
        }
    }

    private func reloadRecipes(_ state: inout State) -> Effect<Action> {
        state.recipeRetries = 0
        return .run { [engine] send in await send(.recipesLoaded(await engine.presets())) }
            .cancellable(id: CancelID.recipes, cancelInFlight: true)
    }

    private func tileKey(_ state: State, _ slot: String) -> ThumbnailCache.Key {
        ThumbnailCache.Key(photo: state.item.id, recipe: Self.tapped(state.recipe, preset: slot == Self.originalSlot ? nil : slot))
    }

    /// Renders the oldest waiting tile, unless one is already rendering; each finished tile starts the next.
    private func nextTile(_ state: inout State) -> Effect<Action> {
        guard state.presetTileInFlight == nil, !state.presetTileQueue.isEmpty else { return .none }
        let slot = state.presetTileQueue.removeFirst()
        state.presetTileInFlight = slot
        let key = tileKey(state, slot)
        let source = state.item.originalURL
        return .run { [engine, thumbnailCache, diagnosticsLog] send in
            let started = ContinuousClock.now
            do {
                let image = try await engine.thumbnail(source, key.recipe, Self.tileEdge)
                let frame = Frame(image: image)
                thumbnailCache.insert(frame, for: key)
                let ms = Int((started.duration(to: .now) / .milliseconds(1)).rounded())
                diagnosticsLog.record("preset tile \(slot.isEmpty ? "original" : slot): \(image.width)x\(image.height) in \(ms) ms, cached \(thumbnailCache.count), available \(engine.availableMemory() / 1_000_000) MB")
                await send(.presetTileRendered(slot, frame))
            } catch is CancellationError {
            } catch {
                diagnosticsLog.record("preset tile \(slot) failed: \(error)")
                await send(.presetTileRendered(slot, nil))
            }
        }
        .cancellable(id: CancelID.tiles, cancelInFlight: true)
    }

    /// The strip closed or the photo is going away: nothing more renders, and the tiles fall back to the cache.
    private func stopTiles(_ state: inout State) -> Effect<Action> {
        state.presetTileQueue = []
        state.presetTileInFlight = nil
        state.presetTiles = [:]
        return .cancel(id: CancelID.tiles)
    }

    private func showToast(_ state: inout State, _ message: String, isError: Bool, offersSettings: Bool = false) -> Effect<Action> {
        let toast = Toast(message: message, isError: isError, offersSettings: offersSettings)
        state.toast = toast
        return .run { [clock] send in
            try await clock.sleep(for: .seconds(isError ? 7 : 3.5))
            await send(.toastDismissed(toast.id))
        }
        .cancellable(id: CancelID.toast, cancelInFlight: true)
    }

    /// A committed change: undoable, saved, and rendered at proxy quality.
    private func commit(_ state: inout State, _ change: (inout EditRecipe) -> Void) -> Effect<Action> {
        var next = state.recipe
        change(&next)
        guard next != state.recipe else { return .none }
        state.undoStack.append(state.recipe)
        state.redoStack = []
        state.recipe = next
        state.exportedURL = nil
        return .merge(persist(state), render(state, .proxy(Self.proxyEdge)))
    }

    private func persist(_ state: State) -> Effect<Action> {
        let recipe = state.recipe
        let sidecar = state.item.sidecarURL
        return .run { send in
            do { try recipe.save(to: sidecar) } catch { await send(.renderFailed("Could not save the edit: \(error.localizedDescription)")) }
        }
    }

    /// Each screen starts at fit: the other one's zoom and sharp window do not carry over.
    private func setFullScreen(_ state: inout State, _ on: Bool) -> Effect<Action> {
        state.fullScreen = on
        state.viewport = .fit
        state.tile = nil
        state.wantedRegion = nil
        return .cancel(id: CancelID.region)
    }

    /// The crop tool opened or closed: the picture changes between the whole photo and the cropped one, so it starts at
    /// fit with no zoomed tile, and renders again.
    private func cropToolSwitched(_ state: inout State) -> Effect<Action> {
        state.viewport = .fit
        state.tile = nil
        state.wantedRegion = nil
        return .merge(.cancel(id: CancelID.region), render(state, .proxy(Self.proxyEdge)))
    }

    /// While zoomed past the proxy, renders what is on screen at 1:1 (a draft while moving, full quality once settled).
    /// A newer request cancels the one in flight and the host drops any it had not started.
    private func zoomRegion(_ state: inout State) -> Effect<Action> {
        func stop(_ state: inout State) -> Effect<Action> {
            state.tile = nil
            state.wantedRegion = nil
            return .cancel(id: CancelID.region)
        }
        guard state.viewport.pastProxy, let frame = state.frame else { return stop(&state) }
        if state.photoLongEdge == 0 { state.photoLongEdge = ImageIOCodec.longEdge(of: state.item.originalURL) }
        let photo = ZoomMath.photoSize(longEdge: state.outputLongEdge, frameWidth: frame.image.width, frameHeight: frame.image.height)
        guard let request = ZoomMath.region(visible: state.viewport.visible, photo: photo) else { return stop(&state) }
        let want = RegionWant(request: request, draft: state.viewport.moving || state.dragStart != nil, noCrop: state.noCrop)
        guard state.wantedRegion != want else { return .none }
        state.wantedRegion = want
        let source = state.item.originalURL
        let recipe = state.recipe
        return .run { [engine] send in
            do {
                let result = try await engine.renderRegion(source, recipe, request, want.draft, want.noCrop)
                await send(.tileRendered(Frame(image: result.image), want))
            } catch is CancellationError {
            } catch {
                await send(.renderFailed(error.localizedDescription))
            }
        }
        .cancellable(id: CancelID.region, cancelInFlight: true)
    }

    /// The newest render wins: a new one cancels the one in flight, and the host drops any it had not started.
    private func render(_ state: State, _ quality: EngineClient.Quality) -> Effect<Action> {
        let source = state.item.originalURL
        let recipe = state.recipe
        let isDraft: Bool = if case .draft = quality { true } else { false }
        let noCrop = state.noCrop
        return .run { [engine] send in
            do {
                let result = try await engine.render(source, recipe, quality, noCrop)
                await send(.rendered(Frame(image: result.image, noCrop: noCrop), controls: isDraft ? nil : result.controls))
            } catch is CancellationError {
            } catch {
                await send(.renderFailed(error.localizedDescription))
            }
        }
        .cancellable(id: CancelID.render, cancelInFlight: true)
    }
}

extension EditPreset {
    /// PN1: the name the strip shows, without the family in front ("Meadow - Cool" in Meadow shows "Cool"); the family is
    /// the tab. Display only: the file, the stored name and the id keep the whole name.
    var shownName: String {
        let whole = name.trimmingCharacters(in: .whitespaces)
        guard !group.isEmpty, let family = whole.range(of: group, options: [.anchored, .caseInsensitive]) else { return name }
        let rest = whole[family.upperBound...].drop(while: \.isWhitespace)
        guard let separator = rest.first, "-–—:|".contains(separator) else { return name }
        let shown = rest.dropFirst().trimmingCharacters(in: .whitespaces)
        return shown.isEmpty ? name : shown
    }
}
