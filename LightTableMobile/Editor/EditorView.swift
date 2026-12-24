import ComposableArchitecture
import DesignKit
import LightTableKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct EditorView: View {
    @Bindable var store: StoreOf<EditorFeature>
    @State private var holdTask: Task<Void, Never>?
    @State private var holdBegan = false
    @State private var choosingRecipeFolder = false
    @State private var cropModel = CropToolModel()
    @State private var cropSession: MobileEditSession?
    @State private var straighten: StraightenDriver?
    @Environment(\.openURL) private var openURL

    private static func makeSession(_ store: StoreOf<EditorFeature>) -> MobileEditSession {
        @Dependency(\.engine) var engine
        return MobileEditSession(store: store, engine: engine)
    }

    var body: some View {
        ZStack {
            AppBackdrop().ignoresSafeArea()
            VStack(spacing: Theme.Space.xs) {
                topBar
                picture
                bottomPanel
            }
            .padding(.horizontal, Theme.Space.xxs)
            .padding(.vertical, Theme.Space.xs)
        }
        .overlay(alignment: .top) { toastBanner }
        .animation(.easeOut(duration: 0.2), value: store.toast)
        .fullScreenCover(isPresented: Binding(get: { store.fullScreen }, set: { if !$0 { store.send(.fullScreenClosed) } })) { fullScreenView }
        .sheet(item: Binding(get: { store.sharing }, set: { if $0 == nil { store.send(.sheetDismissed) } })) { file in
            ActivitySheet(url: file.url).presentationDetents([.medium, .large])
        }
        .sheet(item: Binding(get: { store.filing }, set: { if $0 == nil { store.send(.sheetDismissed) } })) { file in
            FileExportSheet(url: file.url)
        }
        .onAppear {
            guard cropSession == nil else { return }
            let session = Self.makeSession(store)
            cropSession = session
            straighten = StraightenDriver(session: session)
        }
        .task { await store.send(.task).finish() }
    }

    private var topBar: some View {
        HStack(spacing: Theme.Space.xs) {
            iconButton("chevron.backward") { store.send(.closeTapped) }.accessibilityLabel("Back")
            Spacer()
            iconButton("arrow.uturn.backward") { store.send(.undoTapped) }.disabled(store.undoStack.isEmpty).accessibilityLabel("Undo")
            iconButton("arrow.uturn.forward") { store.send(.redoTapped) }.disabled(store.redoStack.isEmpty).accessibilityLabel("Redo")
            exportControl
        }
        .foregroundStyle(Theme.Ink.primary)
    }

    private var exportControl: some View {
        Menu {
            Picker("Format", selection: $store.exportKind.sending(\.exportKindChanged)) {
                ForEach(EditorFeature.ExportKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Button("Save to Photos", systemImage: "photo.badge.arrow.down") { store.send(.exportRequested(store.exportKind, .photos)) }
            Button("Share", systemImage: "square.and.arrow.up") { store.send(.exportRequested(store.exportKind, .share)) }
            Button("Save to Files", systemImage: "folder") { store.send(.exportRequested(store.exportKind, .files)) }
        } label: {
            Image(systemName: store.isExporting ? "hourglass" : "square.and.arrow.up").frame(width: 44, height: 44)
        }
        .disabled(store.isExporting)
        .accessibilityLabel("Export")
        .darkGlassButton()
    }

    @ViewBuilder
    private var toastBanner: some View {
        if let toast = store.toast {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(toast.isError ? Theme.Status.error : Theme.Status.good)
                Text(toast.message).font(Theme.Typeface.label).foregroundStyle(Theme.Ink.primary)
                if toast.offersSettings {
                    Button("Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                        .font(Theme.Typeface.label)
                }
            }
            .padding(.horizontal, Theme.Space.m).padding(.vertical, Theme.Space.s)
            .glassPanel(in: Capsule())
            .padding(Theme.Space.m)
            .transition(.move(edge: .top).combined(with: .opacity))
            .onTapGesture { store.send(.toastDismissed(toast.id)) }
        }
    }

    private func zoomable(onTap: ((CGPoint) -> Void)? = nil, marks: [CGRect] = [], selectedMark: CGRect? = nil,
                          onDrag: ((CGPoint, CGPoint, Bool) -> Void)? = nil) -> some View {
        let shown = store.showsOriginal ? (store.original ?? store.frame) : store.frame
        let tile = store.showsOriginal ? nil : store.tile.map { (image: $0.frame.image, rect: $0.request.normalized) }
        return ZoomableImage(image: shown?.image, tile: tile, photoLongEdge: store.state.outputLongEdge, proxyEdge: EditorFeature.proxyEdge,
                             onViewport: { store.send(.viewportChanged($0)) }, onTap: onTap, marks: store.showsOriginal ? [] : marks,
                             selectedMark: store.showsOriginal ? nil : selectedMark, onDrag: onDrag)
            .overlay { if shown == nil { ProgressView() } }
    }

    @ViewBuilder
    private var picture: some View {
        if store.tool == .crop, let cropSession {
            CropCanvas(store: store, session: cropSession, model: cropModel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            editedPicture
        }
    }

    private var editedPicture: some View {
        let healing = store.tool == .heal
        let marks = healing ? spotMarks : []
        return zoomable(onTap: healing ? { store.send(.healTapped($0)) } : nil, marks: marks,
                        selectedMark: store.selectedSpot.flatMap { marks.indices.contains($0) ? marks[$0] : nil },
                        onDrag: healing ? { from, to, ended in
                            store.send(.healSpotDragged(from: from, to: to))
                            if ended { store.send(.healSpotDragEnded) }
                        } : nil)
            .id(store.fullScreen)
            .overlay(alignment: .top) { originalLabel }
            .overlay(alignment: .bottomLeading) { compareButton.padding(Theme.Space.s) }
            .overlay(alignment: .bottomTrailing) {
                iconButton("arrow.up.left.and.arrow.down.right") { store.send(.fullScreenTapped) }
                    .accessibilityLabel("Full screen").padding(Theme.Space.s)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            .accessibilityLabel("Photo. Pinch to zoom, double tap for 100 percent.")
    }

    @ViewBuilder
    private var originalLabel: some View {
        if store.showsOriginal {
            Text("ORIGINAL").font(Theme.Typeface.eyebrow).foregroundStyle(Theme.Ink.primary)
                .padding(.horizontal, Theme.Space.s).padding(.vertical, Theme.Space.xxs)
                .glassPanel(in: Capsule()).padding(Theme.Space.s).allowsHitTesting(false)
        }
    }

    /// Tap latches the original on or off; holding shows it only while held. One touch is one or the other: it is a hold
    /// once it has lasted 0.25 s, otherwise it is a tap on release.
    private var compareButton: some View {
        Image(systemName: "square.split.2x1").frame(width: 44, height: 44)
            .foregroundStyle(Theme.Ink.primary)
            .choiceGlass(store.showsOriginal, in: Circle())
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard holdTask == nil else { return }
                    holdTask = Task {
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        holdBegan = true
                        store.send(.compareHoldChanged(true))
                    }
                }
                .onEnded { _ in
                    holdTask?.cancel()
                    holdTask = nil
                    if holdBegan { store.send(.compareHoldChanged(false)) } else { store.send(.compareTapped) }
                    holdBegan = false
                })
            .accessibilityLabel("Before and after")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { store.send(.compareTapped) }
    }

    private var fullScreenView: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            zoomable(onTap: { _ in store.send(.fullScreenClosed) }).ignoresSafeArea()
            iconButton("xmark") { store.send(.fullScreenClosed) }
                .foregroundStyle(Theme.Ink.primary).accessibilityLabel("Close").padding(Theme.Space.m)
        }
        .overlay(alignment: .top) { originalLabel }
        .overlay(alignment: .bottomLeading) { compareButton.padding(Theme.Space.m) }
        .statusBarHidden()
    }

    private var bottomPanel: some View {
        VStack(spacing: Theme.Space.xs) {
            switch store.tool {
            case .presets: presetRow
            case .adjust: sliders
            case .info: info
            case .crop: cropControls
            case .heal: healControls
            case nil: EmptyView()
            }
            if let message = store.errorMessage {
                Text(message).font(Theme.Typeface.caption).foregroundStyle(Theme.Status.error)
            }
            if store.tool != nil { Theme.Glass.divider.frame(height: Theme.Glass.hairlineWidth) }
            toolStrip
        }
        .foregroundStyle(Theme.Ink.primary)
        .padding(Theme.Space.xs)
        .glassPanel(cornerRadius: Theme.Radius.small)
    }

    /// Every tool keeps its word and icon; the row scrolls sideways as tools are added.
    private var toolStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.xxs) {
                ForEach(EditorFeature.Tool.allCases, id: \.self) { toolButton($0) }
                Theme.Glass.divider.frame(width: Theme.Glass.hairlineWidth, height: 32).padding(.horizontal, Theme.Space.xxs)
                stripButton("Reset", "arrow.counterclockwise", active: false, enabled: store.recipe != .empty) { store.send(.resetTapped) }
            }
        }
    }

    private func toolButton(_ tool: EditorFeature.Tool) -> some View {
        stripButton(tool.title, tool.symbol, active: store.tool == tool, enabled: true) {
            guard store.tool == .crop else {
                store.send(.toolTapped(tool))
                return
            }
            // Leaving the crop tool keeps the crop: a drag still going ends where it is, first.
            Task {
                await settleCrop()
                store.send(.toolTapped(tool))
            }
        }
    }

    private func settleCrop() async {
        cropModel.close()
        if let cropSession { await cropModel.driver(for: cropSession).settled() }
        await straighten?.end()
    }

    /// X, the aspect choices and check on one row; rotate, flips, grid and reset under it.
    @ViewBuilder
    private var cropControls: some View {
        if let session = cropSession {
            let lock = CropFrame.shapeLock(of: session.document)
            VStack(spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.xxs) {
                    Button {
                        cropModel.driver(for: session).cancel()
                        straighten?.cancel()
                        cropModel.close()
                        store.send(.cropCancelTapped)
                    } label: { Image(systemName: "xmark").frame(width: 40, height: 36) }
                        .buttonStyle(.glitch)
                        .accessibilityLabel("Cancel crop")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Theme.Space.xxs) {
                            ForEach(Self.shapes, id: \.param) { shape in
                                shapeChip(shape, active: shape.isShown(for: lock)) { Task { _ = try? await session.pickShape(shape) } }
                            }
                        }
                        .padding(.horizontal, Theme.Space.xxs)
                    }
                    Button {
                        Task {
                            await settleCrop()
                            store.send(.cropDoneTapped)
                        }
                    } label: { Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).frame(width: 40, height: 36) }
                        .buttonStyle(.glitch)
                        .accessibilityLabel("Apply crop")
                }
                if let straighten {
                    StraightenRuler(angle: straighten.dragged ?? store.recipe.crop?.angle ?? 0,
                                    onChange: { straighten.move(to: $0) },
                                    onEnd: { Task { await straighten.end() } })
                }
                HStack(spacing: Theme.Space.xxs) {
                    cropButton("rotate.right", "Rotate 90 degrees") { Task { await cropModel.turn(.right, on: session) } }
                    cropButton("arrow.left.and.right.righttriangle.left.righttriangle.right", "Flip horizontal") {
                        Task { await cropModel.turn(.flipHorizontal, on: session) }
                    }
                    cropButton("arrow.up.and.down.righttriangle.up.righttriangle.down", "Flip vertical") {
                        Task { await cropModel.turn(.flipVertical, on: session) }
                    }
                    swapButton { Task { _ = try? await session.rotateShape() } }
                    cropButton("grid", store.cropGrid ? "Hide grid" : "Show grid", active: store.cropGrid) { store.send(.cropGridTapped) }
                    cropButton("arrow.counterclockwise.circle", "Reset crop and flips") { Task { _ = try? await session.perform("crop.reset") } }
                        .disabled(CropFrame.isUncropped(session.document))
                }
                if let message = cropModel.turnMessage {
                    Text(message).font(Theme.Typeface.caption).foregroundStyle(Theme.Status.error)
                }
            }
        }
    }

    /// The aspect choices, in the order shown. A named ratio takes the crop's present orientation.
    private static let shapes: [CropShape] = [.free, .original, .square, .fourFive, .twoThree, .sixteenNine, .fourThree, .fiveSeven]

    private func shapeChip(_ shape: CropShape, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(shape.words).font(Theme.Typeface.caption).padding(.horizontal, Theme.Space.s).frame(minHeight: 32)
                .foregroundStyle(active ? Theme.Ink.primary : Theme.Ink.secondary)
        }
        .buttonStyle(.glitch)
        .choiceGlass(active, in: RoundedRectangle(cornerRadius: Theme.Radius.tool, style: .continuous))
        .accessibilityLabel("Aspect \(shape.words)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func cropButton(_ symbol: String, _ label: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.tool, style: .continuous)
        return Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17)).frame(maxWidth: .infinity, minHeight: 36)
                .background(active ? Theme.Glass.activeFill : .clear, in: shape)
                .chromaticEdge(active, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.glitch)
        .accessibilityLabel(label)
    }

    /// Word plus icon: swaps the locked shape's width and height (3:5 to 5:3), one `crop.rotateAspect`.
    private func swapButton(action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.tool, style: .continuous)
        return Button(action: action) {
            HStack(spacing: Theme.Space.xxs) {
                Image(systemName: "rectangle.portrait.rotate").font(.system(size: 17))
                Text("Swap").font(Theme.Typeface.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 36)
            .contentShape(shape)
        }
        .buttonStyle(.glitch)
        .accessibilityLabel("Swap crop shape")
    }

    private func stripButton(_ title: String, _ symbol: String, active: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.tool, style: .continuous)
        return Button(action: action) {
            VStack(spacing: Theme.Space.xxs) {
                Image(systemName: symbol).font(.system(size: 18, weight: .regular)).frame(height: 22).selectedBlip(active)
                Text(title).font(Theme.Typeface.caption)
            }
            .foregroundStyle(enabled ? Theme.Ink.primary : Theme.Ink.disabled)
            .frame(minWidth: 56, minHeight: 52)
            .padding(.horizontal, Theme.Space.xxs)
            .background(active ? Theme.Glass.activeFill : .clear, in: shape)
            .chromaticEdge(active, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.glitch)
        .disabled(!enabled)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// The spots on the picture as it is drawn now (cropped, straightened, flipped), one per spot (`.zero` if it cannot be placed).
    private var spotMarks: [CGRect] {
        guard let original = store.original else { return [] }
        let source = CGSize(width: original.image.width, height: original.image.height)
        return (store.recipe.spots ?? []).map { HealMapping.mark($0, crop: store.recipe.crop, source: source) ?? .zero }
    }

    /// HEAL-M: tap the picture to heal there (the engine picks the source); tap a spot to pick it, then drag it or set its size.
    private var healControls: some View {
        let spots = store.recipe.spots ?? []
        let picked = store.selectedSpot.flatMap { spots.indices.contains($0) ? spots[$0] : nil }
        let size = picked?.size ?? store.healSize
        return VStack(spacing: Theme.Space.xs) {
            ChunkySlider(
                label: "Size", value: size, range: EditorFeature.healSizes, step: 0.001, neutral: EditorFeature.healSizeDefault,
                gradient: nil, valueText: String(format: "%.1f%%", size * 100),
                onChange: { store.send(.healSizeChanged($0)) },
                onRelease: { store.send(.sliderReleased) },
                onReset: { store.send(.healSizeChanged(EditorFeature.healSizeDefault)); store.send(.sliderReleased) })
            .frame(height: Self.sliderRowHeight)
            .padding(.horizontal, Theme.Space.xs)
            let count = spots.count
            HStack(spacing: Theme.Space.xs) {
                Text(store.healing ? "Healing..." : picked != nil ? "Drag the spot to move it. Tap elsewhere to let go."
                     : count == 0 ? "Tap a blemish to heal it" : "\(count) spot\(count == 1 ? "" : "s"). Tap one to move or resize it.")
                    .font(Theme.Typeface.caption).foregroundStyle(Theme.Ink.secondary)
                if count > 0 {
                    Button("Remove all") { store.send(.healRemoveAllTapped) }
                        .font(Theme.Typeface.caption)
                        .buttonStyle(.glitch)
                }
            }
        }
    }

    private var info: some View {
        let rows = [
            ("Format", store.item.originalURL.pathExtension.uppercased()),
            ("Imported", store.item.importedAt.formatted(date: .abbreviated, time: .shortened)),
            ("Preset", store.presets.first { $0.id == store.recipe.presetID }?.name ?? "None"),
        ] + store.photoInfo.map { ($0.label, $0.value) }
        return ScrollView {
            VStack(spacing: 0) {
                if let edition = store.edition {
                    Text(edition).font(Theme.Typeface.label).lineLimit(2).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .overlay(alignment: .bottom) { Theme.Glass.divider.frame(height: Theme.Glass.hairlineWidth) }
                }
                ForEach(rows.indices, id: \.self) { infoRow(rows[$0].0, rows[$0].1, last: $0 == rows.count - 1) }
            }
            .padding(.horizontal, Theme.Space.xs)
        }
        .frame(maxHeight: Self.sliderRowHeight * 5)
    }

    private func infoRow(_ label: String, _ value: String, last: Bool = false) -> some View {
        HStack {
            Text(label).font(Theme.Typeface.label).foregroundStyle(Theme.Ink.secondary)
            Spacer()
            Text(value).font(Theme.Typeface.figures)
        }
        .frame(height: 32)
        .overlay(alignment: .bottom) { if !last { Theme.Glass.divider.frame(height: Theme.Glass.hairlineWidth) } }
    }

    private static let tileSide: CGFloat = 64

    /// Category tabs, then the current photo under each preset, Original first. Tiles render lazily as they come on screen.
    private var presetRow: some View {
        VStack(spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xxs) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Space.xxs) {
                        groupTab("All", nil)
                        ForEach(store.state.presetGroups, id: \.self) { groupTab($0, $0) }
                    }
                    .padding(.horizontal, Theme.Space.xxs)
                }
                Button { choosingRecipeFolder = true } label: { Image(systemName: "folder").frame(width: 40, height: 32) }
                    .buttonStyle(.glitch)
                    .accessibilityLabel("Choose presets folder")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: Theme.Space.xxs) {
                    presetTile(EditorFeature.originalSlot, "Original")
                    ForEach(store.state.shownPresets) { presetTile($0.id, $0.shownName) }
                }
                .padding(.horizontal, Theme.Space.xxs)
            }
            .frame(height: Self.tileSide + 34)
            if store.recipe.presetID != nil {
                ChunkySlider(
                    label: "Amount", value: Double(store.recipe.presetAmount), range: 0...200, step: 1, neutral: 100,
                    gradient: nil, valueText: "\(store.recipe.presetAmount)",
                    onChange: { store.send(.presetAmountChanged(Int($0))) },
                    onRelease: { store.send(.sliderReleased) },
                    onReset: { store.send(.presetAmountChanged(100)); store.send(.sliderReleased) })
                .frame(height: Self.sliderRowHeight)
                .padding(.horizontal, Theme.Space.xs)
            }
            if let error = store.recipeError {
                Text(error).font(Theme.Typeface.caption).foregroundStyle(Theme.Status.error)
            } else if !store.recipeSource.isEmpty {
                Text(store.recipeSource).font(Theme.Typeface.caption).foregroundStyle(Theme.Ink.tertiary)
            }
        }
        .fileImporter(isPresented: $choosingRecipeFolder, allowedContentTypes: [.folder]) { store.send(.recipeFolderPicked($0)) }
    }

    private func groupTab(_ title: String, _ group: String?) -> some View {
        let active = store.presetGroup == group
        return Button { store.send(.presetGroupTapped(group)) } label: {
            Text(title).font(Theme.Typeface.caption).padding(.horizontal, Theme.Space.s).frame(minHeight: 32)
                .foregroundStyle(active ? Theme.Ink.primary : Theme.Ink.secondary)
        }
        .buttonStyle(.glitch)
        .choiceGlass(active, in: RoundedRectangle(cornerRadius: Theme.Radius.tool, style: .continuous))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func presetTile(_ slot: String, _ name: String) -> some View {
        let active = (store.recipe.presetID ?? EditorFeature.originalSlot) == slot
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.tool, style: .continuous)
        return Button { store.send(.presetTapped(slot == EditorFeature.originalSlot ? nil : slot)) } label: {
            VStack(spacing: Theme.Space.xxs) {
                Rectangle().fill(Theme.Glass.darkFill)
                    .overlay { if let tile = store.presetTiles[slot] { Image(decorative: tile.image, scale: 1).resizable().scaledToFill() } }
                    .frame(width: Self.tileSide, height: Self.tileSide)
                    .clipShape(shape)
                Text(name).font(Theme.Typeface.caption).lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.8)
                    .frame(width: Self.tileSide + Theme.Space.xs)
                    .foregroundStyle(active ? Theme.Ink.primary : Theme.Ink.secondary)
            }
            .padding(Theme.Space.xxs)
            .background(active ? Theme.Glass.activeFill : .clear, in: shape)
            .chromaticEdge(active, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.glitch)
        .accessibilityLabel(name)
        .accessibilityAddTraits(active ? .isSelected : [])
        .onAppear { store.send(.presetTileAppeared(slot)) }
        .onDisappear { store.send(.presetTileDisappeared(slot)) }
    }

    /// The overlay shows five fixed-height slider rows and scrolls the rest, so the photo keeps the room.
    private static let sliderRowHeight: CGFloat = 32

    /// Colour ramps for the white-balance tracks, cool to warm and green to magenta.
    private static let trackGradients: [String: [Color]] = [
        "wb.temp": [Color(red: 0.35, green: 0.55, blue: 1), Color(white: 0.85), Color(red: 1, green: 0.72, blue: 0.3)],
        "wb.tint": [Color(red: 0.35, green: 0.8, blue: 0.4), Color(white: 0.85), Color(red: 0.9, green: 0.4, blue: 0.85)],
    ]

    private var sliders: some View {
        ScrollView {
            VStack(spacing: Theme.Space.xs) {
                ForEach(AdjustControl.core, content: slider)
                Text("EFFECTS").font(Theme.Typeface.eyebrow).foregroundStyle(Theme.Ink.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Theme.Space.xs)
                ForEach(AdjustControl.effects, content: slider)
            }
            .padding(.horizontal, Theme.Space.xs)
        }
        .frame(maxHeight: Self.sliderRowHeight * 5 + Theme.Space.xs * 4)
    }

    private func slider(_ control: AdjustControl) -> some View {
        let value = store.state.value(of: control)
        return ChunkySlider(
            label: control.label, value: value, range: control.range, step: control.step, neutral: control.fallback,
            gradient: Self.trackGradients[control.id],
            valueText: value.formatted(.number.precision(.fractionLength(control.step < 1 ? 2 : 0))),
            onChange: { store.send(.sliderChanged(control.id, $0)) },
            onRelease: { store.send(.sliderReleased) },
            onReset: { store.send(.sliderReset(control.id)) })
        .frame(height: Self.sliderRowHeight)
    }


    private func iconButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 44, height: 44).foregroundStyle(Theme.Ink.primary) }
            .buttonStyle(.glitch)
            .darkGlassButton()
    }
}

private extension View {
    /// The small round dark-glass buttons over and around the photo.
    func darkGlassButton() -> some View {
        background(Theme.Glass.darkFill, in: Circle()).glassButton(in: Circle())
    }
}

private struct ActivitySheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct FileExportSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController { UIDocumentPickerViewController(forExporting: [url], asCopy: true) }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
