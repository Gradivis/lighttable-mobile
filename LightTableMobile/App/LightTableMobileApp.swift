import ComposableArchitecture
import SwiftUI

@main
struct LightTableMobileApp: App {
    enum RootTab: Hashable { case library, photoshoots }

    static let store: StoreOf<LibraryFeature> = {
        #if DEBUG
        if let fixture = DebugFixture.library() { return fixture }
        #endif
        return Store(initialState: LibraryFeature.State()) { LibraryFeature() }
    }()

    static let photoshoots: StoreOf<PhotoshootsFeature> = {
        #if DEBUG
        if let fixture = DebugFixture.photoshoots() { return fixture }
        #endif
        return Store(initialState: PhotoshootsFeature.State()) { PhotoshootsFeature() }
    }()

    @Environment(\.scenePhase) private var scenePhase

    init() {
        let info = Bundle.main.infoDictionary
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        DiagnosticsLog.beginLaunch(DiagnosticsLog.liveValue, device: model, system: UIDevice.current.systemVersion,
                                   memoryBytes: ProcessInfo.processInfo.physicalMemory,
                                   build: "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))")
        MetricsSubscriber.shared.start()
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { _ in
            DiagnosticsLog.liveValue.record("MEMORY WARNING")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(library: Self.store, photoshoots: Self.photoshoots)
        }
        .onChange(of: scenePhase) { _, phase in
            DiagnosticsLog.liveValue.record("scene phase \(phase)")
            if phase == .background { DiagnosticsLog.markCleanExit() } else if phase == .active { DiagnosticsLog.clearCleanExit() }
        }
    }
}

/// The Library and Photoshoots tabs, and where photos opened from elsewhere come in.
struct RootView: View {
    let library: StoreOf<LibraryFeature>
    let photoshoots: StoreOf<PhotoshootsFeature>
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @State private var tab = DebugFixture.initialTab ?? LightTableMobileApp.RootTab.library
    #else
    @State private var tab = LightTableMobileApp.RootTab.library
    #endif
    /// Photos that arrived while the Photoshoots viewer was up, opened once it has gone.
    @State private var heldIncoming: [ImportSource] = []

    var body: some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "photo.on.rectangle", value: LightTableMobileApp.RootTab.library) {
                LibraryView(store: library)
            }
            Tab("Photoshoots", systemImage: "camera.aperture", value: LightTableMobileApp.RootTab.photoshoots) {
                PhotoshootsView(store: photoshoots)
            }
        }
        .preferredColorScheme(.dark)
        // ST1e: the Mac's presets are read on launch and on coming to the front, never in the background.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // OPEN1 fallback: photos shared while the extension could not open the app are picked up here.
            if let inbox = SharedInbox.folder { openIncoming(IncomingOpen.claim(inbox)) }
            _ = await Task.detached(priority: .utility) { await RecipeFolder.load() }.value
        }
        .onOpenURL { openIncoming(IncomingOpen.sources(for: $0, inbox: SharedInbox.folder)) }
        .onChange(of: photoshoots.waitingForViewer) { _, waiting in
            guard !waiting, !heldIncoming.isEmpty else { return }
            library.send(.openIncoming(heldIncoming))
            heldIncoming = []
        }
    }

    /// The editor opens from the Library tab, so an incoming photo brings that tab forward. With the Photoshoots viewer
    /// up it waits for the viewer's dismissal to finish, since two full-screen covers changing at once can drop the editor.
    private func openIncoming(_ sources: [ImportSource]) {
        guard !sources.isEmpty else { return }
        tab = .library
        guard photoshoots.photoshoot?.viewer != nil || photoshoots.waitingForViewer else {
            library.send(.openIncoming(sources))
            return
        }
        heldIncoming += sources
        photoshoots.send(.closeViewerForIncoming)
    }
}
