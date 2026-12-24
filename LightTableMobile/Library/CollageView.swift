import CollageKit
import ComposableArchitecture
import DesignKit
import SwiftUI

/// Pick two photos, then arrange them: layout, canvas, background, border, and per cell a drag to pan its photo and a pinch to zoom it.
struct CollageView: View {
    @State private var store: StoreOf<CollageFeature>
    @Environment(\.dismiss) private var dismiss

    init(items: [PhotoItem]) {
        _store = State(initialValue: Store(initialState: CollageFeature.State(items: items)) { CollageFeature() })
    }

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: Theme.Grid.spacing)]

    var body: some View {
        NavigationStack {
            Group {
                if store.images.count == 2 { arrange } else { pick }
            }
            .background { AppBackdrop().ignoresSafeArea() }
            .navigationTitle("Collage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if store.images.isEmpty {
                        Button("Cancel") { dismiss() }
                    } else {
                        Button("Back") { store.send(.backTapped) }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if store.images.isEmpty {
                        Button("Next") { store.send(.nextTapped) }.disabled(store.picked.count != 2 || store.isLoading)
                    } else if store.isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { store.send(.saveTapped) }
                    }
                }
            }
            .alert(store.message ?? "", isPresented: Binding(get: { store.message != nil }, set: { _ in store.send(.messageDismissed) })) {
                Button("OK") {}
            }
        }
    }

    private var pick: some View {
        ScrollView {
            Text(store.picked.count == 2 ? "2 selected" : "Choose 2 photos")
                .font(Theme.Typeface.body)
                .foregroundStyle(Theme.Ink.secondary)
                .padding(.top, Theme.Space.xxs)
            LazyVGrid(columns: columns, spacing: Theme.Grid.spacing) {
                ForEach(store.items) { item in
                    Button { store.send(.photoTapped(item)) } label: {
                        ThumbnailView(item: item, stamp: 0)
                            .overlay(alignment: .bottomTrailing) { SelectMark(isSelected: store.picked.contains(item.id)) }
                    }
                    .buttonStyle(.glitch)
                    .accessibilityAddTraits(store.picked.contains(item.id) ? .isSelected : [])
                }
            }
            .padding(Theme.Grid.inset)
        }
        .overlay {
            if store.isLoading {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.35))
            }
        }
    }

    private var arrange: some View {
        VStack(spacing: Theme.Space.xs) {
            CollagePreview(store: store)
                .frame(maxHeight: .infinity)
            VStack(spacing: Theme.Space.xs) {
                Picker("Layout", selection: $store.collage.layout) {
                    Text("Side by side").tag(Collage.Layout.sideBySide)
                    Text("Stacked").tag(Collage.Layout.stacked)
                }
                Picker("Canvas", selection: $store.collage.canvas) {
                    Text("4:5").tag(Collage.Canvas.portrait)
                    Text("1:1").tag(Collage.Canvas.square)
                    Text("9:16").tag(Collage.Canvas.story)
                }
                Picker("Background", selection: $store.collage.background) {
                    Text("Black").tag(Collage.Background.black)
                    Text("White").tag(Collage.Background.white)
                }
                Toggle("Border", isOn: $store.collage.border)
                    .font(Theme.Typeface.body)
            }
            .pickerStyle(.segmented)
            .padding(Theme.Space.xs)
            .glassPanel()
        }
        .padding(.horizontal, Theme.Space.xxs)
        .padding(.bottom, Theme.Space.xs)
    }
}

/// The collage as it will be saved, re-rendered off the main thread on every change; dragging a cell pans its photo, pinching zooms it.
private struct CollagePreview: View {
    let store: StoreOf<CollageFeature>
    @State private var rendered: CGImage?
    @State private var drag: (cell: Int, start: CGPoint)?
    @State private var pinch: (cell: Int, start: Double)?

    var body: some View {
        let collage = store.collage
        let size = collage.canvas.size
        GeometryReader { proxy in
            let fit = min(proxy.size.width / CGFloat(size.width), proxy.size.height / CGFloat(size.height))
            let shown = CGSize(width: CGFloat(size.width) * fit, height: CGFloat(size.height) * fit)
            ZStack {
                if let rendered {
                    Image(decorative: rendered, scale: 1).resizable()
                } else {
                    Theme.Grey.g2.color
                }
            }
            .frame(width: shown.width, height: shown.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { value in
                    guard pinch == nil else { return }
                    let canvasPoint = CGPoint(x: value.startLocation.x / fit, y: value.startLocation.y / fit)
                    if drag == nil, let cell = collage.cellIndex(at: canvasPoint) {
                        drag = (cell, collage.offsets[cell])
                    }
                    guard let drag, store.images.indices.contains(drag.cell) else { return }
                    let image = store.images[drag.cell]
                    let offset = CollageFeature.pan(from: drag.start,
                                                    by: CGSize(width: value.translation.width / fit, height: value.translation.height / fit),
                                                    imageSize: CGSize(width: image.width, height: image.height),
                                                    cell: collage.cells[drag.cell], zoom: collage.zooms[drag.cell])
                    store.send(.panned(cell: drag.cell, offset: offset))
                }
                .onEnded { _ in drag = nil })
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    if pinch == nil {
                        let canvasPoint = CGPoint(x: value.startAnchor.x * shown.width / fit, y: value.startAnchor.y * shown.height / fit)
                        guard let cell = collage.cellIndex(at: canvasPoint) else { return }
                        pinch = (cell, collage.zooms[cell])
                    }
                    guard let pinch else { return }
                    store.send(.zoomed(cell: pinch.cell, zoom: CollageFeature.zoom(from: pinch.start, magnification: value.magnification)))
                }
                .onEnded { _ in pinch = nil })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: collage) {
            let images = store.images
            let render = Task.detached(priority: .userInitiated) { CollageFeature.preview(collage, images: images) }
            let image = await withTaskCancellationHandler { await render.value } onCancel: { render.cancel() }
            if !Task.isCancelled { rendered = image ?? rendered }
        }
        .accessibilityLabel("Collage preview. Drag a photo to move it in its frame, pinch to zoom it.")
    }
}
