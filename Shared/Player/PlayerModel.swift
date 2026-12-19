import AVFoundation
import AVKit
import MediaPlayer
import Observation
#if os(iOS)
import Photos
#endif
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

enum SubtitleSelection: Hashable {
    case off
    case embedded(Int)
    case external(Int)
}

enum SleepTimer: Hashable {
    case minutes(Int)
    case endOfItem
}

@MainActor @Observable
final class PlayerModel: NSObject {
    // 再生対象
    private(set) var item: MediaItem?
    private(set) var media: ResolvedMedia?
    private(set) var engineKind: EngineKind = .avfoundation
    private(set) var engineGeneration = 0
    @ObservationIgnored private(set) var engine: PlaybackEngine?
    var isPresented = false {
        didSet { if isPresented && !oldValue { onPresent?() } }
    }
    /// Mac: 再生ウインドウを開く
    @ObservationIgnored var onPresent: (() -> Void)?

    // 状態
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var rate: Float = 1
    var fit: VideoFit = .fit { didSet { engine?.fit = fit } }
    var aspectOverride: String? { didSet { engine?.aspectOverride = aspectOverride } }

    // トラック
    private(set) var audioTracks: [TrackOption] = []
    private(set) var subtitleTracks: [TrackOption] = []
    private(set) var currentAudio: Int?
    private(set) var subtitleSelection: SubtitleSelection = .off
    private(set) var externalSubtitles: [SubtitleDocument] = []
    private(set) var subtitleText: String?
    private(set) var chapters: [Chapter] = []
    var subtitleDelay: Double = 0 { didSet { if engine?.supportsDelays == true { engine?.subtitleDelay = subtitleDelay } } }
    var audioDelay: Double = 0 { didSet { engine?.audioDelay = audioDelay } }

    // VLC 的な機能
    private(set) var loopA: Double?
    private(set) var loopB: Double?
    private(set) var sleepTimer: SleepTimer?
    private(set) var sleepDeadline: Date?
    var repeatOne = false
    var isLocked = false
    var orientationLocked = false
    /// アプリ内の音量（Mac。iOS は本体の音量を使う）
    var volume: Float = UserDefaults.standard.object(forKey: "volume") as? Float ?? 1 {
        didSet { engine?.volume = isMuted ? 0 : volume; UserDefaults.standard.set(volume, forKey: "volume") }
    }
    var isMuted = false { didSet { engine?.volume = isMuted ? 0 : volume } }
    /// Mac: 最近開いたファイル
    private(set) var recentFiles: [String] = UserDefaults.standard.stringArray(forKey: "recentFiles") ?? []

    // 通知・オーバーレイ
    private(set) var errorMessage: String?
    private(set) var resumedFrom: Double?
    private(set) var upNext: MediaItem?
    private(set) var toast: String?
    private(set) var pipActive = false
    private(set) var lastSnapshot: URL?

    @ObservationIgnored weak var library: LibraryStore?
    @ObservationIgnored weak var sources: SourcesStore?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var handledEnd = false
    @ObservationIgnored private var fellBack = false
    @ObservationIgnored private var pipController: AVPictureInPictureController?
    @ObservationIgnored private var pipObservation: NSKeyValueObservation?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var dismissedUpNext: String?
    @ObservationIgnored private var nowPlayingArtwork: MPMediaItemArtwork?

    override init() {
        super.init()
        setupRemoteCommands()
        #if os(iOS)
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(routeChanged(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        #endif
    }

    // MARK: - 開始・終了

    func play(_ item: MediaItem, from start: Double? = nil) {
        guard let media = sources?.resolve(item) else {
            show(error: "この動画の場所が見つかりません（ネットワークソースが削除された可能性があります）")
            return
        }
        teardownEngine()
        self.item = item
        self.media = media
        resetState()

        var startAt = start ?? 0
        if start == nil, let p = library?.progress(for: item.id), p.isResumable {
            let policy = UserDefaults.standard.string(forKey: "resumePolicy") ?? "auto"
            if policy == "auto" {
                startAt = max(0, p.position - 3)
                resumedFrom = startAt
                Task { try? await Task.sleep(for: .seconds(7)); resumedFrom = nil }
            }
        }

        activateSession()
        startEngine(chooseEngine(item: item, media: media), at: startAt)
        loadExternalSubtitles()
        updateNowPlaying(full: true)
        #if os(iOS)
        Orientation.enterPlayer(portraitVideo: (item.format?.height ?? 0) > (item.format?.width ?? 1))
        #endif
        isPresented = true
        startTimer()
    }

    /// URL を直接開く（VLC の「ネットワークストリームを開く」）
    func playStream(_ urlString: String, title: String? = nil) {
        let s = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: s), url.scheme != nil else { show(error: "URL の形式が正しくありません"); return }
        sources?.addRecentStream(s)
        let name = title ?? (url.lastPathComponent.isEmpty ? (url.host ?? s) : url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent)
        let item = MediaItem(id: "stream:" + s, source: .stream(url: s), fileName: name, kind: .video,
                             parsedTitle: (name as NSString).deletingPathExtension, addedAt: .now)
        play(item)
    }

    /// Finder などから渡されたファイルを開く（VLC の「ファイルを開く」）。ライブラリにあればその情報で再生する。
    func playFile(_ url: URL) {
        let path = url.standardizedFileURL.path
        noteRecent(path)
        let resolved = url.resolvingSymlinksInPath().path
        if let known = library?.item(id: "local:" + path) ?? library?.item(id: "local:" + resolved) { play(known); return }
        let name = url.lastPathComponent
        let dir = url.deletingLastPathComponent()
        let p = FilenameParser.parse(fileName: name, folders: [dir.lastPathComponent])
        // 同じフォルダの字幕ファイルを拾う
        let siblings = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        let subs = siblings.filter(MediaProbe.isSubtitle).map { dir.appending(path: $0).path }
        let videoCount = siblings.filter(MediaProbe.isVideo).count
        let item = MediaItem(id: "local:" + path, source: .local(path: path), fileName: name,
                             kind: p.kind == .episode ? .episode : .video, parsedTitle: p.title, year: p.year,
                             showTitle: p.showTitle, season: p.season, episode: p.episode, episodeTitle: p.episodeTitle,
                             format: nil, addedAt: .now,
                             subtitleFiles: LibraryStore.matchSubtitles(video: name, candidates: subs, onlyVideo: videoCount == 1))
        play(item)
    }

    /// Mac: 続けて再生するファイル（複数ファイルを開いたとき）
    @ObservationIgnored var fileQueue: [URL] = []

    /// Finder・ドラッグ＆ドロップ・「開く」から渡された URL をまとめて処理する
    func open(_ urls: [URL]) {
        var videos: [URL] = []
        var folders: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            if u.isFileURL, FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                folders.append(u)
            } else if u.isFileURL, MediaProbe.isSubtitle(u.lastPathComponent) {
                if item != nil { Task { await addSubtitleFile(u) } }
            } else if u.isFileURL {
                videos.append(u)
            } else {
                playStream(u.absoluteString)
                return
            }
        }
        if !folders.isEmpty { Task { await library?.addLocalFolders(folders) } }
        guard let first = videos.first else { return }
        fileQueue = Array(videos.dropFirst())
        playFile(first)
    }

    /// 次のエピソード、またはキューの次のファイル
    var canPlayNext: Bool {
        guard let item else { return false }
        return !fileQueue.isEmpty || (item.kind == .episode && library?.nextEpisode(after: item) != nil)
    }

    func playNext() {
        guard let item else { return }
        if item.kind == .episode, let next = library?.nextEpisode(after: item) {
            saveProgress(ended: true)
            play(next, from: 0)
        } else if !fileQueue.isEmpty {
            saveProgress()
            playFile(fileQueue.removeFirst())
        }
    }

    private func noteRecent(_ path: String) {
        recentFiles.removeAll { $0 == path }
        recentFiles.insert(path, at: 0)
        recentFiles = Array(recentFiles.prefix(12))
        UserDefaults.standard.set(recentFiles, forKey: "recentFiles")
    }

    func clearRecentFiles() {
        recentFiles = []
        UserDefaults.standard.removeObject(forKey: "recentFiles")
    }

    /// ネットワークブラウザから一時的に再生
    func playRemote(_ entry: RemoteEntry, source: NetworkSource?) {
        let item = MediaItem(
            id: source.map { "net:\($0.id.uuidString):\(entry.path)" } ?? "stream:" + entry.path,
            source: source.map { .network(sourceID: $0.id, path: entry.path) } ?? .stream(url: entry.path),
            fileName: entry.name, kind: .video, parsedTitle: (entry.name as NSString).deletingPathExtension,
            format: entry.size.map { VideoFormat(container: MediaProbe.containerName(for: entry.name), fileSize: $0) },
            addedAt: .now
        )
        play(library?.item(id: item.id) ?? item)
    }

    func close() {
        saveProgress()
        fileQueue = []
        teardownEngine()
        timer?.invalidate()
        timer = nil
        item = nil
        media = nil
        isPresented = false
        isLocked = false
        orientationLocked = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #if os(iOS)
        Orientation.exitPlayer()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #else
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
    }

    private func resetState() {
        time = 0; duration = item?.duration ?? 0
        isPlaying = false; isBuffering = true
        audioTracks = []; subtitleTracks = []; currentAudio = nil
        subtitleSelection = .off; externalSubtitles = []; subtitleText = nil; chapters = []
        subtitleDelay = 0; audioDelay = 0
        loopA = nil; loopB = nil
        resumedFrom = nil; upNext = nil; errorMessage = nil
        handledEnd = false; fellBack = false; dismissedUpNext = nil
        aspectOverride = nil
        rate = Float(UserDefaults.standard.object(forKey: "defaultRate") as? Double ?? 1)
        nowPlayingArtwork = nil
    }

    private func chooseEngine(item: MediaItem, media: ResolvedMedia) -> EngineKind {
        guard VLCSupport.isAvailable else { return .avfoundation }
        if media.vlcOnly { return .vlc }
        let pref = EngineKind(rawValue: UserDefaults.standard.string(forKey: "enginePreference") ?? "auto") ?? .auto
        if pref != .auto { return pref }
        if let f = item.format, f.videoCodec != nil { return f.isNativelyPlayable ? .avfoundation : .vlc }
        let container = MediaProbe.containerName(for: item.fileName)
        if ["MP4", "M4V", "MOV", "HLS"].contains(container) { return .avfoundation }
        if case .stream(let s) = item.source, let scheme = URL(string: s)?.scheme?.lowercased(),
           scheme.hasPrefix("http"), container == "ストリーム" { return .avfoundation }
        return .vlc
    }

    private func startEngine(_ kind: EngineKind, at start: Double) {
        guard let media else { return }
        let e: PlaybackEngine
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        e = kind == .vlc ? VLCEngine() : AVEngine()
        #else
        e = AVEngine()
        #endif
        engine = e
        engineKind = e.kind
        engineGeneration += 1
        e.rate = rate
        e.fit = fit
        e.volume = isMuted ? 0 : volume
        e.load(media, startAt: start)
        e.play()
        pipController = e.makePiPController()
        pipController?.delegate = self
        pipObservation = pipController?.observe(\.isPictureInPictureActive, options: [.new]) { [weak self] c, _ in
            let active = c.isPictureInPictureActive
            Task { @MainActor in self?.pipActive = active }
        }
    }

    private func teardownEngine() {
        pipObservation = nil
        pipController = nil
        pipActive = false
        engine?.stop()
        engine = nil
    }

    // MARK: - 定期更新

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard let engine, let item else { return }
        ticks += 1
        let s = engine.status
        time = s.time
        if s.duration > 0 { duration = s.duration }
        isPlaying = s.isPlaying
        isBuffering = s.isBuffering && s.error == nil

        if case .external(let i) = subtitleSelection, externalSubtitles.indices.contains(i) {
            let text = externalSubtitles[i].text(at: time - subtitleDelay)
            if text != subtitleText { subtitleText = text }
        } else if subtitleText != nil { subtitleText = nil }

        if let a = loopA, let b = loopB, time >= b { engine.seek(to: a, accurate: true) }

        if let d = sleepDeadline, Date.now >= d {
            pause()
            sleepTimer = nil; sleepDeadline = nil
            flash("スリープタイマーで一時停止しました")
        }

        if ticks % 5 == 0 { refreshTracks() }
        if ticks % 10 == 0 { updateNowPlaying(full: false) }
        if ticks % 50 == 0 { saveProgress() }

        if let error = s.error, !handledEnd { handleError(error); return }
        if s.ended && !handledEnd { handledEnd = true; handleEnd(); return }

        // 終盤で次のエピソードを提案
        if upNext == nil, item.kind == .episode, duration > 120, duration - time < 25, dismissedUpNext != item.id,
           UserDefaults.standard.object(forKey: "autoplayNext") as? Bool ?? true,
           let next = library?.nextEpisode(after: item) {
            upNext = next
        }
    }

    private func refreshTracks() {
        guard let engine else { return }
        let a = engine.audioTracks, st = engine.subtitleTracks
        if a != audioTracks { audioTracks = a }
        if st != subtitleTracks { subtitleTracks = st }
        currentAudio = engine.currentAudioTrack
        if case .external = subtitleSelection {} else {
            let sel: SubtitleSelection = engine.currentSubtitleTrack.map { .embedded($0) } ?? .off
            if sel != subtitleSelection { subtitleSelection = sel }
        }
        if chapters.isEmpty || ticks % 50 == 0 {
            let c = engine.chapters
            if c != chapters { chapters = c }
        }
    }

    private func handleError(_ message: String) {
        // AVFoundation で開けなければ libVLC で開き直す
        if engineKind == .avfoundation, VLCSupport.isAvailable, !fellBack {
            fellBack = true
            let at = time
            teardownEngine()
            startEngine(.vlc, at: at)
            loadExternalSubtitles()
            flash("AVFoundation で開けなかったため libVLC に切り替えました")
            return
        }
        handledEnd = true
        show(error: message)
    }

    private func handleEnd() {
        saveProgress(ended: true)
        if repeatOne { handledEnd = false; engine?.seek(to: 0, accurate: true); engine?.play(); return }
        if sleepTimer == .endOfItem { sleepTimer = nil; close(); return }
        if !fileQueue.isEmpty { playFile(fileQueue.removeFirst()); return }
        if let item, UserDefaults.standard.object(forKey: "autoplayNext") as? Bool ?? true,
           let next = upNext ?? (item.kind == .episode ? library?.nextEpisode(after: item) : nil),
           dismissedUpNext != item.id {
            play(next, from: 0)
            return
        }
        close()
    }

    private func saveProgress(ended: Bool = false) {
        guard let item, duration > 0 else { return }
        if case .stream = item.source, library?.item(id: item.id) == nil, duration < 1 { return }
        library?.updateProgress(item.id, position: ended ? duration : time, duration: duration)
    }

    // MARK: - 操作

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        engine?.play()
        isPlaying = true
        updateNowPlaying(full: false)
    }

    func pause() {
        engine?.pause()
        isPlaying = false
        saveProgress()
        updateNowPlaying(full: false)
    }

    func seek(to t: Double, accurate: Bool = true) {
        let target = duration > 0 ? min(max(0, t), duration - 0.5) : max(0, t)
        engine?.seek(to: target, accurate: accurate)
        time = target
        handledEnd = false
        updateNowPlaying(full: false)
    }

    func skip(by delta: Double) { seek(to: time + delta) }

    func setRate(_ r: Float) {
        rate = r
        engine?.rate = r
        updateNowPlaying(full: false)
    }

    func selectAudio(_ id: Int) {
        engine?.selectAudioTrack(id)
        currentAudio = id
    }

    func selectSubtitle(_ sel: SubtitleSelection) {
        switch sel {
        case .off: engine?.selectSubtitleTrack(nil)
        case .embedded(let id): engine?.selectSubtitleTrack(id)
        case .external: engine?.selectSubtitleTrack(nil)
        }
        subtitleSelection = sel
        subtitleText = nil
    }

    func jump(to chapter: Chapter) { seek(to: chapter.start) }

    var currentChapter: Chapter? { chapters.last { $0.start <= time + 0.5 } }

    func cycleFit() {
        let all = VideoFit.allCases
        fit = all[(all.firstIndex(of: fit)! + 1) % all.count]
        flash(fit.label)
    }

    func markLoopPoint() {
        if loopA == nil { loopA = time; flash("A 地点を設定") }
        else if loopB == nil, time > (loopA ?? 0) + 0.5 { loopB = time; flash("A-B リピート中") }
        else { clearLoop() }
    }

    func clearLoop() {
        loopA = nil; loopB = nil
        flash("A-B リピートを解除")
    }

    func setSleepTimer(_ t: SleepTimer?) {
        sleepTimer = t
        switch t {
        case .minutes(let m): sleepDeadline = .now.addingTimeInterval(Double(m) * 60); flash("\(m) 分後に停止します")
        case .endOfItem: sleepDeadline = nil; flash("この動画の終わりで停止します")
        case nil: sleepDeadline = nil; flash("スリープタイマーを解除")
        }
    }

    func dismissUpNext() {
        dismissedUpNext = item?.id
        upNext = nil
    }

    func playUpNext() {
        guard let next = upNext else { return }
        saveProgress(ended: true)
        play(next, from: 0)
    }

    func togglePiP() {
        guard let pip = pipController else { return }
        pip.isPictureInPictureActive ? pip.stopPictureInPicture() : pip.startPictureInPicture()
    }

    /// AirPlay の出力先を選ぶための AVPlayer（AVFoundation 再生中のみ）
    var avPlayer: AVPlayer? { (engine as? AVEngine)?.avPlayer }

    var supportsPiP: Bool { engine?.supportsPiP == true && pipController != nil }
    var supportsDelays: Bool { engine?.supportsDelays == true }

    /// 再生中のエンジンを切り替える（同じ位置から）
    func switchEngine(to kind: EngineKind) {
        guard kind != engineKind, item != nil else { return }
        if kind == .avfoundation, media?.vlcOnly == true { flash("このソースは libVLC でしか開けません"); return }
        let at = time
        teardownEngine()
        fellBack = true
        startEngine(kind, at: at)
        loadExternalSubtitles()
        flash("\(kind.label) に切り替えました")
    }

    // MARK: - 字幕ファイル

    private func loadExternalSubtitles() {
        guard let item, let sources, let engine else { return }
        let subs = sources.subtitleURLs(item)
        guard !subs.isEmpty else { return }
        if engine.kind == .vlc {
            for s in subs { _ = engine.addExternalSubtitle(s) }
            return
        }
        let generation = engineGeneration
        Task {
            var docs: [SubtitleDocument] = []
            for s in subs {
                if let d = await SubtitleDocument.load(url: s.url, headers: s.headers) { docs.append(d) }
            }
            guard generation == engineGeneration, !docs.isEmpty else { return }
            externalSubtitles = docs
            if UserDefaults.standard.object(forKey: "autoSubtitles") as? Bool ?? true, case .off = subtitleSelection {
                selectSubtitle(.external(0))
            }
        }
    }

    /// 再生中に字幕ファイルを追加（ファイル App から選択）
    func addSubtitleFile(_ url: URL) async {
        guard let item, let engine else { return }
        var target = ResolvedMedia(url: url, sourceLabel: "")
        if let rel = await library?.addSubtitleFile(url, to: item) {
            target = ResolvedMedia(url: LibraryStore.localURL(rel), sourceLabel: "")
            if let updated = library?.item(id: item.id) { self.item = updated }
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if engine.kind == .vlc {
            if engine.addExternalSubtitle(target) { flash("字幕を読み込みました") }
        } else if let doc = await SubtitleDocument.load(url: target.url) {
            externalSubtitles.append(doc)
            selectSubtitle(.external(externalSubtitles.count - 1))
            flash("字幕を読み込みました（\(doc.cues.count) 行）")
        } else {
            flash("字幕ファイルを読み込めませんでした")
        }
    }

    // MARK: - スナップショット

    func takeSnapshot() async {
        guard let img = await engine?.snapshot() else { flash("スナップショットを撮れませんでした"); return }
        #if os(macOS)
        // VLC と同じく画像ファイルとして保存（ピクチャ › Kinora）
        let dir = URL.picturesDirectory.appending(path: "Kinora", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "-")
        let base = (item?.title ?? "Kinora").replacingOccurrences(of: "/", with: "-")
        let file = dir.appending(path: "\(base) \(Fmt.time(time).replacingOccurrences(of: ":", with: "-")) \(stamp).png")
        if let data = img.png(), (try? data.write(to: file)) != nil {
            lastSnapshot = file
            flash("スナップショットをピクチャ › Kinora に保存しました")
        } else {
            flash("保存に失敗しました")
        }
        #else
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { flash("写真への保存が許可されていません"); return }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAsset(from: img) }
            flash("スナップショットを写真に保存しました")
        } catch {
            flash("保存に失敗しました")
        }
        #endif
    }

    // MARK: - 通知

    func flash(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled { toast = nil }
        }
    }

    func show(error: String) {
        errorMessage = error
    }

    func clearError() { errorMessage = nil }

    // MARK: - バックグラウンド

    func handleScenePhase(_ phase: ScenePhase) {
        #if os(macOS)
        // Mac では VLC と同じく、ウインドウが背面でも再生を続ける
        if phase == .background { saveProgress() }
        #else
        guard let engine else { return }
        switch phase {
        case .background:
            saveProgress()
            let keepAudio = UserDefaults.standard.object(forKey: "backgroundAudio") as? Bool ?? true
            if pipActive { return }
            if keepAudio && isPlaying { engine.setInBackground(true) } else { pause() }
        case .active:
            engine.setInBackground(false)
        default: break
        }
        #endif
    }

    // MARK: - オーディオセッション / コントロールセンター

    private func activateSession() {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
        try? s.setActive(true)
        #endif
    }

    #if os(iOS)
    @objc private func routeChanged(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        Task { @MainActor in if self.isPlaying { self.pause() } }
    }

    @objc private func interrupted(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
        Task { @MainActor in if self.isPlaying { self.pause() } }
    }
    #endif

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.resume() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.togglePlay() }; return .success }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        c.skipForwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.skip(by: 10) }; return .success }
        c.skipBackwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.skip(by: -10) }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: e.positionTime) }
            return .success
        }
        c.changePlaybackRateCommand.supportedPlaybackRates = [0.5, 0.75, 1, 1.25, 1.5, 2]
        c.changePlaybackRateCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.setRate(e.playbackRate) }
            return .success
        }
    }

    private func updateNowPlaying(full: Bool) {
        guard let item else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        if full {
            info = [:]
            info[MPMediaItemPropertyTitle] = item.title
            if let show = item.showTitle { info[MPMediaItemPropertyArtist] = [show, item.episodeCode].compactMap { $0 }.joined(separator: " · ") }
            info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
            let id = item.id
            let media = self.media
            Task {
                if let img = await ImageCache.shared.thumbnail(for: item, media: media), self.item?.id == id {
                    let art = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
                    nowPlayingArtwork = art
                    MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = art
                }
            }
        }
        if let nowPlayingArtwork { info[MPMediaItemPropertyArtwork] = nowPlayingArtwork }
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = time
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(rate) : 0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Double(rate)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        #endif
    }

    // MARK: - シグナルパス

    func signalPath(viewSize: CGSize, scale: CGFloat) -> SignalPath? {
        guard let item, let media, let engine else { return nil }
        return SignalPath.build(item: item, media: media, diagnostics: engine.diagnostics, fit: fit,
                                aspectOverride: aspectOverride, rate: rate, audioDelay: audioDelay,
                                currentAudio: currentAudio, viewPixels: CGSize(width: viewSize.width * scale, height: viewSize.height * scale))
    }
}

extension PlayerModel: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        Task { @MainActor in
            self.isPresented = self.item != nil
            done(true)
        }
    }
}
