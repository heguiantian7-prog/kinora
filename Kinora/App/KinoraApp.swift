import SwiftUI

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationMask: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientationMask
    }
}

/// 一覧は縦、プレーヤーは横（縦長の動画は縦）に固定する
@MainActor
enum Orientation {
    private static var playerMask: UIInterfaceOrientationMask = .landscape

    static func enterPlayer(portraitVideo: Bool) {
        playerMask = portraitVideo ? .portrait : .landscape
        set(playerMask)
    }

    static func exitPlayer() { set(.portrait) }

    /// 現在の向きで固定 / 解除
    static func lockCurrent(_ lock: Bool) {
        guard let scene else { return }
        if lock {
            let o = scene.effectiveGeometry.interfaceOrientation
            set(o == .landscapeLeft ? .landscapeLeft : o == .landscapeRight ? .landscapeRight : .portrait, request: false)
        } else {
            set(playerMask, request: false)
        }
    }

    private static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    private static func set(_ mask: UIInterfaceOrientationMask, request: Bool = true) {
        AppDelegate.orientationMask = mask
        guard let scene else { return }
        for w in scene.windows { w.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        if request { scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) }
    }
}

@main
struct KinoraApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var library = LibraryStore()
    @State private var sources = SourcesStore()
    @State private var player = PlayerModel()
    @State private var discovery = LANDiscovery()
    @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.system.rawValue

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguageRaw) ?? .system).locale
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(sources)
                .environment(player)
                .environment(discovery)
                .environment(\.locale, appLocale)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task {
                    library.sources = sources
                    player.library = library
                    player.sources = sources
                    await library.loadAndRefresh()
                }
        }
    }
}

struct RootView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0

    var body: some View {
        @Bindable var player = player
        TabView(selection: $tab) {
            Tab("ホーム", systemImage: "play.rectangle.on.rectangle.fill", value: 0) {
                NavigationStack { HomeView().libraryDestinations() }
            }
            Tab("ライブラリ", systemImage: "square.grid.2x2.fill", value: 1) {
                NavigationStack { LibraryView().libraryDestinations() }
            }
            Tab("ソース", systemImage: "externaldrive.connected.to.line.below.fill", value: 2) {
                NavigationStack { SourcesView().libraryDestinations() }
            }
            Tab("設定", systemImage: "gearshape.fill", value: 3) {
                NavigationStack { SettingsView() }
            }
            Tab(value: 4, role: .search) {
                NavigationStack { SearchView().libraryDestinations() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .fullScreenCover(isPresented: $player.isPresented, onDismiss: {
            if player.item != nil && !player.pipActive { player.close() }
        }) {
            PlayerScreen()
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                ScanBanner()
                if let message = player.errorMessage, !player.isPresented {
                    ErrorBanner(message: message) { player.clearError() }
                }
                if let message = library.lastError {
                    ErrorBanner(message: message) { library.lastError = nil }
                }
            }
            .animation(.spring, value: library.isScanning)
            .animation(.spring, value: player.errorMessage)
        }
        .onOpenURL { url in
            // 他の App の「共有」や「このアプリで開く」から渡された動画
            Task {
                if url.isFileURL {
                    let ids = await library.importFiles([url])
                    if let id = ids.first, let item = library.item(id: id) { player.play(item) }
                } else {
                    player.playStream(url.absoluteString)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            player.handleScenePhase(phase)
            if phase == .active, !player.isPresented { Task { await library.rescan() } }
        }
    }
}
