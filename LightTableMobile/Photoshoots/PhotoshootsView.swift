import ComposableArchitecture
import DesignKit
import SwiftUI

struct PhotoshootsView: View {
    @Bindable var store: StoreOf<PhotoshootsFeature>
    @State private var choosingFolder = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Space.s) {
                    switch store.access {
                    case .unknown:
                        ProgressView().tint(Theme.Ink.secondary).padding(Theme.Space.xl)
                    case .needsFolder:
                        pickFolder("Your Mac shares its photoshoots in iCloud Drive. Choose iCloud Drive › Photography once to see them here.")
                    case .moved:
                        pickFolder("The Photography folder moved. Choose iCloud Drive › Photography again.")
                    case .ready:
                        photoshoots
                    }
                }
                .padding(Theme.Space.xs)
            }
            .refreshable { await store.send(.refresh).finish() }
            .background { AppBackdrop().ignoresSafeArea() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("Photoshoots").font(Theme.Typeface.headline).foregroundStyle(Theme.Ink.primary)
                }
                if store.root != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Choose folder", systemImage: "folder") { choosingFolder = true }
                    }
                }
            }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { store.send(.folderPicked($0)) }
            .task { store.send(.onAppear) }
            .navigationDestination(item: $store.scope(state: \.photoshoot, action: \.photoshoot)) { PhotoshootView(store: $0) }
        }
    }

    @ViewBuilder private var photoshoots: some View {
        if let index = store.index, index.personas.count > 1 {
            // Chips rather than a segmented control: persona names are long and a segment cut them short.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.xs) {
                    ForEach(index.personas) { personaChip($0) }
                }
            }
            // In line with the cards' contents, while still scrolling to the screen edge.
            .contentMargins(.horizontal, Theme.Space.s, for: .scrollContent)
        }
        if let error = store.error {
            Text(error).font(Theme.Typeface.caption).foregroundStyle(Theme.Status.error).multilineTextAlignment(.center)
        }
        if store.index != nil && store.shown.isEmpty {
            Text("No photoshoots for this persona yet.").font(Theme.Typeface.body).foregroundStyle(Theme.Ink.secondary)
                .padding(Theme.Space.xl)
        }
        LazyVStack(spacing: Theme.Space.s) {
            ForEach(store.shown) { summary in
                Button { store.send(.photoshootTapped(summary)) } label: { PhotoshootCard(summary: summary, root: store.root) }
                    .buttonStyle(.glitch)
            }
        }
    }

    private func personaChip(_ persona: MirrorIndex.Persona) -> some View {
        let active = store.persona == persona.id
        return Button { store.send(.personaSelected(persona.id)) } label: {
            Text(persona.name).font(Theme.Typeface.label).lineLimit(1)
                .padding(.horizontal, Theme.Space.s).frame(minHeight: 36)
                .foregroundStyle(active ? Theme.Ink.primary : Theme.Ink.secondary)
        }
        .buttonStyle(.glitch)
        .choiceGlass(active, in: Capsule())
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func pickFolder(_ message: String) -> some View {
        VStack(spacing: Theme.Space.s) {
            Image(systemName: "camera.aperture").font(.system(size: 40)).foregroundStyle(Theme.Ink.secondary)
            Text("Photoshoots").font(Theme.Typeface.headline).foregroundStyle(Theme.Ink.primary)
            Text(message).font(Theme.Typeface.body).foregroundStyle(Theme.Ink.secondary).multilineTextAlignment(.center)
            if let error = store.error {
                Text(error).font(Theme.Typeface.caption).foregroundStyle(Theme.Status.error)
            }
            Button("Choose Photography folder", systemImage: "folder") { choosingFolder = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity)
        .glassPanel()
        .padding(Theme.Space.xs)
    }
}

struct PhotoshootCard: View {
    let summary: PhotoshootSummary
    let root: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            MirrorTile(url: summary.cover.flatMap { cover in root.flatMap { MirrorReader.file(cover, in: $0) } },
                       stamp: summary.stamp, aspect: 3 / 2, maxPixels: 900)
            Text(summary.name).font(Theme.Typeface.headline).foregroundStyle(Theme.Ink.primary).lineLimit(1)
            Text(Self.details(summary)).font(Theme.Typeface.caption).foregroundStyle(Theme.Ink.secondary)
        }
        .padding(Theme.Space.s)
        .glassPanel()
    }

    static func details(_ summary: PhotoshootSummary) -> String {
        var parts = [count(summary.finals, "final"), count(summary.originals, "original")]
        if let date = date(summary.created) { parts.insert(date, at: 0) }
        return parts.joined(separator: " · ")
    }

    static func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    static func date(_ text: String?) -> String? {
        guard let text else { return nil }
        let parser = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds], [.withFullDate]] {
            parser.formatOptions = options
            if let date = parser.date(from: text) { return date.formatted(date: .abbreviated, time: .omitted) }
        }
        return text
    }
}

struct PhotoshootView: View {
    let store: StoreOf<PhotoshootFeature>
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: Theme.Space.xxs)]

    var body: some View {
        ScrollView {
            Picker("Show", selection: Binding(get: { store.section }, set: { store.send(.sectionChanged($0)) })) {
                Text("Finals (\(store.manifest?.finals.count ?? store.summary.finals))").tag(PhotoshootFeature.State.Section.finals)
                Text("Originals (\(store.manifest?.originals.count ?? store.summary.originals))").tag(PhotoshootFeature.State.Section.originals)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Theme.Space.xs)
            if let error = store.error {
                Text(error).font(Theme.Typeface.caption).foregroundStyle(Theme.Status.error)
            } else if store.manifest == nil {
                ProgressView().tint(Theme.Ink.secondary).padding(Theme.Space.xl)
            }
            LazyVGrid(columns: columns, spacing: Theme.Space.xxs) {
                ForEach(Array(store.photos.enumerated()), id: \.element.id) { index, photo in
                    Button { store.send(.photoTapped(index)) } label: {
                        MirrorTile(url: store.state.url(for: photo), stamp: store.summary.stamp)
                            .overlay(alignment: .bottomTrailing) {
                                if photo.edited {
                                    Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.white).shadow(radius: 2).padding(Theme.Space.xxs)
                                        .accessibilityLabel("Edited")
                                }
                            }
                    }
                    .buttonStyle(.glitch)
                    .accessibilityLabel(photo.name)
                }
            }
            .padding(Theme.Space.xxs)
        }
        .background { AppBackdrop().ignoresSafeArea() }
        .navigationTitle(store.summary.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { store.send(.onAppear) }
        .fullScreenCover(isPresented: Binding(get: { store.viewer != nil }, set: { if !$0 { store.send(.viewerClosed) } }),
                         onDismiss: { store.send(.viewerDismissed) }) {
            PhotoshootViewer(store: store)
        }
    }
}

/// Full screen: swipe between the photos, pinch or double-tap to zoom.
struct PhotoshootViewer: View {
    let store: StoreOf<PhotoshootFeature>

    var body: some View {
        let photos = store.photos
        let shown = store.viewer ?? 0
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: Binding(get: { shown }, set: { store.send(.viewerIndexChanged($0)) })) {
                ForEach(photos.indices, id: \.self) { index in
                    MirrorFullImage(url: store.state.url(for: photos[index]), stamp: store.summary.stamp).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    if photos.indices.contains(shown) {
                        Text(photos[shown].name).font(Theme.Typeface.label).foregroundStyle(Theme.Ink.primary).lineLimit(1)
                    }
                    Text("\(shown + 1) of \(photos.count)").font(Theme.Typeface.caption).foregroundStyle(Theme.Ink.secondary)
                }
                Spacer()
                Button("Close", systemImage: "xmark") { store.send(.viewerClosed) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
            }
            .padding(Theme.Space.m)
        }
        .preferredColorScheme(.dark)
    }
}

/// A mirror image as a fitted tile; downloads on demand and keeps a small in-memory cache.
struct MirrorTile: View {
    let url: URL?
    let stamp: String
    var aspect: CGFloat = 1
    var maxPixels = 360
    @State private var image: CGImage?
    @State private var failed = false

    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 300
        return cache
    }()

    var body: some View {
        let key = "\(url?.path ?? "")|\(stamp)|\(maxPixels)"
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Theme.Grey.g2.color.overlay {
                        Image(systemName: failed ? "exclamationmark.triangle" : "icloud.and.arrow.down")
                            .foregroundStyle(Theme.Ink.tertiary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            .task(id: key) {
                guard let url else { return }
                if let cached = Self.cache.object(forKey: key as NSString) {
                    image = cached
                    return
                }
                let loaded = await MirrorReader.image(at: url, maxPixels: maxPixels)
                guard !Task.isCancelled else { return }
                if let loaded { Self.cache.setObject(loaded, forKey: key as NSString) }
                image = loaded
                failed = loaded == nil
            }
    }
}

struct MirrorFullImage: View {
    let url: URL?
    let stamp: String
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                let edge = max(image.width, image.height)
                ZoomableImage(image: image, tile: nil, photoLongEdge: edge, proxyEdge: edge, onViewport: { _ in })
            } else if failed {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.Ink.tertiary)
            } else {
                ProgressView().tint(Theme.Ink.secondary)
            }
        }
        .task(id: "\(url?.path ?? "")|\(stamp)") {
            guard let url else {
                failed = true
                return
            }
            let loaded = await MirrorReader.image(at: url, maxPixels: 4096)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}
