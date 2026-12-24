import ComposableArchitecture
import DesignKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Bindable var store: StoreOf<LibraryFeature>
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showsFiles = false
    @State private var showsPhotoPicker = false
    @State private var showsDiagnostics = false
    @State private var showsCollage = false

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: Theme.Space.xxs)]

    var body: some View {
        NavigationStack {
            ScrollView {
                if store.items.isEmpty && store.pending.isEmpty {
                    emptyState
                } else {
                    LazyVGrid(columns: columns, spacing: Theme.Space.xxs) {
                        ForEach(store.pending) { PendingTile(pending: $0) }
                        ForEach(store.items) { item in
                            Button { store.send(.photoTapped(item)) } label: {
                                ThumbnailView(item: item, stamp: store.thumbnailStamps[item.id] ?? 0)
                                    .overlay(alignment: .bottomTrailing) {
                                        if store.isSelecting { SelectMark(isSelected: store.selection.contains(item.id)) }
                                    }
                            }
                                .buttonStyle(.glitch)
                                .accessibilityAddTraits(store.selection.contains(item.id) ? .isSelected : [])
                                .contextMenu {
                                    Button("Delete", systemImage: "trash", role: .destructive) { store.send(.deleteTapped(item)) }
                                }
                        }
                    }
                    .padding(Theme.Space.xxs)
                }
            }
            .background { AppBackdrop().ignoresSafeArea() }
            // The Select bar needs the whole bottom edge; beside the tab bar its label was squeezed to nothing.
            .toolbar(store.isSelecting ? .hidden : .visible, for: .tabBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("LightTable")
                        .font(Theme.Typeface.headline)
                        .foregroundStyle(Theme.Ink.primary)
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { showsDiagnostics = true }
                        .labelStyle(.iconOnly)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if store.isSelecting {
                        Button("Cancel") { store.send(.cancelSelectTapped) }
                    } else {
                        Button("Select") { store.send(.selectTapped) }
                            .disabled(store.items.isEmpty)
                    }
                    Menu {
                        Button("Photos", systemImage: "photo.on.rectangle") { showsPhotoPicker = true }
                        Button("Files", systemImage: "folder") { showsFiles = true }
                        Button("Collage", systemImage: "rectangle.split.2x1") { showsCollage = true }
                            .disabled(store.items.count < 2)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(store.isSelecting)
                }
                if store.isSelecting {
                    ToolbarItem(placement: .bottomBar) {
                        Text(store.selection.isEmpty ? "Tap photos to select" : "\(store.selection.count) selected")
                            .font(Theme.Typeface.body)
                            .foregroundStyle(Theme.Ink.secondary)
                            .fixedSize()
                    }
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        Button("Delete", systemImage: "trash", role: .destructive) { store.send(.deleteSelectedTapped) }
                            .disabled(store.selection.isEmpty)
                    }
                }
            }
            .photosPicker(isPresented: $showsPhotoPicker, selection: $pickerItems, matching: .images, preferredItemEncoding: .current, photoLibrary: .shared())
            .fileImporter(isPresented: $showsFiles, allowedContentTypes: PhotoLibrary.supportedTypes, allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { store.send(.enqueue(urls.map(ImportSource.file))) }
            }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                store.send(.enqueue(items.map(Self.source)))
                pickerItems = []
            }
            .alert("Import failed", isPresented: Binding(get: { store.importError != nil }, set: { _ in store.send(.dismissError) })) {
                Button("OK") {}
            } message: {
                Text(store.importError ?? "")
            }
            .alert(LibraryFeature.confirmTitle(count: store.selection.count),
                   isPresented: Binding(get: { store.confirmingDelete }, set: { if !$0 { store.send(.deleteConfirmDismissed) } })) {
                Button("Delete", role: .destructive) { store.send(.confirmDeleteSelected) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The originals in Photos are not touched.")
            }
            .alert("Delete failed", isPresented: Binding(get: { store.deleteError != nil }, set: { _ in store.send(.dismissDeleteError) })) {
                Button("OK") {}
            } message: {
                Text(store.deleteError ?? "")
            }
            .sheet(isPresented: $showsDiagnostics) { DiagnosticsView() }
            .sheet(isPresented: $showsCollage) { CollageView(items: store.items) }
            .task { store.send(.onAppear) }
            .fullScreenCover(item: $store.scope(state: \.editor, action: \.editor)) { editor in
                EditorView(store: editor)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Space.s) {
            Image(systemName: "photo.badge.plus").font(.system(size: 40)).foregroundStyle(Theme.Ink.secondary)
            Text("No photos yet").font(Theme.Typeface.headline).foregroundStyle(Theme.Ink.primary)
            Text("Import JPEG, HEIC or RAW from Photos or Files.")
                .font(Theme.Typeface.body).foregroundStyle(Theme.Ink.secondary).multilineTextAlignment(.center)
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity)
        .glassPanel()
        .padding(Theme.Space.m)
    }

    private static func source(_ item: PhotosPickerItem) -> ImportSource {
        ImportSource(consumesFile: true) {
            do {
                guard let file = try await item.loadTransferable(type: PickedFile.self) else { throw PickLoadError.nothing }
                return file.url
            } catch let error as PickLoadError {
                throw error
            } catch {
                throw PickLoadError.failed(error.localizedDescription)
            }
        }
    }
}

enum PickLoadError: LocalizedError {
    case nothing
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .nothing: "Photos returned nothing for one picked item."
        case .failed(let message): "Could not load a picked photo: \(message)"
        }
    }
}

/// The picked item as a file copy in the temp folder; PhotosPicker hands over a short-lived file, so it is copied out.
/// RAF1: the camera RAW first when the asset has one (a RAW+JPEG or RAW-only asset), else the image Photos shows.
struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .rawImage, importing: copy)
        FileRepresentation(importedContentType: .image, importing: copy)
    }

    private static func copy(_ received: ReceivedTransferredFile) throws -> PickedFile {
        let ext = received.file.pathExtension.isEmpty ? "jpg" : received.file.pathExtension
        let copy = URL.temporaryDirectory.appending(path: "pick-" + UUID().uuidString + "." + ext)
        try FileManager.default.copyItem(at: received.file, to: copy)
        return PickedFile(url: copy)
    }
}

struct ThumbnailView: View {
    let item: PhotoItem
    let stamp: Int
    @State private var image: CGImage?
    @Dependency(\.engine) private var engine

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Theme.Grey.g2.color
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            // The fill image overflows the square and clipping does not trim hit-testing: without this a tap near a
            // tile's edge landed on its neighbour.
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            .task(id: "\(item.id)-\(stamp)") {
                // The small JPEG made at import; photos from before that (or a RAW import that failed) take the slow path.
                if let small = await Task.detached(operation: { ImageIOCodec.thumbnail(item.gridThumbnailURL, maxPixels: 360) }).value {
                    image = small
                } else {
                    image = await FallbackThumbnails.shared.image(item.originalURL, engine: engine)
                }
            }
    }
}

/// Photos with no grid thumbnail are rendered through the engine one at a time, so a scroll never runs many full renders at once.
actor FallbackThumbnails {
    static let shared = FallbackThumbnails()
    private var tail: Task<Void, Never>?

    func image(_ url: URL, engine: EngineClient) async -> CGImage? {
        await serially { try? await PreviewLoader.image(url, maxPixels: 360, engine: engine) }
    }

    func serially<T: Sendable>(_ work: @escaping @Sendable () async -> T?) async -> T? {
        let previous = tail
        let task = Task { () -> T? in
            await previous?.value
            return Task.isCancelled ? nil : await work()
        }
        tail = Task { _ = await task.value }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}

/// The tick on a tile in Select mode: an empty ring until it is chosen.
struct SelectMark: View {
    let isSelected: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.3))
            .shadow(radius: 2)
            .padding(Theme.Space.xxs)
    }
}

/// Stands in for a photo that is still being imported.
struct PendingTile: View {
    let pending: PendingImport

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                Theme.Grey.g2.color
                ProgressView().tint(Theme.Ink.secondary).opacity(pending.stage == .importing ? 1 : 0.5)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            .accessibilityLabel("Importing photo")
    }
}
