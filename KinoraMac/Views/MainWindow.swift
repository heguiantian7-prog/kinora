import SwiftUI
import UniformTypeIdentifiers

enum SidebarItem: Hashable {
    case home, search, movies, shows, videos
    case genre(String)
    case sources
}

/// ライブラリウインドウ（Roon のように、左のサイドバーから作品・人物・ソースを辿る）
struct MainWindow: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerModel.self) private var player
    @Environment(MacUI.self) private var ui
    @Environment(\.openWindow) private var openWindow
    @State private var path = NavigationPath()
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var ui = ui
        NavigationSplitView {
            Sidebar(selection: $ui.sidebar)
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            NavigationStack(path: $path) {
                root
                    .libraryDestinations()
            }
            .id(ui.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if player.item != nil { NowPlayingBar().padding(.horizontal, 20).padding(.bottom, 14) }
            }
        }
        .background(Theme.background)
        .overlay(alignment: .top) { banners }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .padding(8)
                    .overlay {
                        Label("ドロップして再生 / フォルダはライブラリに追加", systemImage: "arrow.down.doc")
                            .font(.title3.weight(.semibold)).padding(18).glassEffect(.regular, in: .capsule)
                    }
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            player.open(urls)
            return !urls.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .sheet(isPresented: $ui.showOpenStream) { OpenStreamSheet().sheetSize(width: 520, height: 260) }
        .onAppear {
            player.onPresent = { openWindow(id: "player") }
            if player.isPresented { openWindow(id: "player") }
        }
        .onChange(of: ui.sidebar) { path = NavigationPath() }
        .animation(.spring(duration: 0.35), value: player.item?.id)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var root: some View {
        switch ui.sidebar ?? .home {
        case .home: HomeView()
        case .search: SearchView()
        case .movies: LibraryView(fixedSection: .movies)
        case .shows: LibraryView(fixedSection: .shows)
        case .videos: LibraryView(fixedSection: .videos)
        case .genre(let g): GenreView(genre: g)
        case .sources: SourcesView()
        }
    }

    @ViewBuilder private var banners: some View {
        VStack(spacing: 8) {
            if let message = player.errorMessage, !player.isPresented {
                ErrorBanner(message: message) { player.clearError() }.frame(maxWidth: 520)
            }
            if let message = library.lastError {
                ErrorBanner(message: message) { library.lastError = nil }.frame(maxWidth: 520)
            }
        }
        .padding(.top, 8)
        .animation(.spring, value: library.lastError)
    }
}

// MARK: - サイドバー

private struct Sidebar: View {
    @Binding var selection: SidebarItem?
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerModel.self) private var player
    @State private var addingFolder = false

    var body: some View {
        List(selection: $selection) {
            Section {
                Label("ホーム", systemImage: "house").tag(SidebarItem.home)
                Label("検索", systemImage: "magnifyingglass").tag(SidebarItem.search)
            }
            Section("ライブラリ") {
                row("映画", "film", library.movies.count).tag(SidebarItem.movies)
                row("TV 番組", "tv", library.shows.count).tag(SidebarItem.shows)
                row("ビデオ", "play.rectangle", library.videos.count).tag(SidebarItem.videos)
            }
            if !library.genres.isEmpty {
                Section("ジャンル") {
                    ForEach(library.genres.prefix(10)) { g in
                        row(g.name, "tag", g.count).tag(SidebarItem.genre(g.name))
                    }
                }
            }
            Section("ソース") {
                Label("フォルダとネットワーク", systemImage: "externaldrive.connected.to.line.below").tag(SidebarItem.sources)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .toolbar {
            ToolbarItem {
                Button { addingFolder = true } label: { Label("フォルダを追加", systemImage: "folder.badge.plus") }
                    .help("ライブラリにフォルダを追加")
            }
        }
        .videoImporter(isPresented: $addingFolder)
    }

    private func row(_ title: String, _ icon: String, _ count: Int) -> some View {
        Label {
            HStack {
                Text(title)
                Spacer()
                if count > 0 { Text("\(count)").font(.caption).monospacedDigit().foregroundStyle(.secondary) }
            }
        } icon: { Image(systemName: icon) }
    }

    @ViewBuilder private var footer: some View {
        if library.isScanning || !library.scanStatus.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(library.scanStatus.isEmpty ? "ライブラリを更新中" : library.scanStatus)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }
}

// MARK: - 再生中バー（メインウインドウ下部）

private struct NowPlayingBar: View {
    @Environment(PlayerModel.self) private var player
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let item = player.item {
            HStack(spacing: 14) {
                LandscapeArt(item: item, preferBackdrop: true, showProgress: false)
                    .frame(width: 96)
                    .onTapGesture { openWindow(id: "player") }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.showTitle ?? item.title).font(.headline).lineLimit(1)
                    Text(subtitle(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(minWidth: 160, alignment: .leading)

                Spacer(minLength: 12)

                Button { player.skip(by: -10) } label: { Image(systemName: "gobackward.10") }
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 30)
                }
                Button { player.skip(by: 10) } label: { Image(systemName: "goforward.10") }

                Spacer(minLength: 12)

                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(Fmt.time(player.time)) / \(Fmt.time(player.duration))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    ProgressBar(fraction: player.duration > 0 ? player.time / player.duration : 0).frame(width: 180)
                }
                Button { openWindow(id: "player") } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .help("再生ウインドウを表示")
                Button { player.close() } label: { Image(systemName: "xmark") }
                    .help("停止")
            }
            .buttonStyle(.borderless)
            .font(.title3)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func subtitle(_ item: MediaItem) -> String {
        var parts: [String] = []
        if item.showTitle != nil { parts.append(item.episodeLabel) }
        parts.append(player.engineKind == .vlc ? "libVLC" : "AVFoundation")
        if let r = item.format?.resolutionLabel { parts.append(r) }
        return parts.joined(separator: " · ")
    }
}
