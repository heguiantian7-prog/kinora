#if canImport(MobileVLCKit) || canImport(VLCKit)
import AVKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// libVLC エンジン。MKV・AVI・WebM・WMV・FLV・TS、DTS/TrueHD 音声、ASS/PGS 字幕、SMB など
/// AVFoundation が扱えないものを担当する。
@MainActor
final class VLCEngine: NSObject, PlaybackEngine {
    let kind = EngineKind.vlc
    private let player: VLCMediaPlayer
    private let drawable = PlatformView()
    private var lastTime: Int32 = -1
    private var lastAdvance = Date()
    private var loadedAt = Date()
    private var hardwareDecoding = true
    private var videoCodec: String?
    private var volumeApplied = false
    private var started = false
    private var userPaused = false
    private var stopRequested = false

    var view: PlatformView { drawable }

    override init() {
        player = VLCMediaPlayer()
        super.init()
        #if os(iOS)
        drawable.backgroundColor = .black
        drawable.clipsToBounds = true
        #else
        drawable.wantsLayer = true
        drawable.layer?.backgroundColor = CGColor(gray: 0, alpha: 1)
        drawable.layer?.masksToBounds = true
        #endif
        player.drawable = drawable
    }

    func load(_ media: ResolvedMedia, startAt: Double) {
        let m = VLCMedia(url: media.url)
        media.vlcOptions.forEach { m.addOption($0) }
        let caching = UserDefaults.standard.object(forKey: "networkCaching") as? Int ?? 1500
        m.addOption(":network-caching=\(caching)")
        hardwareDecoding = UserDefaults.standard.object(forKey: "hardwareDecoding") as? Bool ?? true
        if !hardwareDecoding { m.addOption(":codec=avcodec,none") }
        if startAt > 0 { m.addOption(":start-time=\(startAt)") }
        let lang = Locale.preferredLanguages.first?.prefix(2) ?? "ja"
        m.addOption(":audio-language=\(lang),en")
        player.media = m
        volumeApplied = false
        started = false
        stopRequested = false
        loadedAt = .now
        lastTime = -1
    }

    var status: EngineStatus {
        var s = EngineStatus()
        let ms = player.time.value?.int32Value ?? 0
        s.time = Double(ms) / 1000
        s.duration = Double(player.media?.length.intValue ?? 0) / 1000
        s.isPlaying = player.isPlaying
        if ms != lastTime { lastTime = ms; lastAdvance = .now; if ms > 0 { started = true } }
        let stalled = Date.now.timeIntervalSince(lastAdvance) > 0.8
        switch player.state {
        case .opening: s.isBuffering = true
        case .buffering: s.isBuffering = stalled
        case .playing:
            s.isBuffering = stalled && Date.now.timeIntervalSince(loadedAt) < 3
            // 音声出力ができてから音量を反映する
            started = true
            if !volumeApplied { volumeApplied = true; applyVolume() }
        case .ended: s.ended = true
        case .error: s.error = "libVLC がこのメディアを開けませんでした"
        default: break
        }
        // libVLC は終端で ended を経ずに paused / stopped になることがある。
        // 自分で止めていないのに終端付近で止まっていれば終了とみなす。
        let len = Double(player.media?.length.intValue ?? 0)
        if !s.ended, started, !userPaused, !stopRequested, !player.isPlaying, len > 0,
           [.paused, .stopped, .ended].contains(player.state), Double(ms) >= len - 1000 {
            s.ended = true
            s.isBuffering = false
        }
        return s
    }

    var rate: Float = 1 { didSet { player.rate = rate } }
    var volume: Float = 1 { didSet { applyVolume() } }

    private func applyVolume() {
        // libVLC の音量は 0…200（100 が等倍）
        player.audio?.volume = Int32((volume * 100).rounded())
    }

    var fit: VideoFit = .fit { didSet { applyGeometry() } }
    var aspectOverride: String? { didSet { applyGeometry() } }

    private func applyGeometry() {
        let size = drawable.bounds.size
        let ratio = size.width > 0 && size.height > 0 ? "\(Int(size.width)):\(Int(size.height))" : nil
        player.videoCropGeometry = nil
        player.videoAspectRatio = nil
        player.scaleFactor = 0
        if let aspectOverride {
            player.videoAspectRatio = strdup(aspectOverride)
        }
        switch fit {
        case .fit: break
        case .fill: if let ratio { player.videoCropGeometry = strdup(ratio) }
        case .stretch: if let ratio { player.videoAspectRatio = strdup(ratio) }
        }
    }

    func play() {
        userPaused = false
        let len = player.media?.length.intValue ?? 0
        let atEnd = len > 0 && (player.time.value?.int32Value ?? 0) >= len - 1000
        if player.state == .ended || player.state == .stopped || atEnd, let m = player.media {
            player.media = m
            started = false
        }
        player.play()
        if rate != 1 { player.rate = rate }
        if volume != 1 { applyVolume() }
    }

    func pause() {
        userPaused = true
        player.pause()
    }

    func stop() {
        stopRequested = true
        player.stop()
        player.drawable = nil
    }

    func seek(to t: Double, accurate: Bool) {
        player.time = VLCTime(int: Int32(max(0, t) * 1000))
    }

    // MARK: トラック（index が -1 のものは「無効」）

    private func tracks(_ ids: [Any], _ names: [Any]) -> [TrackOption] {
        zip(ids, names).compactMap { id, name in
            guard let i = (id as? NSNumber)?.intValue, i >= 0 else { return nil }
            return TrackOption(id: i, name: (name as? String) ?? "トラック \(i)")
        }
    }

    var audioTracks: [TrackOption] { tracks(player.audioTrackIndexes, player.audioTrackNames) }
    var subtitleTracks: [TrackOption] { tracks(player.videoSubTitlesIndexes, player.videoSubTitlesNames) }

    var currentAudioTrack: Int? {
        let i = Int(player.currentAudioTrackIndex)
        return i >= 0 ? i : nil
    }

    var currentSubtitleTrack: Int? {
        let i = Int(player.currentVideoSubTitleIndex)
        return i >= 0 ? i : nil
    }

    func selectAudioTrack(_ id: Int) { player.currentAudioTrackIndex = Int32(id) }
    func selectSubtitleTrack(_ id: Int?) { player.currentVideoSubTitleIndex = Int32(id ?? -1) }

    var chapters: [Chapter] {
        let list = player.chapterDescriptions(ofTitle: player.currentTitleIndex)
        return list.enumerated().compactMap { i, d in
            guard let d = d as? [String: Any] else { return nil }
            let offset = (d[VLCChapterDescriptionTimeOffset] as? NSNumber)?.doubleValue ?? 0
            let name = (d[VLCChapterDescriptionName] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "チャプター \(i + 1)"
            return Chapter(id: i, title: name, start: offset / 1000)
        }
    }

    // MARK: 遅延（libVLC はマイクロ秒）

    let supportsDelays = true
    var audioDelay: Double {
        get { Double(player.currentAudioPlaybackDelay) / 1_000_000 }
        set { player.currentAudioPlaybackDelay = Int(newValue * 1_000_000) }
    }
    var subtitleDelay: Double {
        get { Double(player.currentVideoSubTitleDelay) / 1_000_000 }
        set { player.currentVideoSubTitleDelay = Int(newValue * 1_000_000) }
    }

    func addExternalSubtitle(_ media: ResolvedMedia) -> Bool {
        var url = media.url
        // スレーブにはメディアオプションを渡せないので、HTTP 認証は URL に埋め込む
        if !url.isFileURL, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            for opt in media.vlcOptions {
                if opt.hasPrefix(":http-user=") { comps.user = String(opt.dropFirst(11)) }
                if opt.hasPrefix(":http-pwd=") { comps.password = String(opt.dropFirst(10)) }
            }
            url = comps.url ?? url
        }
        return player.addPlaybackSlave(url, type: .subtitle, enforce: true) == 0
    }

    func snapshot() async -> PlatformImage? {
        let path = FileManager.default.temporaryDirectory.appending(path: "snap-\(UUID().uuidString).png").path
        player.saveVideoSnapshot(at: path, withWidth: 0, andHeight: 0)
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            if let img = PlatformImage(contentsOfFile: path), img.size.width > 0 {
                try? FileManager.default.removeItem(atPath: path)
                return img
            }
        }
        return nil
    }

    let supportsPiP = false
    func makePiPController() -> AVPictureInPictureController? { nil }
    func setInBackground(_ background: Bool) {}

    var diagnostics: EngineDiagnostics {
        let stats = player.media?.statistics
        let size = player.videoSize
        let codec = videoCodec ?? currentVideoCodec()
        let hwCapable = ["H.264", "HEVC"].contains(codec ?? "")
        return EngineDiagnostics(
            engineName: "libVLC \(VLCSupport.version)",
            decoder: hardwareDecoding && hwCapable ? "VideoToolbox" : "libavcodec",
            hardwareDecode: hardwareDecoding && hwCapable,
            droppedFrames: stats.map { Int($0.lostPictures) },
            displayedFrames: stats.map { Int($0.displayedPictures) },
            presentationSize: size.width > 0 ? size : nil,
            observedBitrate: stats.map { Double($0.inputBitrate) * 8_000_000 }.flatMap { $0 > 0 ? $0 : nil },
            indicatedBitrate: nil
        )
    }

    private func currentVideoCodec() -> String? {
        guard let m = player.media else { return nil }
        for case let t as [String: Any] in m.tracksInformation where (t[VLCMediaTracksInformationType] as? String) == VLCMediaTracksInformationTypeVideo {
            let c = VLCSupport.codecName(fourCC: (t[VLCMediaTracksInformationCodec] as? NSNumber)?.uint32Value ?? 0, kind: "video")
            videoCodec = c
            return c
        }
        return nil
    }
}
#endif
