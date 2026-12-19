import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Finder の「このアプリケーションで開く」や Dock へのドロップを受け取る
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var openHandler: (([URL]) -> Void)?

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { Self.openHandler?(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { MacUI.shared.player?.close() }
    }
}

/// メニューやウインドウをまたいで使う UI の状態
@MainActor @Observable
final class MacUI {
    static let shared = MacUI()
    var sidebar: SidebarItem? = .home
    var showOpenStream = false
    @ObservationIgnored weak var player: PlayerModel?
    @ObservationIgnored weak var playerWindow: NSWindow?

    static var videoTypes: [UTType] {
        var t: [UTType] = [.movie, .video, .audiovisualContent, .mpeg4Movie, .quickTimeMovie, .avi, .mpeg2TransportStream]
        for ext in ["mkv", "webm", "wmv", "flv", "ogv", "m2ts", "vob", "rmvb", "3gp"] {
            if let u = UTType(filenameExtension: ext) { t.append(u) }
        }
        return t
    }

    /// 「ファイルを開く…」
    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = Self.videoTypes
        panel.allowsOtherFileTypes = true
        panel.message = L("再生する動画を選んでください（複数選ぶと順番に再生します）")
        if panel.runModal() == .OK { player?.open(panel.urls) }
    }

    /// 「ライブラリにフォルダを追加…」
    func presentFolderPanel(library: LibraryStore) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("追加")
        panel.message = L("ライブラリに加えるフォルダを選んでください。サブフォルダも含めて動画を探します。")
        if panel.runModal() == .OK { Task { await library.addLocalFolders(panel.urls) } }
    }

    func presentSubtitlePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["srt", "vtt", "ass", "ssa", "smi", "sub"].compactMap { UTType(filenameExtension: $0) } + [.plainText]
        panel.allowsOtherFileTypes = true
        if panel.runModal() == .OK, let url = panel.url { Task { await player?.addSubtitleFile(url) } }
    }

    func toggleFullScreen() { playerWindow?.toggleFullScreen(nil) }
}

@main
struct KinoraMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @State private var library: LibraryStore
    @State private var sources: SourcesStore
    @State private var player: PlayerModel
    @State private var discovery = LANDiscovery()
    @State private var loaded = false
    @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.system.rawValue

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguageRaw) ?? .system).locale
    }

    init() {
        let l = LibraryStore(), s = SourcesStore(), p = PlayerModel()
        l.sources = s
        p.library = l
        p.sources = s
        MacUI.shared.player = p
        MacAppDelegate.openHandler = { urls in p.open(urls) }
        _library = State(initialValue: l)
        _sources = State(initialValue: s)
        _player = State(initialValue: p)
    }

    var body: some Scene {
        Window("Kinora", id: "main") {
            MainWindow()
                .environment(library)
                .environment(sources)
                .environment(player)
                .environment(discovery)
                .environment(MacUI.shared)
                .environment(\.locale, appLocale)
                .task {
                    guard !loaded else { return }
                    loaded = true
                    await library.loadAndRefresh()
                }
        }
        .defaultSize(width: 1320, height: 860)
        .commands { KinoraCommands(player: player, library: library) }

        Window("再生中", id: "player") {
            PlayerWindow()
                .environment(library)
                .environment(sources)
                .environment(player)
                .environment(MacUI.shared)
                .environment(\.locale, appLocale)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
                .formStyle(.grouped)
                .frame(width: 620, height: 720)
                .environment(library)
                .environment(sources)
                .environment(player)
                .environment(\.locale, appLocale)
        }
    }
}

// MARK: - メニュー

struct KinoraCommands: Commands {
    let player: PlayerModel
    let library: LibraryStore
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("ファイルを開く…") { MacUI.shared.presentOpenPanel() }
                .keyboardShortcut("o")
            Button("ネットワークストリームを開く…") {
                openWindow(id: "main")
                MacUI.shared.showOpenStream = true
            }
            .keyboardShortcut("n")
            Menu("最近開いた項目") {
                ForEach(player.recentFiles, id: \.self) { path in
                    Button(FileManager.default.displayName(atPath: path)) { player.open([URL(fileURLWithPath: path)]) }
                }
                if !player.recentFiles.isEmpty { Divider() }
                Button("メニューを消去") { player.clearRecentFiles() }.disabled(player.recentFiles.isEmpty)
            }
            Divider()
            Button("ライブラリにフォルダを追加…") { MacUI.shared.presentFolderPanel(library: library) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("ライブラリを再スキャン") { Task { await library.rescan() } }
                .keyboardShortcut("r")
                .disabled(library.isScanning)
        }

        CommandGroup(after: .sidebar) {
            Button("ライブラリ ウインドウ") { openWindow(id: "main") }
                .keyboardShortcut("l", modifiers: [.command, .shift])
        }

        CommandMenu("再生") {
            let active = player.item != nil
            Button(player.isPlaying ? "一時停止" : "再生") { player.togglePlay() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(!active)
            Button("停止") { player.close() }
                .keyboardShortcut(".")
                .disabled(!active)
            Divider()
            Button("\(seekStep) 秒戻る") { player.skip(by: -Double(seekStep)) }
                .keyboardShortcut(.leftArrow, modifiers: .command).disabled(!active)
            Button("\(seekStep) 秒進む") { player.skip(by: Double(seekStep)) }
                .keyboardShortcut(.rightArrow, modifiers: .command).disabled(!active)
            Button("1 分戻る") { player.skip(by: -60) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .shift]).disabled(!active)
            Button("1 分進む") { player.skip(by: 60) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .shift]).disabled(!active)
            if !player.chapters.isEmpty {
                Menu("チャプター") {
                    ForEach(player.chapters) { c in
                        Button("\(Fmt.time(c.start))  \(c.title)") { player.jump(to: c) }
                    }
                }
            }
            Button(player.item?.kind == .episode ? "次のエピソード" : "次のファイル") { player.playNext() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!player.canPlayNext)
            Divider()
            Menu("再生速度") {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0] as [Float], id: \.self) { r in
                    Toggle(SignalPath.rateText(r), isOn: Binding(get: { player.rate == r }, set: { _ in player.setRate(r) }))
                        .disabled(player.engineKind == .avfoundation && r > 2)
                }
            }
            .disabled(!active)
            Button("速く") { player.setRate(min(player.engineKind == .vlc ? 4 : 2, player.rate + 0.25)) }
                .keyboardShortcut("]", modifiers: .command).disabled(!active)
            Button("遅く") { player.setRate(max(0.25, player.rate - 0.25)) }
                .keyboardShortcut("[", modifiers: .command).disabled(!active)
            Button("通常の速度") { player.setRate(1) }
                .keyboardShortcut("=", modifiers: .command).disabled(!active)
            Divider()
            Button("音量を上げる") { player.volume = min(1, player.volume + 0.05); player.isMuted = false }
                .keyboardShortcut(.upArrow, modifiers: .command).disabled(!active)
            Button("音量を下げる") { player.volume = max(0, player.volume - 0.05) }
                .keyboardShortcut(.downArrow, modifiers: .command).disabled(!active)
            Toggle("消音", isOn: Binding(get: { player.isMuted }, set: { player.isMuted = $0 }))
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Divider()
            Menu("音声トラック") {
                ForEach(player.audioTracks) { t in
                    Toggle(t.name, isOn: Binding(get: { player.currentAudio == t.id }, set: { _ in player.selectAudio(t.id) }))
                }
            }
            .disabled(player.audioTracks.isEmpty)
            Menu("字幕") {
                Toggle("オフ", isOn: Binding(get: { player.subtitleSelection == .off }, set: { _ in player.selectSubtitle(.off) }))
                ForEach(player.subtitleTracks) { t in
                    Toggle(t.name, isOn: Binding(get: { player.subtitleSelection == .embedded(t.id) }, set: { _ in player.selectSubtitle(.embedded(t.id)) }))
                }
                ForEach(Array(player.externalSubtitles.enumerated()), id: \.offset) { i, d in
                    Toggle(d.name, isOn: Binding(get: { player.subtitleSelection == .external(i) }, set: { _ in player.selectSubtitle(.external(i)) }))
                }
                Divider()
                Button("字幕ファイルを追加…") { MacUI.shared.presentSubtitlePanel() }
            }
            .disabled(!active)
            Divider()
            Button(player.loopA == nil ? "A-B リピート: A 地点を設定" : player.loopB == nil ? "A-B リピート: B 地点を設定" : "A-B リピートを解除") {
                player.markLoopPoint()
            }
            .keyboardShortcut("l", modifiers: [.command, .option]).disabled(!active)
            Toggle("この動画をくり返す", isOn: Binding(get: { player.repeatOne }, set: { player.repeatOne = $0 }))
                .disabled(!active)
            Menu("スリープタイマー") {
                ForEach([15, 30, 45, 60, 90], id: \.self) { m in Button("\(m) 分後") { player.setSleepTimer(.minutes(m)) } }
                Button("この動画の終わり") { player.setSleepTimer(.endOfItem) }
                Divider()
                Button("解除") { player.setSleepTimer(nil) }
            }
            .disabled(!active)
        }

        CommandMenu("ビデオ") {
            let active = player.item != nil
            Button("フルスクリーン") { MacUI.shared.toggleFullScreen() }
                .keyboardShortcut("f").disabled(!active)
            Button("ピクチャ・イン・ピクチャ") { player.togglePiP() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!player.supportsPiP)
            Divider()
            Menu("表示サイズ") {
                ForEach(VideoFit.allCases, id: \.self) { f in
                    Toggle(f.label, isOn: Binding(get: { player.fit == f }, set: { _ in player.fit = f }))
                }
            }
            .disabled(!active)
            Menu("アスペクト比") {
                ForEach([("既定", nil), ("16:9", "16:9"), ("4:3", "4:3"), ("21:9", "21:9"), ("2.35:1", "235:100"), ("1:1", "1:1")] as [(String, String?)], id: \.0) { label, value in
                    Toggle(label, isOn: Binding(get: { player.aspectOverride == value }, set: { _ in player.aspectOverride = value }))
                }
            }
            .disabled(player.engineKind != .vlc)
            Divider()
            Button("スナップショット") { Task { await player.takeSnapshot() } }
                .keyboardShortcut("s", modifiers: [.command, .option]).disabled(!active)
            Divider()
            Menu("再生エンジン") {
                ForEach([EngineKind.avfoundation, .vlc]) { k in
                    Toggle(k.label, isOn: Binding(get: { player.engineKind == k }, set: { _ in player.switchEngine(to: k) }))
                }
            }
            .disabled(!active)
        }
    }

    private var seekStep: Int { UserDefaults.standard.object(forKey: "seekStep") as? Int ?? 10 }
}
