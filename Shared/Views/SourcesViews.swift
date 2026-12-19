import SwiftUI

struct RemoteRoute: Hashable {
    var sourceID: UUID?
    var path: String
    var title: String
}

struct LocalRoute: Hashable {
    var path: String
}

struct SourcesView: View {
    @Environment(SourcesStore.self) private var sources
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerModel.self) private var player
    @Environment(LANDiscovery.self) private var discovery
    @State private var editing: NetworkSource?
    @State private var addingKind: NetworkSource.Kind?
    @State private var showStream = false
    @State private var importing = false
    @State private var prefillURL: String?

    var body: some View {
        List {
            #if os(macOS)
            Section {
                ForEach(library.localFolders, id: \.self) { folder in
                    NavigationLink(value: LocalRoute(path: folder)) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(FileManager.default.displayName(atPath: folder))
                                Text("\(library.localItemCount(inFolder: folder)) 本 · \((folder as NSString).abbreviatingWithTildeInPath)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        } icon: { Image(systemName: "folder.fill") }
                    }
                    .contextMenu {
                        Button("Finder で表示") { Platform.reveal(URL(fileURLWithPath: folder)) }
                        Button("ライブラリから外す", role: .destructive) { Task { await library.removeLocalFolder(folder) } }
                    }
                }
                Button { importing = true } label: { Label("フォルダを追加…", systemImage: "folder.badge.plus") }
            } header: {
                Text("この Mac")
            } footer: {
                Text("追加したフォルダの中を（サブフォルダも含めて）ライブラリに並べます。ファイルはコピーしません。")
            }
            #else
            Section("この iPhone") {
                NavigationLink(value: LocalRoute(path: "")) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ローカルファイル")
                            Text("\(library.items.filter(\.source.isLocal).count) 本 · ファイル App の「Kinora」フォルダ").font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "iphone") }
                }
                Button { importing = true } label: { Label("ファイルを取り込む…", systemImage: "square.and.arrow.down") }
            }
            #endif

            Section {
                ForEach(sources.sources) { s in
                    NavigationLink(value: RemoteRoute(sourceID: s.id, path: s.rootPath, title: s.name)) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name)
                                Text("\(s.kind.label) · \(s.url)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        } icon: { Image(systemName: s.kind.icon) }
                    }
                    .swipeActions {
                        Button(role: .destructive) { library.removeItems(ofSource: s.id); sources.remove(s) } label: { Label("削除", systemImage: "trash") }
                        Button { editing = s } label: { Label("編集", systemImage: "pencil") }.tint(.gray)
                    }
                }
                Menu {
                    Button { addingKind = .webdav } label: { Label("WebDAV（Synology / QNAP / Nextcloud など）", systemImage: "globe") }
                    Button { addingKind = .smb } label: { Label("SMB 共有（Windows / Mac / NAS）", systemImage: "server.rack") }
                        .disabled(!VLCSupport.isAvailable)
                } label: { Label("ネットワーク共有を追加", systemImage: "plus.circle") }
            } header: {
                Text("ネットワーク共有")
            } footer: {
                Text("フォルダを開いて「ライブラリに追加」すると、作品情報付きでホームやライブラリに並びます。")
            }

            if VLCSupport.isAvailable {
                Section {
                    if discovery.servers.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("UPnP / SMB サーバーを探しています…").foregroundStyle(.secondary)
                        }
                    }
                    ForEach(discovery.servers) { server in
                        if server.protocolLabel == "UPnP" {
                            NavigationLink(value: RemoteRoute(sourceID: nil, path: server.url, title: server.name)) {
                                Label { serverLabel(server) } icon: { Image(systemName: "tv.and.mediabox") }
                            }
                        } else {
                            Button {
                                prefillURL = server.url
                                addingKind = .smb
                            } label: {
                                Label { serverLabel(server) } icon: { Image(systemName: "externaldrive.connected.to.line.below") }
                            }
                        }
                    }
                } header: {
                    Text("ローカルネットワーク")
                }
            }

            Section("ネットワークストリーム") {
                Button { showStream = true } label: { Label("URL を開く…", systemImage: "link") }
                ForEach(sources.recentStreams, id: \.self) { url in
                    Button { player.playStream(url) } label: {
                        Text(url).font(.footnote).lineLimit(1).truncationMode(.middle)
                    }
                    .foregroundStyle(.primary)
                }
                if !sources.recentStreams.isEmpty {
                    Button("履歴を消去", role: .destructive) { sources.clearRecentStreams() }.font(.footnote)
                }
            }
        }
        .navigationTitle("ソース")
        .navigationDestination(for: RemoteRoute.self) { RemoteBrowserView(route: $0) }
        .navigationDestination(for: LocalRoute.self) { LocalBrowserView(path: $0.path) }
        .sheet(item: $editing) { s in SourceEditor(kind: s.kind, existing: s).sheetSize() }
        .sheet(item: $addingKind, onDismiss: { prefillURL = nil }) { k in SourceEditor(kind: k, existing: nil, prefillURL: prefillURL).sheetSize() }
        .sheet(isPresented: $showStream) { OpenStreamSheet().sheetSize(width: 520, height: 260) }
        .videoImporter(isPresented: $importing)
        .onAppear { discovery.start() }
    }

    private func serverLabel(_ s: LANDiscovery.Server) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.name)
            Text(s.protocolLabel).font(.caption).foregroundStyle(.secondary)
        }
    }
}

extension NetworkSource.Kind: Identifiable {
    var id: String { rawValue }
}

// MARK: - ローカルのファイルブラウザ

struct LocalBrowserView: View {
    let path: String
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerModel.self) private var player
    @State private var entries: [LocalEntry] = []
    @State private var toDelete: LocalEntry?

    struct LocalEntry: Identifiable, Hashable {
        var id: String { path }
        var name: String
        var path: String
        var isDirectory: Bool
        var size: Int64
    }

    var body: some View {
        List {
            ForEach(entries) { e in
                if e.isDirectory {
                    NavigationLink(value: LocalRoute(path: e.path)) {
                        Label(e.name, systemImage: "folder.fill")
                    }
                } else if MediaProbe.isVideo(e.name) {
                    Button { play(e) } label: { videoRow(e) }.buttonStyle(.plain)
                } else {
                    Label {
                        HStack {
                            Text(e.name).foregroundStyle(.secondary)
                            Spacer()
                            Text(Fmt.bytes(e.size)).font(.caption).foregroundStyle(.tertiary)
                        }
                    } icon: { Image(systemName: MediaProbe.isSubtitle(e.name) ? "captions.bubble" : "doc") }
                }
            }
            .onDelete { idx in toDelete = idx.first.map { entries[$0] } }
        }
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("空のフォルダ", systemImage: "folder",
                                       description: Text(Platform.isMac ? "このフォルダには動画がありません。" : "「ファイル」App の「このiPhone内 › Kinora」、または Mac の Finder から動画を入れてください。"))
            }
        }
        .navigationTitle(path.isEmpty ? "ローカルファイル" : FileManager.default.displayName(atPath: LibraryStore.localURL(path).path))
        #if os(macOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Platform.reveal(LibraryStore.localURL(path)) } label: { Label("Finder で表示", systemImage: "folder") }
            }
        }
        #endif
        .task(id: library.items.count) { load() }
        .refreshable { await library.rescan(); load() }
        .confirmationDialog(Platform.isMac ? "「\(toDelete?.name ?? "")」をゴミ箱に入れますか？" : "「\(toDelete?.name ?? "")」を削除しますか？", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), titleVisibility: .visible) {
            Button("削除", role: .destructive) {
                if let e = toDelete {
                    if let item = library.item(id: "local:" + e.path) { library.delete(item) }
                    else {
                        #if os(macOS)
                        try? FileManager.default.trashItem(at: LibraryStore.localURL(e.path), resultingItemURL: nil)
                        #else
                        try? FileManager.default.removeItem(at: LibraryStore.localURL(e.path))
                        #endif
                    }
                    Task { await library.rescan() }
                    load()
                }
                toDelete = nil
            }
        }
    }

    private func videoRow(_ e: LocalEntry) -> some View {
        HStack(spacing: 12) {
            if let item = library.item(id: "local:" + e.path) {
                LandscapeArt(item: item).frame(width: Platform.isMac ? 128 : 96)
            } else {
                GradientPlaceholder(icon: "film").frame(width: Platform.isMac ? 128 : 96, height: Platform.isMac ? 72 : 54).clipShape(RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(e.name).font(.subheadline).lineLimit(2)
                HStack(spacing: 6) {
                    Text(Fmt.bytes(e.size))
                    if let d = library.item(id: "local:" + e.path)?.duration { Text(Fmt.time(d)) }
                }
                .font(.caption).foregroundStyle(.secondary)
                FormatBadges(format: library.item(id: "local:" + e.path)?.format, compact: true)
            }
        }
    }

    private func play(_ e: LocalEntry) {
        if let item = library.item(id: "local:" + e.path) { player.play(item); return }
        #if os(macOS)
        player.playFile(LibraryStore.localURL(e.path))
        #else
        let item = MediaItem(id: "local:" + e.path, source: .local(path: e.path), fileName: e.name, kind: .video,
                             parsedTitle: (e.name as NSString).deletingPathExtension, addedAt: .now)
        player.play(item)
        #endif
    }

    private func load() {
        let dir = LibraryStore.localURL(path)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles])) ?? []
        entries = urls.map { u in
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            return LocalEntry(name: u.lastPathComponent, path: path.isEmpty ? u.lastPathComponent : "\(path)/\(u.lastPathComponent)",
                              isDirectory: v?.isDirectory ?? false, size: Int64(v?.fileSize ?? 0))
        }
        .sorted { a, b in a.isDirectory != b.isDirectory ? a.isDirectory : a.name.localizedStandardCompare(b.name) == .orderedAscending }
    }
}

// MARK: - ネットワークのファイルブラウザ

struct RemoteBrowserView: View {
    let route: RemoteRoute
    @Environment(SourcesStore.self) private var sources
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerModel.self) private var player
    @State private var entries: [RemoteEntry] = []
    @State private var loading = true
    @State private var error: String?
    @State private var addedMessage: String?

    private var source: NetworkSource? { route.sourceID.flatMap { sources.source(id: $0) } }

    var body: some View {
        List {
            if let addedMessage {
                Label(addedMessage, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent)
            }
            ForEach(entries) { e in
                if e.isDirectory {
                    NavigationLink(value: RemoteRoute(sourceID: route.sourceID, path: e.path, title: e.name)) {
                        Label(e.name, systemImage: "folder.fill")
                    }
                } else if e.isVideo || route.sourceID == nil {
                    Button { player.playRemote(e, source: source) } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.name).lineLimit(2)
                                if let size = e.size { Text(Fmt.bytes(size)).font(.caption).foregroundStyle(.secondary) }
                            }
                        } icon: { Image(systemName: "play.rectangle.fill").foregroundStyle(Theme.accent) }
                    }
                    .foregroundStyle(.primary)
                } else {
                    Label(e.name, systemImage: e.isSubtitle ? "captions.bubble" : "doc").foregroundStyle(.secondary)
                }
            }
        }
        .overlay {
            if loading { ProgressView() }
            else if let error { ContentUnavailableView("開けませんでした", systemImage: "wifi.exclamationmark", description: Text(error)) }
            else if entries.isEmpty { ContentUnavailableView("空のフォルダ", systemImage: "folder") }
        }
        .navigationTitle(route.title)
        .toolbar {
            if let source, entries.contains(where: { $0.isVideo || $0.isDirectory }) {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task {
                            let n = await library.addNetworkFolder(source, path: route.path, name: route.title)
                            addedMessage = n > 0 ? "\(n) 本の動画をライブラリに追加しました" : "新しく追加する動画はありませんでした"
                        }
                    } label: { Label("ライブラリに追加", systemImage: "plus.rectangle.on.folder") }
                    .disabled(library.isScanning)
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = entries.isEmpty
        error = nil
        do {
            if let source {
                entries = try await sources.list(source, path: route.path)
            } else {
                entries = try await LANBrowser.list(url: route.path, options: [])
            }
        } catch let e {
            error = e.localizedDescription
        }
        loading = false
    }
}

// MARK: - ソースの追加・編集

struct SourceEditor: View {
    let kind: NetworkSource.Kind
    var existing: NetworkSource?
    var prefillURL: String?
    @Environment(SourcesStore.self) private var sources
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var testing = false
    @State private var testResult: (ok: Bool, message: String)?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名前（例: 自宅 NAS）", text: $name)
                    TextField(kind.placeholder, text: $url)
                        .urlInput()
                } footer: {
                    Text(kind == .webdav
                         ? "Synology は「WebDAV Server」パッケージ、QNAP は「WebDAV」を有効にしてください。フォルダまで含めた URL を入れると、そこを起点に開きます。"
                         : "smb://サーバー名またはIPアドレス/共有名 の形式で入力します。ドメインがある場合はユーザー名を DOMAIN\\user にしてください。")
                }
                Section {
                    TextField("ユーザー名（ゲストは空欄）", text: $username).plainInput()
                    SecureField("パスワード", text: $password)
                    if isInsecureWebDAVAuth {
                        Label("http:// 接続ではユーザー名とパスワードが暗号化されずに送信されます。外部ネットワークでは https:// の使用を推奨します。",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("ログイン")
                }
                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        HStack {
                            Text("接続テスト")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(url.isEmpty || testing)
                    if let r = testResult {
                        Label(r.message, systemImage: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(r.ok ? .green : .orange).font(.footnote)
                    }
                }
            }
            .navigationTitle(existing == nil ? "\(kind.label) を追加" : "\(kind.label) を編集")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        sources.save(draft, password: password)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(url.isEmpty)
                }
            }
            .onAppear {
                if let existing {
                    name = existing.name; url = existing.url; username = existing.username
                    password = sources.password(for: existing)
                } else if let prefillURL {
                    url = prefillURL
                    name = URL(string: prefillURL)?.host ?? ""
                }
            }
        }
    }

    private var isInsecureWebDAVAuth: Bool {
        kind == .webdav
            && url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://")
            && (!username.isEmpty || !password.isEmpty)
    }

    private var draft: NetworkSource {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.contains("://") { u = (kind == .webdav ? "https://" : "smb://") + u }
        let n = name.isEmpty ? (URL(string: u)?.host ?? kind.label) : name
        var s = existing ?? NetworkSource(kind: kind, name: n, url: u, username: username)
        s.name = n; s.url = u; s.username = username
        return s
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let s = draft
        // 一時的に保存してから一覧を試す（パスワードは Keychain 経由で参照するため）
        let wasSaved = sources.source(id: s.id) != nil
        sources.save(s, password: password)
        do {
            let entries = try await sources.list(s, path: s.rootPath)
            testResult = (true, "接続できました（\(entries.count) 項目）")
        } catch let e {
            testResult = (false, e.localizedDescription)
        }
        if !wasSaved { sources.remove(s) }
    }
}

// MARK: - URL を開く

struct OpenStreamSheet: View {
    @Environment(PlayerModel.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://… / rtsp://… / smb://…", text: $url, axis: .vertical)
                        .urlInput()
                        .lineLimit(1...4)
                    if let clip = Platform.pasteboardString, clip.contains("://"), url.isEmpty {
                        Button { url = clip } label: { Label("クリップボードから貼り付け", systemImage: "doc.on.clipboard") }
                    }
                } footer: {
                    Text("HTTP(S)・HLS (.m3u8)・RTSP・RTMP・MMS・UDP などのストリームを開けます。")
                }
            }
            .navigationTitle("ネットワークストリーム")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("再生") {
                        let u = url
                        dismiss()
                        Task { try? await Task.sleep(for: .milliseconds(400)); player.playStream(u) }
                    }
                    .fontWeight(.semibold).disabled(url.isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
