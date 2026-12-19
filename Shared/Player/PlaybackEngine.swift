import AVFoundation
import AVKit
import CoreImage
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

enum EngineKind: String, CaseIterable, Identifiable {
    case auto, avfoundation, vlc
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: L("自動")
        case .avfoundation: "AVFoundation"
        case .vlc: "libVLC"
        }
    }
}

struct TrackOption: Identifiable, Hashable {
    let id: Int
    let name: String
}

struct Chapter: Identifiable, Hashable {
    let id: Int
    let title: String
    let start: Double
}

enum VideoFit: String, CaseIterable {
    case fit, fill, stretch
    var label: String {
        switch self {
        case .fit: L("全体を表示")
        case .fill: L("画面いっぱい（クロップ）")
        case .stretch: L("引き伸ばし")
        }
    }
    var icon: String {
        switch self {
        case .fit: "rectangle.arrowtriangle.2.inward"
        case .fill: "rectangle.arrowtriangle.2.outward"
        case .stretch: "arrow.left.and.right.square"
        }
    }
}

struct EngineStatus: Equatable {
    var time: Double = 0
    var duration: Double = 0
    var isPlaying = false
    var isBuffering = false
    var ended = false
    var error: String?
}

/// シグナルパス表示に使う、エンジン内部の実測値
struct EngineDiagnostics {
    var engineName: String
    var decoder: String
    var hardwareDecode: Bool?
    var droppedFrames: Int?
    var displayedFrames: Int?
    var presentationSize: CGSize?
    var observedBitrate: Double?
    var indicatedBitrate: Double?
    var isAdaptiveStream = false
    var externalPlayback = false
}

@MainActor
protocol PlaybackEngine: AnyObject {
    var kind: EngineKind { get }
    var view: PlatformView { get }
    var status: EngineStatus { get }
    var rate: Float { get set }
    /// 0…1（Mac のアプリ内音量）
    var volume: Float { get set }
    var fit: VideoFit { get set }
    var aspectOverride: String? { get set }
    var audioTracks: [TrackOption] { get }
    var subtitleTracks: [TrackOption] { get }
    var currentAudioTrack: Int? { get }
    var currentSubtitleTrack: Int? { get }
    var chapters: [Chapter] { get }
    var supportsDelays: Bool { get }
    var supportsPiP: Bool { get }
    var audioDelay: Double { get set }
    var subtitleDelay: Double { get set }
    var diagnostics: EngineDiagnostics { get }

    func load(_ media: ResolvedMedia, startAt: Double)
    func play()
    func pause()
    func stop()
    func seek(to t: Double, accurate: Bool)
    func selectAudioTrack(_ id: Int)
    func selectSubtitleTrack(_ id: Int?)
    /// エンジン自身に外部字幕を読ませる（VLC）。対応していなければ false
    func addExternalSubtitle(_ media: ResolvedMedia) -> Bool
    func snapshot() async -> PlatformImage?
    func makePiPController() -> AVPictureInPictureController?
    func setInBackground(_ background: Bool)
}

// MARK: - AVFoundation エンジン

#if os(iOS)
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
#else
final class PlayerLayerView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { playerLayer }
}
#endif

@MainActor
final class AVEngine: NSObject, PlaybackEngine {
    let kind = EngineKind.avfoundation
    private let player = AVPlayer()
    private let layerView = PlayerLayerView()
    private var item: AVPlayerItem?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var ended = false
    private var endObserver: NSObjectProtocol?
    private var audioGroup: AVMediaSelectionGroup?
    private var legibleGroup: AVMediaSelectionGroup?
    private(set) var chapters: [Chapter] = []
    private weak var pip: AVPictureInPictureController?

    var view: PlatformView { layerView }
    var avPlayer: AVPlayer { player }

    override init() {
        super.init()
        layerView.playerLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        layerView.playerLayer.player = player
        layerView.playerLayer.videoGravity = .resizeAspect
        player.allowsExternalPlayback = true
        #if os(iOS)
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        #endif
    }

    func load(_ media: ResolvedMedia, startAt: Double) {
        let asset = AVURLAsset(url: media.url, options: media.avAssetOptions)
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        item.preferredForwardBufferDuration = 0
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        videoOutput = output
        self.item = item
        ended = false
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended = true }
        }
        player.replaceCurrentItem(with: item)
        if startAt > 0 { player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }

        Task { [weak self] in
            self?.audioGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
            self?.legibleGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
            self?.chapters = await Self.loadChapters(asset)
        }
    }

    private static func loadChapters(_ asset: AVAsset) async -> [Chapter] {
        let langs = Locale.preferredLanguages
        guard let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: langs) else { return [] }
        var result: [Chapter] = []
        for (i, g) in groups.enumerated() {
            let titleItem = AVMetadataItem.metadataItems(from: g.items, filteredByIdentifier: .commonIdentifierTitle).first
            let title = (try? await titleItem?.load(.stringValue)) ?? nil
            result.append(Chapter(id: i, title: title ?? "チャプター \(i + 1)", start: g.timeRange.start.seconds))
        }
        return result
    }

    var status: EngineStatus {
        var s = EngineStatus()
        let t = player.currentTime().seconds
        s.time = t.isFinite ? t : 0
        if let d = item?.duration.seconds, d.isFinite { s.duration = d }
        s.isPlaying = player.timeControlStatus == .playing
        s.isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            && player.reasonForWaitingToPlay != .noItemToPlay
        s.ended = ended
        if item?.status == .failed || player.status == .failed {
            s.error = (item?.error ?? player.error)?.localizedDescription ?? "再生できませんでした"
        }
        return s
    }

    var rate: Float = 1 {
        didSet {
            player.defaultRate = rate
            if player.rate != 0 { player.rate = rate }
        }
    }

    var volume: Float = 1 { didSet { player.volume = volume } }

    var fit: VideoFit = .fit {
        didSet {
            layerView.playerLayer.videoGravity = switch fit {
            case .fit: .resizeAspect
            case .fill: .resizeAspectFill
            case .stretch: .resize
            }
        }
    }

    var aspectOverride: String?   // AVFoundation では未対応

    func play() {
        if ended { ended = false; seek(to: 0, accurate: true) }
        player.playImmediately(atRate: rate)
    }

    func pause() { player.pause() }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    func seek(to t: Double, accurate: Bool) {
        ended = false
        let tol = accurate ? CMTime.zero : CMTime(seconds: 1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
    }

    // MARK: トラック

    var audioTracks: [TrackOption] {
        audioGroup?.options.enumerated().map { TrackOption(id: $0.offset, name: Self.optionName($0.element)) } ?? []
    }

    var subtitleTracks: [TrackOption] {
        legibleGroup?.options.enumerated().map { TrackOption(id: $0.offset, name: Self.optionName($0.element)) } ?? []
    }

    var currentAudioTrack: Int? {
        guard let g = audioGroup, let sel = item?.currentMediaSelection.selectedMediaOption(in: g) else { return nil }
        return g.options.firstIndex(of: sel)
    }

    var currentSubtitleTrack: Int? {
        guard let g = legibleGroup, let sel = item?.currentMediaSelection.selectedMediaOption(in: g) else { return nil }
        return g.options.firstIndex(of: sel)
    }

    func selectAudioTrack(_ id: Int) {
        guard let g = audioGroup, g.options.indices.contains(id) else { return }
        item?.select(g.options[id], in: g)
    }

    func selectSubtitleTrack(_ id: Int?) {
        guard let g = legibleGroup else { return }
        if let id, g.options.indices.contains(id) { item?.select(g.options[id], in: g) } else { item?.select(nil, in: g) }
    }

    private static func optionName(_ o: AVMediaSelectionOption) -> String {
        var parts = [o.displayName]
        if o.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility) { parts.append("SDH") }
        if o.hasMediaCharacteristic(.containsOnlyForcedSubtitles) { parts.append("強制") }
        return parts.joined(separator: " · ")
    }

    // MARK: その他

    let supportsDelays = false
    var audioDelay: Double = 0
    var subtitleDelay: Double = 0

    func addExternalSubtitle(_ media: ResolvedMedia) -> Bool { false }

    func snapshot() async -> PlatformImage? {
        guard let output = videoOutput else { return nil }
        let t = output.itemTime(forHostTime: CACurrentMediaTime())
        guard let buffer = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil)
                ?? output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil) else { return nil }
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let cg = CIContext().createCGImage(ci, from: ci.extent) else { return nil }
        return PlatformImage.make(cgImage: cg)
    }

    var supportsPiP: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func makePiPController() -> AVPictureInPictureController? {
        let c = AVPictureInPictureController(playerLayer: layerView.playerLayer)
        #if os(iOS)
        c?.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
        pip = c
        return c
    }

    func setInBackground(_ background: Bool) {
        // PiP 中でなければレイヤーから外して音声だけ再生を続ける
        if background {
            if pip?.isPictureInPictureActive != true { layerView.playerLayer.player = nil }
        } else {
            layerView.playerLayer.player = player
        }
    }

    var diagnostics: EngineDiagnostics {
        let ev = item?.accessLog()?.events.last
        let isHLS = item.map { ($0.asset as? AVURLAsset)?.url.pathExtension.lowercased() == "m3u8" } ?? false
        return EngineDiagnostics(
            engineName: "AVFoundation",
            decoder: "VideoToolbox",
            hardwareDecode: true,
            droppedFrames: ev.map { max(0, $0.numberOfDroppedVideoFrames) },
            displayedFrames: nil,
            presentationSize: item?.presentationSize,
            observedBitrate: ev.map(\.observedBitrate).flatMap { $0 > 0 ? $0 : nil },
            indicatedBitrate: ev.map(\.indicatedBitrate).flatMap { $0 > 0 ? $0 : nil },
            isAdaptiveStream: isHLS,
            externalPlayback: player.isExternalPlaybackActive
        )
    }
}
