import AVFoundation
import CoreMedia

/// 再生に必要な所在情報（URL と認証）
struct ResolvedMedia {
    var url: URL
    var headers: [String: String] = [:]
    /// VLC 用のメディアオプション（":smb-user=..." など）
    var vlcOptions: [String] = []
    /// AVFoundation では開けない（smb:// 等）
    var vlcOnly = false
    var sourceLabel: String

    var avAssetOptions: [String: Any]? {
        headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers]
    }
}

enum MediaProbe {
    static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "asf", "flv", "f4v", "ts", "m2ts", "mts",
        "mpg", "mpeg", "m2v", "vob", "ogv", "ogm", "3gp", "3g2", "divx", "xvid", "rm", "rmvb", "mxf", "dv", "y4m",
    ]
    static let subtitleExtensions: Set<String> = ["srt", "vtt", "ass", "ssa", "sub", "idx", "smi", "ttml", "sbv"]

    static func isVideo(_ name: String) -> Bool {
        videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func isSubtitle(_ name: String) -> Bool {
        subtitleExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func containerName(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "mp4": "MP4"
        case "m4v": "M4V"
        case "mov": "MOV"
        case "mkv": "MKV"
        case "webm": "WebM"
        case "avi", "divx", "xvid": "AVI"
        case "wmv", "asf": "WMV"
        case "flv", "f4v": "FLV"
        case "ts", "m2ts", "mts": "MPEG-TS"
        case "mpg", "mpeg", "m2v", "vob": "MPEG-PS"
        case "ogv", "ogm": "Ogg"
        case "3gp", "3g2": "3GP"
        case "rm", "rmvb": "RealMedia"
        case "mxf": "MXF"
        case "m3u8": "HLS"
        case let e where e.isEmpty: "ストリーム"
        case let e: e.uppercased()
        }
    }

    /// ファイルを解析して技術情報を返す。分からない部分は nil のまま。
    static func probe(_ media: ResolvedMedia, fileName: String, fileSize: Int64?) async -> VideoFormat {
        let container = containerName(for: fileName)
        var format = VideoFormat(container: container, fileSize: fileSize)

        switch container {
        case "MKV", "WebM":
            if let data = await headerData(media), let f = MKVReader.probe(data: data, fileSize: fileSize) {
                format = f
            }
        case "MP4", "M4V", "MOV", "3GP", "HLS":
            if !media.vlcOnly, let f = await probeAVFoundation(media, container: container, fileSize: fileSize) {
                format = f
            }
        default:
            break
        }

        // 何も分からなかった（AVI・TS・SMB 上のファイルなど）→ libVLC に解析させる
        if format.videoCodec == nil || format.duration == nil {
            if let vlc = await VLCSupport.probe(media) {
                format.videoCodec = format.videoCodec ?? vlc.videoCodec
                format.width = format.width ?? vlc.width
                format.height = format.height ?? vlc.height
                format.frameRate = format.frameRate ?? vlc.frameRate
                format.duration = format.duration ?? vlc.duration
                if format.audio.isEmpty { format.audio = vlc.audio }
                if format.subtitles.isEmpty { format.subtitles = vlc.subtitles }
            }
        }
        return format
    }

    // MARK: - ヘッダー読み出し

    static func headerData(_ media: ResolvedMedia) async -> Data? {
        let url = media.url
        if url.isFileURL {
            return await Task.detached(priority: .utility) { () -> Data? in
                guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? h.close() }
                return try? h.read(upToCount: MKVReader.headerBytes)
            }.value
        }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("bytes=0-\(MKVReader.headerBytes - 1)", forHTTPHeaderField: "Range")
        for (k, v) in media.headers { req.setValue(v, forHTTPHeaderField: k) }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { return nil }
        return data.prefix(MKVReader.headerBytes)
    }

    // MARK: - AVFoundation

    static func probeAVFoundation(_ media: ResolvedMedia, container: String, fileSize: Int64?) async -> VideoFormat? {
        let asset = AVURLAsset(url: media.url, options: media.avAssetOptions)
        guard let (duration, tracks) = try? await asset.load(.duration, .tracks) else { return nil }
        var f = VideoFormat(container: container, fileSize: fileSize)
        if duration.isNumeric { f.duration = duration.seconds }

        for track in tracks {
            guard let descs = try? await track.load(.formatDescriptions), let desc = descs.first else { continue }
            var language: String? = (try? await track.load(.languageCode)) ?? nil
            if language == nil || language == "und" { language = (try? await track.load(.extendedLanguageTag)) ?? nil }
            switch track.mediaType {
            case .video where f.videoCodec == nil:
                let sub = CMFormatDescriptionGetMediaSubType(desc)
                let (codec, isDV) = videoCodec(fourCC: sub)
                f.videoCodec = codec
                if let size = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform) {
                    let r = size.applying(t)
                    f.width = Int(abs(r.width).rounded())
                    f.height = Int(abs(r.height).rounded())
                }
                if let fps = try? await track.load(.nominalFrameRate), fps > 0 { f.frameRate = Double(fps) }
                let transfer = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                if isDV { f.hdr = .dolbyVision }
                else if transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) { f.hdr = .hdr10 }
                else if transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) { f.hdr = .hlg }
                if let depth = CMFormatDescriptionGetExtension(desc, extensionKey: "BitsPerComponent" as CFString) as? Int {
                    f.bitDepth = depth
                } else if f.hdr != nil { f.bitDepth = 10 }
            case .audio:
                guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { continue }
                f.audio.append(AudioStreamInfo(
                    codec: audioCodec(formatID: asbd.mFormatID), channels: Int(asbd.mChannelsPerFrame),
                    sampleRate: asbd.mSampleRate, language: language, title: nil
                ))
            case .subtitle, .closedCaption, .text:
                let sub = CMFormatDescriptionGetMediaSubType(desc)
                let codec = switch sub {
                case kCMSubtitleFormatType_WebVTT: "WebVTT"
                case kCMSubtitleFormatType_3GText: "TX3G"
                case kCMClosedCaptionFormatType_CEA608: "CEA-608"
                case kCMClosedCaptionFormatType_CEA708: "CEA-708"
                default: "テキスト"
                }
                f.subtitles.append(SubtitleStreamInfo(codec: codec, language: language, title: nil))
            default: break
            }
        }
        if let locales = try? await asset.load(.availableChapterLocales), let loc = locales.first,
           let groups = try? await asset.loadChapterMetadataGroups(withTitleLocale: loc, containingItemsWithCommonKeys: []) {
            f.chapterCount = groups.count
        }
        return f
    }

    static func fourCCString(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func videoCodec(fourCC: FourCharCode) -> (String, Bool) {
        switch fourCCString(fourCC) {
        case "avc1", "avc3": ("H.264", false)
        case "hvc1", "hev1": ("HEVC", false)
        case "dvh1", "dvhe": ("HEVC", true)
        case "dva1", "dvav": ("H.264", true)
        case "dav1": ("AV1", true)
        case "av01": ("AV1", false)
        case "vp09": ("VP9", false)
        case "ap4h", "ap4x", "apch", "apcn", "apcs", "apco", "aprn", "aprh": ("ProRes", false)
        case "mp4v": ("MPEG-4", false)
        case "jpeg", "mjpa": ("Motion JPEG", false)
        case let s: (s.trimmingCharacters(in: .whitespaces).uppercased(), false)
        }
    }

    static func audioCodec(formatID: AudioFormatID) -> String {
        switch formatID {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD: "AAC"
        case kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: "HE-AAC"
        case kAudioFormatAC3: "AC-3"
        case kAudioFormatEnhancedAC3: "E-AC-3"
        case kAudioFormatAppleLossless: "ALAC"
        case kAudioFormatMPEGLayer3: "MP3"
        case kAudioFormatFLAC: "FLAC"
        case kAudioFormatOpus: "Opus"
        case kAudioFormatLinearPCM: "PCM"
        case kAudioFormatAppleIMA4: "IMA4"
        default: fourCCString(formatID).trimmingCharacters(in: .whitespaces).uppercased()
        }
    }
}
