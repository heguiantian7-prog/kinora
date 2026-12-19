import Foundation
import CoreGraphics

/// libVLC（MobileVLCKit）まわりの補助。VLCKit をリンクしていないビルドでも全体がコンパイルできるようにここへ集約する。
enum VLCSupport {
    #if canImport(MobileVLCKit) || canImport(VLCKit)
    static let isAvailable = true
    static var version: String { VLCLibrary.shared().version }
    #else
    static let isAvailable = false
    static var version: String { "—" }
    #endif

    // MARK: 解析

    static func probe(_ media: ResolvedMedia) async -> VideoFormat? {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        await vlcProbeGate.withPermit {
            await withCheckedContinuation { c in
                vlcWorkQueue.async {
                    let m = VLCMedia(url: media.url)
                    media.vlcOptions.forEach { m.addOption($0) }
                    let parser = ParseWaiter(media: m, queue: vlcWorkQueue)
                    parser.start(timeout: 12) { ok in
                        c.resume(returning: ok ? format(from: m) : nil)
                    }
                }
            }
        }
        #else
        return nil
        #endif
    }

    // MARK: サムネイル

    static func thumbnail(_ media: ResolvedMedia, position: Float = 0.15, width: CGFloat = 640) async -> CGImage? {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        if Task.isCancelled { return nil }
        return await vlcThumbGate.withPermit {
            if Task.isCancelled { return nil }
            return await withCheckedContinuation { c in
                vlcWorkQueue.async {
                    if Task.isCancelled { c.resume(returning: nil); return }
                    let m = VLCMedia(url: media.url)
                    media.vlcOptions.forEach { m.addOption($0) }
                    let waiter = ThumbnailWaiter(media: m, position: position, width: width, queue: vlcWorkQueue)
                    waiter.start(timeout: 15) { img in
                        c.resume(returning: img)
                    }
                }
            }
        }
        #else
        return nil
        #endif
    }

    // MARK: VLC の FourCC → 表示名

    static func codecName(fourCC: UInt32, kind: String) -> String {
        // VLC の FourCC はリトルエンディアンで並ぶ
        let s = String(decoding: [0, 8, 16, 24].map { UInt8((fourCC >> $0) & 0xFF) }, as: UTF8.self)
            .trimmingCharacters(in: .whitespaces)
        switch s.lowercased() {
        case "h264", "avc1", "x264": return "H.264"
        case "hevc", "h265", "hvc1": return "HEVC"
        case "av01": return "AV1"
        case "vp90", "vp9": return "VP9"
        case "vp80", "vp8": return "VP8"
        case "mp4v", "xvid", "divx", "dx50", "fmp4": return "MPEG-4"
        case "mpgv", "mp2v": return "MPEG-2"
        case "mp1v": return "MPEG-1"
        case "wvc1", "wmv3", "wmv2", "wmv1": return "WMV/VC-1"
        case "div3": return "DivX 3"
        case "theo": return "Theora"
        case "rv40", "rv30", "rv20", "rv10": return "RealVideo"
        case "mjpg": return "Motion JPEG"
        case "mp4a": return "AAC"
        case "a52": return "AC-3"
        case "eac3": return "E-AC-3"
        case "dts": return "DTS"
        case "mlp", "trhd": return "TrueHD"
        case "flac": return "FLAC"
        case "opus": return "Opus"
        case "vorb": return "Vorbis"
        case "mpga", "mp3": return "MP3"
        case "wma2", "wma1", "wmap": return "WMA"
        case "s16l", "s24l", "s32l", "f32l", "araw", "lpcm": return "PCM"
        case "alac": return "ALAC"
        case "subt": return "SRT"
        case "ssa": return "ASS"
        case "tx3g": return "TX3G"
        case "pgs": return "PGS"
        case "spu": return "VobSub"
        case "dvbs": return "DVB"
        case "webv", "wvtt": return "WebVTT"
        default: return s.uppercased()
        }
    }

    #if canImport(MobileVLCKit) || canImport(VLCKit)
    static func format(from m: VLCMedia) -> VideoFormat {
        let ext = m.url?.pathExtension ?? ""
        var f = VideoFormat(container: MediaProbe.containerName(for: "x.\(ext)"))
        let len = m.length.intValue
        if len > 0 { f.duration = Double(len) / 1000 }
        for case let t as [String: Any] in m.tracksInformation {
            let type = t[VLCMediaTracksInformationType] as? String
            let fourcc = (t[VLCMediaTracksInformationCodec] as? NSNumber)?.uint32Value ?? 0
            let lang = t[VLCMediaTracksInformationLanguage] as? String
            let desc = t[VLCMediaTracksInformationDescription] as? String
            switch type {
            case VLCMediaTracksInformationTypeVideo where f.videoCodec == nil:
                f.videoCodec = codecName(fourCC: fourcc, kind: "video")
                f.width = (t[VLCMediaTracksInformationVideoWidth] as? NSNumber)?.intValue
                f.height = (t[VLCMediaTracksInformationVideoHeight] as? NSNumber)?.intValue
                if let num = (t[VLCMediaTracksInformationFrameRate] as? NSNumber)?.doubleValue,
                   let den = (t[VLCMediaTracksInformationFrameRateDenominator] as? NSNumber)?.doubleValue, den > 0 {
                    f.frameRate = num / den
                }
            case VLCMediaTracksInformationTypeAudio:
                f.audio.append(AudioStreamInfo(
                    codec: codecName(fourCC: fourcc, kind: "audio"),
                    channels: (t[VLCMediaTracksInformationAudioChannelsNumber] as? NSNumber)?.intValue,
                    sampleRate: (t[VLCMediaTracksInformationAudioRate] as? NSNumber)?.doubleValue,
                    language: lang, title: desc
                ))
            case VLCMediaTracksInformationTypeText:
                f.subtitles.append(SubtitleStreamInfo(codec: codecName(fourCC: fourcc, kind: "text"),
                                                      language: lang, title: desc))
            default: break
            }
        }
        return f
    }
    #endif
}

#if canImport(MobileVLCKit) || canImport(VLCKit)

/// libVLC の解析・サムネイル生成をメインスレッドから切り離して実行する専用キュー
private let vlcWorkQueue = DispatchQueue(label: "com.kinora.vlc.work", qos: .utility)

/// libVLC のバックグラウンド処理の同時実行数を制限するゲート
private actor VLCGate {
    private let limit: Int
    private var active = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    init(limit: Int) { self.limit = max(1, limit) }

    func withPermit<T>(_ body: () async -> T?) async -> T? {
        guard await acquire() else { return nil }
        defer { release() }
        return await body()
    }

    private func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if active < limit {
            active += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                if Task.isCancelled {
                    c.resume(returning: false)
                } else {
                    waiters.append((id, c))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let w = waiters.remove(at: idx)
            w.continuation.resume(returning: false)
        }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        active = max(0, active - 1)
    }
}

/// 解析とサムネイルでゲートを分離（遅い NAS 応答に全体が詰まらないようにする）
private let vlcProbeGate = VLCGate(limit: 3)
private let vlcThumbGate = VLCGate(limit: 2)

/// VLCMedia の非同期解析をバックグラウンドキューで待つ（状態は queue 上でのみ操作）
final class ParseWaiter: NSObject, VLCMediaDelegate, @unchecked Sendable {
    private let media: VLCMedia
    private let queue: DispatchQueue
    private var completion: ((Bool) -> Void)?
    private var timeoutItem: DispatchWorkItem?
    private var holdSelf: ParseWaiter?

    init(media: VLCMedia, queue: DispatchQueue = vlcWorkQueue) {
        self.media = media
        self.queue = queue
    }

    func parse(timeout: Int) async -> Bool {
        await withCheckedContinuation { c in
            queue.async {
                self.start(timeout: timeout) { ok in
                    c.resume(returning: ok)
                }
            }
        }
    }

    func start(timeout: Int, completion: @escaping (Bool) -> Void) {
        self.completion = completion
        self.holdSelf = self
        media.delegate = self
        let r = media.parse(options: [.parseNetwork], timeout: Int32(timeout * 1000))
        if r != 0 {
            finish(false)
            return
        }
        let item = DispatchWorkItem { [weak self] in self?.finish(false) }
        timeoutItem = item
        queue.asyncAfter(deadline: .now() + .seconds(timeout + 2), execute: item)
    }

    func mediaDidFinishParsing(_ aMedia: VLCMedia) {
        let ok = aMedia.parsedStatus == .done
        queue.async { self.finish(ok) }
    }

    private func finish(_ ok: Bool) {
        guard let done = completion else { return }
        completion = nil
        timeoutItem?.cancel()
        timeoutItem = nil
        media.delegate = nil
        holdSelf = nil
        done(ok)
    }
}

/// VLCMediaThumbnailer の非同期サムネイル取得をバックグラウンドキューで待つ（状態は queue 上でのみ操作）
final class ThumbnailWaiter: NSObject, VLCMediaThumbnailerDelegate, @unchecked Sendable {
    private var thumbnailer: VLCMediaThumbnailer?
    private var completion: ((CGImage?) -> Void)?
    private var timeoutItem: DispatchWorkItem?
    private var holdSelf: ThumbnailWaiter?
    private let media: VLCMedia
    private let position: Float
    private let width: CGFloat
    private let queue: DispatchQueue

    init(media: VLCMedia, position: Float, width: CGFloat, queue: DispatchQueue) {
        self.media = media
        self.position = position
        self.width = width
        self.queue = queue
    }

    func start(timeout: Int, completion: @escaping (CGImage?) -> Void) {
        self.completion = completion
        self.holdSelf = self
        let t = VLCMediaThumbnailer(media: media, andDelegate: self)
        t.thumbnailWidth = width
        t.thumbnailHeight = width * 9 / 16
        t.snapshotPosition = position
        thumbnailer = t
        t.fetchThumbnail()
        let item = DispatchWorkItem { [weak self] in self?.finish(nil) }
        timeoutItem = item
        queue.asyncAfter(deadline: .now() + .seconds(timeout), execute: item)
    }

    func mediaThumbnailerDidTimeOut(_ mediaThumbnailer: VLCMediaThumbnailer) {
        queue.async { self.finish(nil) }
    }

    func mediaThumbnailer(_ mediaThumbnailer: VLCMediaThumbnailer, didFinishThumbnail thumbnail: CGImage) {
        let image = thumbnail
        queue.async { self.finish(image) }
    }

    private func finish(_ image: CGImage?) {
        guard let done = completion else { return }
        completion = nil
        timeoutItem?.cancel()
        timeoutItem = nil
        thumbnailer?.delegate = nil
        thumbnailer = nil
        holdSelf = nil
        done(image)
    }
}

#endif
