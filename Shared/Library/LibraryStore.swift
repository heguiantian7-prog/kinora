import Foundation
import Observation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import CoreServices
#endif

struct GenreCount: Hashable, Identifiable {
    var id: String { name }
    let name: String
    let count: Int
}

/// 動画ライブラリ。端末内の動画（iOS: Documents、Mac: 登録したフォルダ）とネットワーク上の動画をまとめて管理する。
@MainActor @Observable
final class LibraryStore {
    nonisolated static let documents = URL.documentsDirectory

    /// ローカル動画のパス → URL。iOS は Documents からの相対パス、Mac は絶対パスで持つ。
    nonisolated static func localURL(_ path: String) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : documents.appending(path: path)
    }

    /// Mac: ライブラリとして監視するフォルダ（絶対パス）
    private(set) var localFolders: [String] = LibraryStore.loadLocalFolders()
    /// 一時的に読めない（未マウント・権限拒否）ローカルフォルダの ID プレフィックス
    private(set) var offlineFolderPrefixes: [String] = []

    private(set) var items: [MediaItem] = []
    private(set) var showMetadata: [String: Metadata] = [:]
    private(set) var progress: [String: PlaybackProgress] = [:]

    // 派生インデックス
    private(set) var movies: [MediaItem] = []
    private(set) var shows: [Show] = []
    private(set) var videos: [MediaItem] = []
    private(set) var genres: [GenreCount] = []

    var isScanning = false
    var scanStatus = ""
    var lastError: String?

    @ObservationIgnored weak var sources: SourcesStore?
    @ObservationIgnored private var attemptedShows: Set<String> = []
    @ObservationIgnored private var byID: [String: MediaItem] = [:]
    @ObservationIgnored private var rescanRequested = false
    @ObservationIgnored private var lastScanFinishedAt: Date = .distantPast
    #if os(macOS)
    @ObservationIgnored private var watcher: LocalFolderWatcher?
    @ObservationIgnored private var mountObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var pendingRescanTask: Task<Void, Never>?
    #endif

    nonisolated private static let supportDir: URL = {
        let u = URL.applicationSupportDirectory.appending(path: "Kinora", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    nonisolated private static let libraryFile = supportDir.appending(path: "library.json")
    nonisolated private static let progressFile = supportDir.appending(path: "progress.json")
    nonisolated private static let saveQueue = DispatchQueue(label: "com.kinora.library.save", qos: .utility)

    private struct LibraryFile: Codable {
        var schemaVersion: Int = 1
        var items: [MediaItem]
        var showMetadata: [String: Metadata]
        var attemptedShows: [String]

        enum CodingKeys: String, CodingKey { case schemaVersion, items, showMetadata, attemptedShows }

        init(schemaVersion: Int = 1, items: [MediaItem], showMetadata: [String: Metadata], attemptedShows: [String]) {
            self.schemaVersion = schemaVersion
            self.items = items
            self.showMetadata = showMetadata
            self.attemptedShows = attemptedShows
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
            items = try c.decodeIfPresent([MediaItem].self, forKey: .items) ?? []
            showMetadata = try c.decodeIfPresent([String: Metadata].self, forKey: .showMetadata) ?? [:]
            attemptedShows = try c.decodeIfPresent([String].self, forKey: .attemptedShows) ?? []
        }
    }

    // MARK: - 読み込み / 保存

    func load() {
        if let data = try? Data(contentsOf: Self.libraryFile), !data.isEmpty {
            do {
                let file = try JSONDecoder().decode(LibraryFile.self, from: data)
                items = file.items
                showMetadata = file.showMetadata
                attemptedShows = Set(file.attemptedShows)
            } catch {
                Self.backupCorruptFile(Self.libraryFile)
                lastError = L("ライブラリの読み込みに失敗したため、元のデータを library.json.bak に退避しました。")
            }
        }
        if let data = try? Data(contentsOf: Self.progressFile), !data.isEmpty {
            do {
                progress = try JSONDecoder().decode([String: PlaybackProgress].self, from: data)
            } catch {
                Self.backupCorruptFile(Self.progressFile)
            }
        }
        rebuild()
    }

    private static func backupCorruptFile(_ url: URL) {
        let bak = URL(fileURLWithPath: url.path + ".bak")
        let fm = FileManager.default
        try? fm.removeItem(at: bak)
        try? fm.copyItem(at: url, to: bak)
    }

    func loadAndRefresh() async {
        load()
        #if os(macOS)
        startMonitoring()
        #endif
        await rescan()
    }

    private func save() {
        let file = LibraryFile(items: items, showMetadata: showMetadata, attemptedShows: Array(attemptedShows))
        Self.saveQueue.async {
            if let data = try? JSONEncoder().encode(file) { try? data.write(to: Self.libraryFile, options: .atomic) }
        }
    }

    private func saveProgress() {
        let p = progress
        Self.saveQueue.async {
            if let data = try? JSONEncoder().encode(p) { try? data.write(to: Self.progressFile, options: .atomic) }
        }
    }

    // MARK: - 参照

    func item(id: String) -> MediaItem? { byID[id] }

    func show(id: String) -> Show? { shows.first { $0.id == id } }

    func show(for item: MediaItem) -> Show? { item.showKey.flatMap { show(id: $0) } }

    func progress(for id: String) -> PlaybackProgress? { progress[id] }

    func isWatched(_ id: String) -> Bool { progress[id]?.finished == true }

    /// 外付けドライブの取り外しや権限拒否で現在アクセスできないローカル項目か
    func isOffline(_ item: MediaItem) -> Bool {
        guard item.source.isLocal, !offlineFolderPrefixes.isEmpty else { return false }
        return offlineFolderPrefixes.contains { item.id.hasPrefix($0) }
    }

    func isOffline(_ show: Show) -> Bool {
        !show.episodes.isEmpty && show.episodes.allSatisfy { isOffline($0) }
    }

    /// 番組内の次のエピソード
    func nextEpisode(after item: MediaItem) -> MediaItem? {
        guard let show = show(for: item), let i = show.episodes.firstIndex(where: { $0.id == item.id }),
              i + 1 < show.episodes.count else { return nil }
        return show.episodes[i + 1]
    }

    /// 番組で次に観るべきエピソード（途中のもの > 最後に観た話の次 > 最初の未視聴）
    func upNext(in show: Show) -> MediaItem? {
        if let resumable = show.episodes.filter({ progress[$0.id]?.isResumable == true })
            .max(by: { (progress[$0.id]?.updatedAt ?? .distantPast) < (progress[$1.id]?.updatedAt ?? .distantPast) }) {
            return resumable
        }
        let watched = show.episodes.enumerated().filter { progress[$0.element.id]?.finished == true }
        if let last = watched.max(by: { (progress[$0.element.id]?.updatedAt ?? .distantPast) < (progress[$1.element.id]?.updatedAt ?? .distantPast) }),
           last.offset + 1 < show.episodes.count {
            let next = show.episodes[last.offset + 1]
            if progress[next.id]?.finished != true { return next }
        }
        return show.episodes.first { progress[$0.id]?.finished != true }
    }

    /// 「続きから観る」: 途中の作品と、番組の次のエピソード
    var continueWatching: [MediaItem] {
        var seenShows = Set<String>()
        var result: [(MediaItem, Date)] = []
        let recent = progress.filter { $0.value.updatedAt > .now.addingTimeInterval(-60 * 86400) }
            .sorted { $0.value.updatedAt > $1.value.updatedAt }
        for (id, p) in recent {
            guard let item = byID[id] else { continue }
            if let key = item.showKey {
                guard seenShows.insert(key).inserted, let show = show(id: key), let next = upNext(in: show) else { continue }
                if p.isResumable || p.finished { result.append((next, p.updatedAt)) }
            } else if p.isResumable {
                result.append((item, p.updatedAt))
            }
        }
        return result.prefix(20).map(\.0)
    }

    var recentlyAdded: [MediaItem] {
        Array(items.sorted { $0.addedAt > $1.addedAt }.prefix(24))
    }

    func items(inGenre genre: String) -> (movies: [MediaItem], shows: [Show]) {
        (movies.filter { $0.metadata?.genres.contains(genre) == true },
         shows.filter { $0.metadata?.genres.contains(genre) == true })
    }

    /// 人物（出演・監督など）で横断した作品一覧 — Roon のクレジット横断にあたる
    func credits(personID: Int) -> [(work: CreditWork, role: String)] {
        var result: [(CreditWork, String)] = []
        for m in movies {
            if let r = role(of: personID, in: m.metadata) { result.append((.movie(m), r)) }
        }
        for s in shows {
            if let r = role(of: personID, in: s.metadata) { result.append((.show(s), r)) }
        }
        return result.sorted { ($0.0.year ?? 0) > ($1.0.year ?? 0) }
    }

    private func role(of personID: Int, in meta: Metadata?) -> String? {
        guard let meta else { return nil }
        var roles: [String] = []
        if let c = meta.cast.first(where: { $0.id == personID }) { roles.append(c.character.map { "役: \($0)" } ?? "出演") }
        for c in meta.crew where c.id == personID { roles.append(CrewJob.label(c.job)) }
        return roles.isEmpty ? nil : roles.joined(separator: " · ")
    }

    // MARK: - 進捗

    func updateProgress(_ id: String, position: Double, duration: Double) {
        guard duration > 0, position.isFinite else { return }
        let finished = position / duration >= 0.93 || duration - position < 120 && duration > 600
        let wasFinished = progress[id]?.finished == true
        progress[id] = PlaybackProgress(position: position, duration: duration, updatedAt: .now,
                                        finished: finished || (wasFinished && position < 30))
        saveProgress()
    }

    func setWatched(_ ids: [String], _ watched: Bool) {
        for id in ids {
            let d = progress[id]?.duration ?? byID[id]?.duration ?? 0
            if watched {
                progress[id] = PlaybackProgress(position: d, duration: d, updatedAt: .now, finished: true)
            } else {
                progress[id] = nil
            }
        }
        saveProgress()
    }

    // MARK: - ローカルのスキャン

    private struct LocalFile: Sendable {
        let path: String
        let size: Int64
        let folders: [String]
        let subtitles: [String]
    }

    func rescan() async {
        guard !isScanning else {
            rescanRequested = true
            return
        }
        isScanning = true
        scanStatus = L("ファイルを確認中…")

        let roots = localRoots
        let scan = await Task.detached(priority: .userInitiated) { Self.enumerateLocal(roots: roots) }.value
        let files = scan.files
        if !scan.deniedFolders.isEmpty {
            let names = scan.deniedFolders.map { ($0 as NSString).lastPathComponent }.joined(separator: "・")
            lastError = L("「%@」にアクセスできません。システム設定の「プライバシーとセキュリティ → ファイルおよびフォルダ」で Kinora を許可してください。", names)
        }
        let protectedPrefixes = (scan.deniedFolders + scan.unavailableFolders).map {
            let clean = $0.hasSuffix("/") ? $0 : $0 + "/"
            return "local:" + clean
        }
        offlineFolderPrefixes = protectedPrefixes
        let present = Set(files.map { "local:" + $0.path })
        let before = items.count
        items.removeAll { item in
            guard item.source.isLocal, !present.contains(item.id) else { return false }
            // 一時的にアクセス拒否・未マウント（外付けドライブ取り外し等）のフォルダ配下は消さずに保持する
            return !protectedPrefixes.contains { item.id.hasPrefix($0) }
        }
        var changed = items.count != before

        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(items.count)
        for (i, item) in items.enumerated() { indexByID[item.id] = i }

        var newItems: [MediaItem] = []
        for f in files {
            let id = "local:" + f.path
            if let i = indexByID[id] {
                if items[i].subtitleFiles != f.subtitles { items[i].subtitleFiles = f.subtitles; changed = true }
                continue
            }
            newItems.append(makeItem(id: id, source: .local(path: f.path), fileName: (f.path as NSString).lastPathComponent,
                                     folders: f.folders, size: f.size, subtitles: f.subtitles))
        }
        if !newItems.isEmpty {
            items += newItems
            changed = true
            rebuild()
            await probe(newItems)
        }
        if changed { rebuild(); save() }

        lastScanFinishedAt = .now
        isScanning = false
        scanStatus = ""

        // 作品情報の取得はスキャンロックの外で非同期に行う
        Task { await self.enrichMetadata() }

        // 走査中に別の変更通知が来ていれば取りこぼさず再実行する
        if rescanRequested {
            rescanRequested = false
            await rescan()
        }
    }

    /// 走査するフォルダと、保存するパスを絶対パスにするか
    private var localRoots: [(url: URL, absolute: Bool)] {
        #if os(macOS)
        localFolders.map { (URL(fileURLWithPath: $0, isDirectory: true), true) }
        #else
        [(Self.documents, false)]
        #endif
    }

    nonisolated private static func enumerateLocal(roots: [(url: URL, absolute: Bool)]) -> (files: [LocalFile], deniedFolders: [String], unavailableFolders: [String]) {
        var seen = Set<String>()
        var files: [LocalFile] = []
        var denied: [String] = []
        var unavailable: [String] = []
        let fm = FileManager.default
        for r in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: r.url.path, isDirectory: &isDir), isDir.boolValue else {
                if r.absolute { unavailable.append(r.url.path) }
                continue
            }
            do {
                _ = try fm.contentsOfDirectory(atPath: r.url.path)
            } catch let err as NSError where err.code == NSFileReadNoPermissionError
                || (err.domain == NSPOSIXErrorDomain && (err.code == EPERM || err.code == EACCES)) {
                denied.append(r.url.path)
                continue
            } catch {
                if r.absolute { unavailable.append(r.url.path) }
                continue
            }
            for f in enumerateLocal(root: r.url, absolute: r.absolute) where seen.insert(f.path).inserted {
                files.append(f)
            }
        }
        return (files, denied, unavailable)
    }

    nonisolated private static func enumerateLocal(root rootURL: URL, absolute: Bool) -> [LocalFile] {
        let fm = FileManager.default
        let root = rootURL.resolvingSymlinksInPath()
        let rootComponents = root.pathComponents
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var videos: [(rel: [String], size: Int64)] = []
        var subsByDir: [String: [String]] = [:]
        // 保存用のパス（Mac は絶対パス）
        // 登録されたフォルダの表記のまま保存する（/tmp → /private/tmp などの解決で ID が揺れないように）
        let base = rootURL.path.hasSuffix("/") ? String(rootURL.path.dropLast()) : rootURL.path
        func stored(_ rel: [String]) -> String {
            absolute ? base + "/" + rel.joined(separator: "/") : rel.joined(separator: "/")
        }
        for case let url as URL in e {
            let comps = Array(url.resolvingSymlinksInPath().pathComponents.dropFirst(rootComponents.count))
            guard !comps.isEmpty else { continue }
            let name = comps.last!
            if MediaProbe.isVideo(name) {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0
                videos.append((comps, size))
            } else if MediaProbe.isSubtitle(name) {
                subsByDir[comps.dropLast().joined(separator: "/"), default: []].append(stored(comps))
            }
        }
        let videosPerDir = Dictionary(grouping: videos, by: { $0.rel.dropLast().joined(separator: "/") }).mapValues(\.count)
        return videos.map { v in
            let dir = v.rel.dropLast().joined(separator: "/")
            let subs = matchSubtitles(video: v.rel.last!, candidates: subsByDir[dir] ?? [], onlyVideo: videosPerDir[dir] == 1)
            return LocalFile(path: stored(v.rel), size: v.size, folders: Array(v.rel.dropLast()), subtitles: subs)
        }
    }

    // MARK: - Mac のライブラリフォルダ

    nonisolated private static func loadLocalFolders() -> [String] {
        #if os(macOS)
        if let saved = UserDefaults.standard.stringArray(forKey: "localFolders") { return saved }
        return [URL.moviesDirectory.path]
        #else
        return []
        #endif
    }

    func addLocalFolders(_ urls: [URL]) async {
        let paths = urls.map { $0.standardizedFileURL.path }.filter { !localFolders.contains($0) }
        guard !paths.isEmpty else { return }
        localFolders += paths
        UserDefaults.standard.set(localFolders, forKey: "localFolders")
        #if os(macOS)
        restartFolderWatcher()
        #endif
        await rescan()
    }

    func removeLocalFolder(_ path: String) async {
        localFolders.removeAll { $0 == path }
        UserDefaults.standard.set(localFolders, forKey: "localFolders")
        #if os(macOS)
        restartFolderWatcher()
        #endif
        await rescan()
    }

    #if os(macOS)
    private func startMonitoring() {
        if mountObservers.isEmpty {
            let ws = NSWorkspace.shared.notificationCenter
            let onVolumeChange: @Sendable (Notification) -> Void = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.restartFolderWatcher()
                    self?.scheduleRescan(delay: 0.6)
                }
            }
            mountObservers.append(ws.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main, using: onVolumeChange))
            mountObservers.append(ws.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main, using: onVolumeChange))
            mountObservers.append(NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, Date.now.timeIntervalSince(self.lastScanFinishedAt) >= 300 else { return }
                    self.scheduleRescan(delay: 0.5)
                }
            })
        }
        restartFolderWatcher()
    }

    private func restartFolderWatcher() {
        watcher?.stop()
        let existing = localFolders.filter { FileManager.default.fileExists(atPath: $0) }
        guard !existing.isEmpty else { watcher = nil; return }
        watcher = LocalFolderWatcher(paths: existing) { [weak self] in
            Task { @MainActor [weak self] in self?.scheduleRescan(delay: 0.8) }
        }
    }

    private func scheduleRescan(delay: Double) {
        pendingRescanTask?.cancel()
        pendingRescanTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.rescan()
        }
    }
    #endif

    func localItemCount(inFolder folder: String) -> Int {
        // /tmp と /private/tmp のような表記揺れも同じフォルダとして数える
        let forms = Set([folder, URL(fileURLWithPath: folder).standardizedFileURL.path, URL(fileURLWithPath: folder).resolvingSymlinksInPath().path])
            .map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        return items.filter { item in
            guard case .local(let p) = item.source else { return false }
            return forms.contains { p.hasPrefix($0) }
        }.count
    }

    nonisolated static func matchSubtitles(video: String, candidates: [String], onlyVideo: Bool) -> [String] {
        let base = (video as NSString).deletingPathExtension.lowercased()
        let matched = candidates.filter { (($0 as NSString).lastPathComponent.lowercased()).hasPrefix(base) }
        return (matched.isEmpty && onlyVideo ? candidates : matched).sorted()
    }

    private func makeItem(id: String, source: MediaSource, fileName: String, folders: [String], size: Int64?, subtitles: [String]) -> MediaItem {
        let p = FilenameParser.parse(fileName: fileName, folders: folders)
        return MediaItem(
            id: id, source: source, fileName: fileName, kind: p.kind, parsedTitle: p.title, year: p.year,
            showTitle: p.showTitle, season: p.season, episode: p.episode, episodeTitle: p.episodeTitle,
            format: size.map { VideoFormat(container: MediaProbe.containerName(for: fileName), fileSize: $0) },
            addedAt: .now, subtitleFiles: subtitles, folder: folders.joined(separator: "/")
        )
    }

    /// 技術情報の解析（同時に 3 本まで）
    private func probe(_ targets: [MediaItem]) async {
        var done = 0
        let jobs = targets.map { (id: $0.id, fileName: $0.fileName, size: $0.format?.fileSize, media: sources?.resolve($0)) }
        await withTaskGroup(of: (String, VideoFormat?).self) { group in
            var next = 0
            func enqueue(_ group: inout TaskGroup<(String, VideoFormat?)>) {
                guard next < jobs.count else { return }
                let job = jobs[next]
                next += 1
                group.addTask {
                    guard let media = job.media else { return (job.id, nil) }
                    return (job.id, await MediaProbe.probe(media, fileName: job.fileName, fileSize: job.size))
                }
            }
            var indexByID: [String: Int] = [:]
            indexByID.reserveCapacity(items.count)
            for (i, item) in items.enumerated() { indexByID[item.id] = i }
            for _ in 0..<3 { enqueue(&group) }
            while let (id, format) = await group.next() {
                done += 1
                scanStatus = "解析中 \(done)/\(targets.count)"
                if let format {
                    if let i = indexByID[id], items.indices.contains(i), items[i].id == id {
                        items[i].format = format
                    } else if let i = items.firstIndex(where: { $0.id == id }) {
                        items[i].format = format
                    }
                }
                enqueue(&group)
            }
        }
    }

    func reprobe(_ item: MediaItem) async {
        await probe([item])
        rebuild(); save()
    }

    // MARK: - 取り込み・追加・削除

    static var importTypes: [UTType] { [.movie, .video, .audiovisualContent, UTType(filenameExtension: "mkv") ?? .movie, .data] }

    /// ファイル App から選んだ動画を Documents/Imported にコピー
    @discardableResult
    func importFiles(_ urls: [URL]) async -> [String] {
        let dest = Self.documents.appending(path: "Imported", directoryHint: .isDirectory)
        let paths = await Task.detached(priority: .userInitiated) { () -> [String] in
            try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            var out: [String] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var target = dest.appending(path: url.lastPathComponent)
                var n = 2
                while FileManager.default.fileExists(atPath: target.path) {
                    let base = url.deletingPathExtension().lastPathComponent
                    target = dest.appending(path: "\(base) \(n).\(url.pathExtension)")
                    n += 1
                }
                if (try? FileManager.default.copyItem(at: url, to: target)) != nil {
                    out.append("Imported/" + target.lastPathComponent)
                }
            }
            return out
        }.value
        await rescan()
        return paths.map { "local:" + $0 }
    }

    /// ネットワーク上のフォルダをライブラリに追加
    func addNetworkFolder(_ source: NetworkSource, path: String, name: String) async -> Int {
        guard let sources else { return 0 }
        isScanning = true
        scanStatus = "\(name) を走査中…"
        defer { isScanning = false; scanStatus = "" }
        let found = await sources.collectVideos(source, path: path, folders: [name])
        var newItems: [MediaItem] = []
        for (entry, folders, subs) in found {
            let id = "net:\(source.id.uuidString):\(entry.path)"
            guard byID[id] == nil else { continue }
            let subPaths = Self.matchSubtitles(video: entry.name, candidates: subs.map(\.path), onlyVideo: false)
            newItems.append(makeItem(id: id, source: .network(sourceID: source.id, path: entry.path), fileName: entry.name,
                                     folders: folders, size: entry.size, subtitles: subPaths))
        }
        guard !newItems.isEmpty else { return 0 }
        items += newItems
        rebuild()
        await probe(newItems)
        rebuild(); save()
        Task { await enrichMetadata() }
        return newItems.count
    }

    func removeItems(ofSource id: UUID) {
        items.removeAll { if case .network(let s, _) = $0.source { s == id } else { false } }
        rebuild(); save()
    }

    func delete(_ item: MediaItem) {
        if case .local(let path) = item.source {
            for s in item.subtitleFiles where item.subtitleFiles.count == 1 || s.lowercased().hasPrefix((path as NSString).deletingPathExtension.lowercased()) {
                Self.removeFile(Self.localURL(s))
            }
            Self.removeFile(Self.localURL(path))
        }
        items.removeAll { $0.id == item.id }
        progress[item.id] = nil
        rebuild(); save(); saveProgress()
        Task { await ImageCache.shared.removeThumbnail(for: item.id) }
    }

    /// Mac はゴミ箱へ、iOS は削除
    nonisolated private static func removeFile(_ url: URL) {
        #if os(macOS)
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        #else
        try? FileManager.default.removeItem(at: url)
        #endif
    }

    func addSubtitleFile(_ url: URL, to item: MediaItem) async -> String? {
        guard case .local(let path) = item.source else { return nil }
        #if os(macOS)
        // Mac では元のファイルをその場で参照する（動画フォルダにコピーしない）
        let abs = url.standardizedFileURL.path
        if let i = items.firstIndex(where: { $0.id == item.id }), !items[i].subtitleFiles.contains(abs) {
            items[i].subtitleFiles.append(abs)
            rebuild(); save()
        }
        return abs
        #else
        let dir = (path as NSString).deletingLastPathComponent
        let base = (item.fileName as NSString).deletingPathExtension
        let name = "\(base).\(url.lastPathComponent)"
        let rel = dir.isEmpty ? name : "\(dir)/\(name)"
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let target = Self.localURL(rel)
        try? FileManager.default.removeItem(at: target)
        guard (try? FileManager.default.copyItem(at: url, to: target)) != nil else { return nil }
        if let i = items.firstIndex(where: { $0.id == item.id }), !items[i].subtitleFiles.contains(rel) {
            items[i].subtitleFiles.append(rel)
            rebuild(); save()
        }
        return rel
        #endif
    }

    // MARK: - メタデータ（TMDB）

    var tmdb: TMDBClient? {
        let key = Keychain.tmdbKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        return TMDBClient(credential: key, language: UserDefaults.standard.string(forKey: "metadataLanguage") ?? "ja-JP")
    }

    @ObservationIgnored private var enriching = false

    func enrichMetadata(force: Bool = false) async {
        guard let client = tmdb, !enriching else { return }
        enriching = true
        defer { enriching = false }
        if force {
            for i in items.indices where items[i].metadata == nil { items[i].metadataAttempted = false }
            attemptedShows.removeAll()
        }

        let movieTargets = items.filter { $0.kind == .movie && $0.metadata == nil && !$0.metadataAttempted }
        for (n, item) in movieTargets.enumerated() {
            scanStatus = "作品情報を取得中 \(n + 1)/\(movieTargets.count)"
            var meta: Metadata?
            do {
                if let best = try await client.searchMovie(item.parsedTitle, year: item.year).first {
                    meta = try await client.movie(id: best.id)
                }
            } catch TMDBClient.TMDBError.invalidKey {
                lastError = TMDBClient.TMDBError.invalidKey.errorDescription
                scanStatus = ""
                return
            } catch { continue }
            if let i = items.firstIndex(where: { $0.id == item.id }) {
                items[i].metadata = meta
                items[i].metadataAttempted = true
            }
            if n % 5 == 4 { rebuild() }
        }

        let showKeys = Set(items.compactMap(\.showKey)).filter { showMetadata[$0] == nil && !attemptedShows.contains($0) }
        for (n, key) in showKeys.enumerated() {
            guard let title = items.first(where: { $0.showKey == key })?.showTitle else { continue }
            scanStatus = "番組情報を取得中 \(n + 1)/\(showKeys.count)"
            attemptedShows.insert(key)
            guard let best = try? await client.searchTV(title).first,
                  let meta = try? await client.tv(id: best.id) else { continue }
            await applyShow(meta, key: key, client: client)
        }
        scanStatus = ""
        rebuild(); save()
    }

    private func applyShow(_ meta: Metadata, key: String, client: TMDBClient) async {
        showMetadata[key] = meta
        let seasons = Set(items.filter { $0.showKey == key }.map { $0.season ?? 1 })
        for s in seasons {
            guard let eps = try? await client.season(showID: meta.tmdbID, season: s) else { continue }
            for i in items.indices where items[i].showKey == key && (items[i].season ?? 1) == s {
                if let e = items[i].episode, let m = eps[e] { items[i].metadata = m }
            }
        }
    }

    /// 手動でのメタデータ修正
    func applyMatch(_ result: TMDBClient.SearchResult, asShow: Bool, to item: MediaItem) async throws {
        guard let client = tmdb else { return }
        if asShow {
            let meta = try await client.tv(id: result.id)
            let key = item.showKey ?? MediaItem.normalize(meta.title)
            if item.showKey == nil, let i = items.firstIndex(where: { $0.id == item.id }) {
                items[i].kind = .episode
                items[i].showTitle = meta.title
                items[i].season = items[i].season ?? 1
                items[i].episode = items[i].episode ?? 1
            }
            await applyShow(meta, key: key, client: client)
        } else {
            let meta = try await client.movie(id: result.id)
            if let i = items.firstIndex(where: { $0.id == item.id }) {
                items[i].kind = .movie
                items[i].metadata = meta
                items[i].metadataAttempted = true
                items[i].showTitle = nil
                items[i].season = nil
                items[i].episode = nil
            }
        }
        rebuild(); save()
    }

    func clearMetadata(_ item: MediaItem) {
        if let key = item.showKey { showMetadata[key] = nil; attemptedShows.insert(key) }
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].metadata = nil; items[i].metadataAttempted = true }
        rebuild(); save()
    }

    // MARK: - インデックス

    private func rebuild() {
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        movies = items.filter { $0.kind == .movie }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        videos = items.filter { $0.kind == .video }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        let episodes = items.filter { $0.kind == .episode && $0.showKey != nil }
        shows = Dictionary(grouping: episodes, by: { $0.showKey! }).map { key, eps in
            let sorted = eps.sorted { (($0.season ?? 1), ($0.episode ?? 0), $0.fileName) < (($1.season ?? 1), ($1.episode ?? 0), $1.fileName) }
            let meta = showMetadata[key]
            return Show(id: key, title: meta?.title ?? sorted[0].showTitle ?? key, episodes: sorted, metadata: meta)
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        var counts: [String: Int] = [:]
        for m in movies { for g in m.metadata?.genres ?? [] { counts[g, default: 0] += 1 } }
        for s in shows { for g in s.metadata?.genres ?? [] { counts[g, default: 0] += 1 } }
        genres = counts.map { GenreCount(name: $0.key, count: $0.value) }.sorted { $0.count > $1.count }
    }
}

// MARK: - クレジット

enum CreditWork: Hashable, Identifiable {
    case movie(MediaItem), show(Show)

    var id: String {
        switch self {
        case .movie(let m): m.id
        case .show(let s): "show:" + s.id
        }
    }
    var year: Int? {
        switch self {
        case .movie(let m): m.displayYear
        case .show(let s): s.year
        }
    }
}

enum CrewJob {
    static func label(_ job: String) -> String {
        switch job {
        case "Director": L("監督")
        case "Screenplay": L("脚本")
        case "Writer": L("脚本")
        case "Novel": L("原作")
        case "Story": L("原案")
        case "Original Music Composer", "Music": L("音楽")
        case "Director of Photography": L("撮影")
        case "Producer": L("製作")
        default: job
        }
    }
}

#if os(macOS)
/// FSEvents で登録フォルダ配下の追加・削除・リネームを監視する
private final class LocalFolderWatcher {
    private final class CallbackBox {
        private let lock = NSLock()
        private var handler: (@Sendable () -> Void)?

        init(_ handler: @escaping @Sendable () -> Void) { self.handler = handler }

        func fire() {
            lock.lock()
            let h = handler
            lock.unlock()
            h?()
        }

        func invalidate() {
            lock.lock()
            handler = nil
            lock.unlock()
        }
    }

    private var stream: FSEventStreamRef?
    private let box: CallbackBox
    private let queue = DispatchQueue(label: "com.kinora.fsevents", qos: .utility)

    init(paths: [String], onChange: @escaping @Sendable () -> Void) {
        let box = CallbackBox(onChange)
        self.box = box
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { ptr in
                guard let ptr else { return nil }
                return UnsafeRawPointer(Unmanaged<CallbackBox>.fromOpaque(ptr).retain().toOpaque())
            },
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<CallbackBox>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue().fire()
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagIgnoreSelf)
        if let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) {
            FSEventStreamSetDispatchQueue(s, queue)
            FSEventStreamStart(s)
            stream = s
        }
    }

    func stop() {
        box.invalidate()
        guard let s = stream else { return }
        stream = nil
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }

    deinit { stop() }
}
#endif
