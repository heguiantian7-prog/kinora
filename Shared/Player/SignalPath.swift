import AVFoundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// シグナルパス上の各段の忠実度（Roon と同じ 4 段階の考え方を映像に当てはめたもの）
enum PathQuality: Int, Comparable {
    case faithful = 0     // ソースのまま
    case enhanced = 1     // 意図的な加工（速度変更・クロップ・遅延補正など）
    case highQuality = 2  // 高品質だが変換が入る（スケーリング・トーンマッピング・ダウンミックス）
    case degraded = 3     // 品質が落ちている（フレーム落ち・再圧縮・低ビットレート配信）

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .faithful: L("ソース忠実")
        case .enhanced: L("調整あり")
        case .highQuality: L("高品質変換")
        case .degraded: L("品質低下")
        }
    }

    var summary: String {
        switch self {
        case .faithful: L("映像と音声がソースの情報のまま画面とスピーカーに届いています。")
        case .enhanced: L("再生速度や表示範囲など、あなたが選んだ調整が入っています。")
        case .highQuality: L("スケーリングやトーンマッピングなど、高品質な変換が入っています。")
        case .degraded: L("フレーム落ちや再圧縮など、品質が落ちている箇所があります。")
        }
    }
}

struct SignalStage: Identifiable {
    let id = UUID()
    let icon: String
    let title: String
    let detail: String
    let quality: PathQuality
}

struct SignalPath {
    let video: [SignalStage]
    let audio: [SignalStage]

    var overall: PathQuality { (video + audio).map(\.quality).max() ?? .faithful }

    @MainActor
    static func build(item: MediaItem, media: ResolvedMedia, diagnostics d: EngineDiagnostics, fit: VideoFit,
                      aspectOverride: String?, rate: Float, audioDelay: Double, currentAudio: Int?,
                      viewPixels: CGSize) -> SignalPath {
        let f = item.format ?? VideoFormat(container: MediaProbe.containerName(for: item.fileName))
        var v: [SignalStage] = []
        var a: [SignalStage] = []

        // ソース
        var srcDetail = [f.container, f.fileSize.map(Fmt.bytes), f.bitrate.map(Fmt.bitrate)].compactMap { $0 }
        if srcDetail.isEmpty { srcDetail = [item.fileName] }
        let srcIcon: String = switch item.source {
        case .local: Platform.deviceIcon
        case .network: "server.rack"
        case .stream: "antenna.radiowaves.left.and.right"
        }
        v.append(SignalStage(icon: srcIcon, title: "ソース · \(media.sourceLabel)", detail: srcDetail.joined(separator: " · "), quality: .faithful))

        // 転送
        if !media.url.isFileURL {
            if d.isAdaptiveStream {
                let rate = d.indicatedBitrate.map { " · 現在 \(Fmt.bitrate(Int($0)))" } ?? ""
                v.append(SignalStage(icon: "dot.radiowaves.up.forward", title: "アダプティブ配信（HLS）",
                                     detail: "回線状況に応じて画質が切り替わります\(rate)", quality: .highQuality))
            } else {
                let observed = d.observedBitrate.map { " · 受信 \(Fmt.bitrate(Int($0)))" } ?? ""
                v.append(SignalStage(icon: "network", title: "ネットワーク転送",
                                     detail: "原本ファイルをそのまま受信（トランスコードなし）\(observed)", quality: .faithful))
            }
        }

        // 分離・デコード
        v.append(SignalStage(icon: "square.stack.3d.up", title: "再生エンジン · \(d.engineName)",
                             detail: "\(f.container) を映像・音声・字幕に分離", quality: .faithful))
        let codec = [f.videoCodec, f.bitDepth.map { "\($0)bit" }, f.frameRateText].compactMap { $0 }.joined(separator: " · ")
        let hw = d.hardwareDecode == true ? "ハードウェア（\(d.decoder)）" : d.hardwareDecode == false ? "ソフトウェア（\(d.decoder)）" : d.decoder
        v.append(SignalStage(icon: "cpu", title: "映像デコード · \(hw)", detail: codec.isEmpty ? "—" : codec, quality: .faithful))

        // HDR
        let display = DisplayInfo.current
        let edr = display.supportsEDR
        if let hdr = f.hdr {
            if d.engineName == "AVFoundation" && edr {
                v.append(SignalStage(icon: "sun.max.fill", title: "\(hdr.rawValue) · HDR 表示",
                                     detail: "EDR ディスプレイでハイダイナミックレンジのまま表示（最大 \(String(format: "%.1f", display.edrHeadroom))× の輝度余裕）",
                                     quality: .faithful))
            } else {
                v.append(SignalStage(icon: "sun.min", title: "\(hdr.rawValue) → SDR トーンマッピング",
                                     detail: edr ? "libVLC は HDR を SDR に変換して表示します" : "このディスプレイは HDR 表示に対応していません",
                                     quality: .highQuality))
            }
        }

        // 表示範囲・スケーリング
        if fit == .fill || fit == .stretch || aspectOverride != nil {
            let what = aspectOverride.map { "アスペクト比を \($0) に変更" } ?? (fit == .fill ? "上下左右をクロップして全画面表示" : "画面に合わせて引き伸ばし")
            v.append(SignalStage(icon: "crop", title: "表示範囲の調整", detail: what, quality: .enhanced))
        }
        let src = d.presentationSize.flatMap { $0.width > 0 ? $0 : nil } ?? f.width.map { CGSize(width: $0, height: f.height ?? 0) }
        if let src, src.width > 0, viewPixels.width > 0 {
            let fitScale = min(viewPixels.width / src.width, viewPixels.height / max(src.height, 1))
            let target = CGSize(width: (src.width * fitScale).rounded(), height: (src.height * fitScale).rounded())
            let dims = "\(Int(src.width))×\(Int(src.height)) → \(Int(target.width))×\(Int(target.height))"
            if abs(fitScale - 1) < 0.02 {
                v.append(SignalStage(icon: "equal.square", title: "等倍表示", detail: "\(Int(src.width))×\(Int(src.height)) をドットバイドットで表示", quality: .faithful))
            } else {
                v.append(SignalStage(icon: fitScale < 1 ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                     title: fitScale < 1 ? "ダウンスケール" : "アップスケール", detail: dims, quality: .highQuality))
            }
        }

        if rate != 1 {
            v.append(SignalStage(icon: "gauge.with.dots.needle.67percent", title: "再生速度 \(rateText(rate))",
                                 detail: "音程を保ったまま速度を変更しています", quality: .enhanced))
        }
        // 再生開始直後の 1〜2 枚は誤差として扱い、割合が目立つときだけ品質低下とする
        if let dropped = d.droppedFrames, dropped > 2, dropped * 200 > max(d.displayedFrames ?? dropped * 200, 1) {
            let total = d.displayedFrames.map { " / 表示 \($0)" } ?? ""
            v.append(SignalStage(icon: "exclamationmark.triangle", title: "フレーム落ち \(dropped) 枚",
                                 detail: "デコードまたは描画が間に合わなかったフレームがあります\(total)", quality: .degraded))
        }

        // 映像出力
        if d.externalPlayback {
            v.append(SignalStage(icon: "airplayvideo", title: "AirPlay ビデオ", detail: "外部ディスプレイに転送中", quality: .faithful))
        } else {
            v.append(SignalStage(icon: display.icon, title: display.name,
                                 detail: "\(Int(display.pixels.width))×\(Int(display.pixels.height)) · 最大 \(display.maxHz)Hz\(display.maxHz > 60 ? "（ProMotion）" : "") · \(edr ? "EDR 対応" : "SDR")",
                                 quality: .faithful))
        }

        // 音声
        let audioInfo = currentAudio.flatMap { f.audio.indices.contains($0) ? f.audio[$0] : nil } ?? f.primaryAudio
        let channels = audioInfo?.channels ?? 2
        if let audioInfo {
            a.append(SignalStage(icon: "waveform", title: "音声 · \(audioInfo.codec)",
                                 detail: [audioInfo.channelText, audioInfo.sampleRate.map { String(format: "%.1f kHz", $0 / 1000) },
                                          LanguageName.display(audioInfo.language)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                                 quality: .faithful))
        }
        if audioDelay != 0 {
            a.append(SignalStage(icon: "timer", title: "音声の遅延補正", detail: String(format: "%+.2f 秒", audioDelay), quality: .enhanced))
        }

        for out in AudioOutputInfo.current {
            let rateText = out.sampleRate > 0 ? " · \(String(format: "%g", out.sampleRate / 1000)) kHz" : ""
            switch out.kind {
            case .bluetooth:
                a.append(SignalStage(icon: "headphones", title: "Bluetooth · \(out.name)",
                                     detail: "Bluetooth で送るため AAC などに再圧縮されます\(out.spatial ? " · 空間オーディオ" : "")", quality: .degraded))
            case .airPlay:
                a.append(SignalStage(icon: "airplayaudio", title: "AirPlay · \(out.name)", detail: "ロスレス（ALAC）で転送", quality: .faithful))
            case .hdmi:
                let downmix = channels > out.channels
                a.append(SignalStage(icon: "cable.connector", title: "HDMI · \(out.name)",
                                     detail: downmix ? "\(channels)ch を \(out.channels)ch にダウンミックス" : "最大 \(out.channels)ch で出力\(rateText)",
                                     quality: downmix ? .highQuality : .faithful))
            case .usb:
                let downmix = channels > out.channels
                a.append(SignalStage(icon: "hifispeaker", title: "USB · \(out.name)",
                                     detail: downmix ? "\(channels)ch を \(out.channels)ch にダウンミックス\(rateText)" : "\(out.channels)ch\(rateText) · 外部 DAC へデジタル出力",
                                     quality: downmix ? .highQuality : .faithful))
            default:
                let downmix = channels > max(2, out.channels)
                if out.spatial {
                    a.append(SignalStage(icon: "person.wave.2", title: "空間オーディオ · \(out.name)",
                                         detail: "ヘッドトラッキング付きの立体音響に変換", quality: .enhanced))
                } else {
                    a.append(SignalStage(icon: out.kind == .builtInSpeaker ? "speaker.wave.2" : "headphones", title: out.name,
                                         detail: downmix ? "\(channels)ch をステレオにダウンミックス" : "\(out.channels)ch\(rateText)",
                                         quality: downmix ? .highQuality : .faithful))
                }
            }
        }
        return SignalPath(video: v, audio: a)
    }

    static func rateText(_ r: Float) -> String {
        r == r.rounded() ? "\(Int(r))×" : String(format: "%g×", r)
    }
}
