import Foundation

/// Matroska / WebM のヘッダー（EBML）を読んで、トラック構成・解像度・HDR・長さを取り出す。
/// 先頭の数 MB だけで足りるので、ネットワーク上のファイルでも Range リクエスト 1 回で済む。
enum MKVReader {
    static let headerBytes = 4 << 20

    static func probe(data: Data, fileSize: Int64?) -> VideoFormat? {
        var r = EBMLCursor(data: data)
        guard let header = r.element(), header.id == 0x1A45DFA3 else { return nil }
        var docType = "matroska"
        var h = r.sub(header)
        while let e = h.element() {
            if e.id == 0x4282 { docType = h.string(e) } else { h.skip(e) }
        }
        r.skip(header)

        var format = VideoFormat(container: docType == "webm" ? "WebM" : "MKV")
        format.fileSize = fileSize

        guard let segment = r.element(), segment.id == 0x18538067 else { return format }
        var seg = r.sub(segment)
        var timecodeScale = 1_000_000.0
        var rawDuration: Double?

        loop: while let e = seg.element() {
            switch e.id {
            case 0x1549A966: // Info
                var info = seg.sub(e)
                while let i = info.element() {
                    switch i.id {
                    case 0x2AD7B1: timecodeScale = Double(info.uint(i))
                    case 0x4489: rawDuration = info.float(i)
                    default: info.skip(i)
                    }
                }
                seg.skip(e)
            case 0x1654AE6B: // Tracks
                var tracks = seg.sub(e)
                while let t = tracks.element() {
                    if t.id == 0xAE { readTrack(tracks.sub(t), into: &format) }
                    tracks.skip(t)
                }
                seg.skip(e)
            case 0x1043A770: // Chapters
                var ch = seg.sub(e)
                while let ed = ch.element() {
                    if ed.id == 0x45B9 {
                        var edition = ch.sub(ed)
                        while let atom = edition.element() {
                            if atom.id == 0xB6 { format.chapterCount += 1 }
                            edition.skip(atom)
                        }
                    }
                    ch.skip(ed)
                }
                seg.skip(e)
            case 0x1F43B675: // Cluster: ここから先はメディアデータ
                break loop
            default:
                if !seg.skip(e) { break loop }
            }
        }
        if let rawDuration { format.duration = rawDuration * timecodeScale / 1_000_000_000 }
        return format
    }

    private static func readTrack(_ cursor: EBMLCursor, into format: inout VideoFormat) {
        var c = cursor
        var type = 0, codecID = "", language: String?, languageIETF: String?, name: String?
        var forced = false
        var width: Int?, height: Int?, bitDepth: Int?, transfer: Int?, matrix: Int?, primaries: Int?
        var channels: Int?, sampleRate: Double?, defaultDuration: Double?
        var dolbyVision = false
        var codecPrivate: Data?

        while let e = c.element() {
            switch e.id {
            case 0x83: type = Int(c.uint(e))
            case 0x86: codecID = c.string(e)
            case 0x22B59C: language = c.string(e)
            case 0x22B59D: languageIETF = c.string(e)
            case 0x536E: name = c.string(e)
            case 0x55AA: forced = c.uint(e) != 0
            case 0x23E383: defaultDuration = Double(c.uint(e))
            case 0x63A2: codecPrivate = c.bytes(e)
            case 0x41E4: // BlockAdditionMapping（Dolby Vision 設定）
                var m = c.sub(e)
                while let b = m.element() {
                    if b.id == 0x41E7 {
                        let v = m.uint(b)
                        if v == 0x64766343 || v == 0x64767643 || v == 0x64766843 { dolbyVision = true }
                    } else { m.skip(b) }
                }
                c.skip(e)
            case 0xE0: // Video
                var v = c.sub(e)
                while let ve = v.element() {
                    switch ve.id {
                    case 0xB0: width = Int(v.uint(ve))
                    case 0xBA: height = Int(v.uint(ve))
                    case 0x55B0: // Colour
                        var col = v.sub(ve)
                        while let ce = col.element() {
                            switch ce.id {
                            case 0x55BA: transfer = Int(col.uint(ce))
                            case 0x55B2: bitDepth = Int(col.uint(ce))
                            case 0x55B1: matrix = Int(col.uint(ce))
                            case 0x55BB: primaries = Int(col.uint(ce))
                            default: col.skip(ce)
                            }
                        }
                        v.skip(ve)
                    default: v.skip(ve)
                    }
                }
                c.skip(e)
            case 0xE1: // Audio
                var a = c.sub(e)
                while let ae = a.element() {
                    switch ae.id {
                    case 0x9F: channels = Int(a.uint(ae))
                    case 0xB5: sampleRate = a.float(ae)
                    default: a.skip(ae)
                    }
                }
                c.skip(e)
            default: c.skip(e)
            }
        }

        let lang = languageIETF ?? (language ?? "eng") // Matroska の既定は eng
        switch type {
        case 1 where format.videoCodec == nil:
            format.videoCodec = videoCodecName(codecID)
            format.width = width
            format.height = height
            format.bitDepth = bitDepth ?? hevcBitDepth(codecPrivate, codecID: codecID)
            if let defaultDuration, defaultDuration > 0 { format.frameRate = 1_000_000_000 / defaultDuration }
            if dolbyVision { format.hdr = .dolbyVision }
            else if transfer == 16 { format.hdr = .hdr10 }
            else if transfer == 18 { format.hdr = .hlg }
            else if transfer == nil, (format.bitDepth ?? 8) >= 10, matrix == 9 || matrix == 10 || primaries == 9 {
                // 伝達特性が書かれていないが 10bit + BT.2020 → ほぼ HDR10
                format.hdr = .hdr10
            }
        case 2:
            var codec = audioCodecName(codecID)
            if codec == "DTS", let name, name.localizedCaseInsensitiveContains("MA") { codec = "DTS-HD MA" }
            format.audio.append(AudioStreamInfo(codec: codec, channels: channels, sampleRate: sampleRate,
                                                language: lang, title: name))
        case 17:
            format.subtitles.append(SubtitleStreamInfo(codec: subtitleCodecName(codecID), language: lang,
                                                       title: name, forced: forced))
        default: break
        }
    }

    /// hvcC の general_profile_idc が Main10 (2) なら 10bit
    private static func hevcBitDepth(_ priv: Data?, codecID: String) -> Int? {
        guard codecID == "V_MPEGH/ISO/HEVC", let priv, priv.count > 2 else { return nil }
        let profile = priv[priv.startIndex + 1] & 0x1F
        return profile == 2 ? 10 : 8
    }

    static func videoCodecName(_ id: String) -> String {
        switch id {
        case "V_MPEG4/ISO/AVC": "H.264"
        case "V_MPEGH/ISO/HEVC": "HEVC"
        case "V_AV1": "AV1"
        case "V_VP9": "VP9"
        case "V_VP8": "VP8"
        case "V_MPEG2": "MPEG-2"
        case "V_MPEG1": "MPEG-1"
        case let s where s.hasPrefix("V_MPEG4/ISO"): "MPEG-4"
        case "V_MS/VFW/FOURCC": "VfW"
        case "V_THEORA": "Theora"
        case let s where s.hasPrefix("V_REAL"): "RealVideo"
        case "V_PRORES": "ProRes"
        default: id.replacingOccurrences(of: "V_", with: "")
        }
    }

    static func audioCodecName(_ id: String) -> String {
        switch id {
        case let s where s.hasPrefix("A_AAC"): "AAC"
        case "A_AC3": "AC-3"
        case "A_EAC3": "E-AC-3"
        case "A_TRUEHD", "A_MLP": "TrueHD"
        case let s where s.hasPrefix("A_DTS"): "DTS"
        case "A_FLAC": "FLAC"
        case "A_OPUS": "Opus"
        case "A_VORBIS": "Vorbis"
        case "A_MPEG/L3": "MP3"
        case "A_MPEG/L2": "MP2"
        case let s where s.hasPrefix("A_PCM"): "PCM"
        case "A_ALAC": "ALAC"
        default: id.replacingOccurrences(of: "A_", with: "")
        }
    }

    static func subtitleCodecName(_ id: String) -> String {
        switch id {
        case "S_TEXT/UTF8", "S_TEXT/ASCII": "SRT"
        case "S_TEXT/ASS", "S_ASS": "ASS"
        case "S_TEXT/SSA", "S_SSA": "SSA"
        case "S_TEXT/WEBVTT": "WebVTT"
        case "S_HDMV/PGS": "PGS"
        case "S_VOBSUB": "VobSub"
        case "S_DVBSUB": "DVB"
        default: id.replacingOccurrences(of: "S_", with: "")
        }
    }
}

// MARK: - EBML カーソル

struct EBMLElement {
    let id: UInt32
    let dataStart: Int
    let size: Int?       // nil = サイズ不明（ストリーミング書き出し）
}

struct EBMLCursor {
    let data: Data
    var pos: Int
    let end: Int

    init(data: Data) {
        self.data = data
        self.pos = data.startIndex
        self.end = data.endIndex
    }

    private init(data: Data, pos: Int, end: Int) {
        self.data = data
        self.pos = pos
        self.end = end
    }

    mutating func element() -> EBMLElement? {
        guard pos < end, let (id, idLen) = vint(at: pos, keepMarker: true), idLen <= 4,
              let (size, sizeLen) = vint(at: pos + idLen, keepMarker: false) else { return nil }
        let unknown = size == (UInt64(1) << (7 * UInt64(sizeLen))) - 1
        let start = pos + idLen + sizeLen
        pos = start
        return EBMLElement(id: UInt32(id), dataStart: start, size: unknown ? nil : Int(clamping: size))
    }

    /// 要素の中身を読むためのカーソル（データ末尾で打ち切り）
    func sub(_ e: EBMLElement) -> EBMLCursor {
        let stop = e.size.map { min(end, e.dataStart + $0) } ?? end
        return EBMLCursor(data: data, pos: e.dataStart, end: stop)
    }

    /// 要素を読み飛ばす。サイズ不明なら中に入る（Segment 等）
    @discardableResult
    mutating func skip(_ e: EBMLElement) -> Bool {
        guard let size = e.size else { pos = e.dataStart; return true }
        pos = e.dataStart + size
        return pos <= end
    }

    mutating func uint(_ e: EBMLElement) -> UInt64 {
        defer { skip(e) }
        guard let size = e.size, size <= 8, e.dataStart + size <= end else { return 0 }
        var v: UInt64 = 0
        for i in 0..<size { v = (v << 8) | UInt64(data[e.dataStart + i]) }
        return v
    }

    mutating func float(_ e: EBMLElement) -> Double? {
        defer { skip(e) }
        guard let size = e.size, e.dataStart + size <= end else { return nil }
        var bits: UInt64 = 0
        for i in 0..<size { bits = (bits << 8) | UInt64(data[e.dataStart + i]) }
        switch size {
        case 4: return Double(Float(bitPattern: UInt32(bits)))
        case 8: return Double(bitPattern: bits)
        default: return nil
        }
    }

    mutating func string(_ e: EBMLElement) -> String {
        defer { skip(e) }
        guard let size = e.size, e.dataStart + size <= end else { return "" }
        let bytes = data[e.dataStart..<(e.dataStart + size)].prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }

    mutating func bytes(_ e: EBMLElement) -> Data? {
        defer { skip(e) }
        guard let size = e.size, e.dataStart + size <= end else { return nil }
        return data[e.dataStart..<(e.dataStart + size)]
    }

    private func vint(at p: Int, keepMarker: Bool) -> (UInt64, Int)? {
        guard p < end else { return nil }
        let first = data[p]
        guard first != 0 else { return nil }
        let len = first.leadingZeroBitCount + 1
        guard p + len <= end else { return nil }
        var v = UInt64(keepMarker ? first : first & (0xFF >> len))
        for i in 1..<len { v = (v << 8) | UInt64(data[p + i]) }
        return (v, len)
    }
}
