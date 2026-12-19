import Foundation

// MARK: - メディアの所在

enum MediaSource: Codable, Hashable {
    /// iOS: アプリの Documents 以下の相対パス / Mac: 絶対パス
    case local(path: String)
    /// 登録済みネットワークソース（WebDAV / SMB / UPnP）上のパス・URL
    case network(sourceID: UUID, path: String)
    /// 直接入力された URL（HTTP / HLS / RTSP など）
    case stream(url: String)

    var isLocal: Bool { if case .local = self { true } else { false } }
}

enum MediaKind: String, Codable, CaseIterable {
    case movie, episode, video

    var label: String {
        switch self {
        case .movie: "映画"
        case .episode: "TV 番組"
        case .video: "ビデオ"
        }
    }
}

// MARK: - 技術情報

enum HDRFormat: String, Codable, Hashable {
    case hdr10 = "HDR10"
    case hdr10Plus = "HDR10+"
    case dolbyVision = "Dolby Vision"
    case hlg = "HLG"

    var short: String {
        switch self {
        case .dolbyVision: "DV"
        default: rawValue
        }
    }
}

struct AudioStreamInfo: Codable, Hashable {
    var codec: String
    var channels: Int?
    var sampleRate: Double?
    var language: String?
    var title: String?

    var channelText: String {
        guard let channels else { return "" }
        switch channels {
        case 1: return L("モノラル")
        case 2: return L("ステレオ")
        case 6: return "5.1ch"
        case 8: return "7.1ch"
        default: return "\(channels)ch"
        }
    }

    var summary: String {
        [codec, channelText, LanguageName.display(language), title]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct SubtitleStreamInfo: Codable, Hashable {
    var codec: String
    var language: String?
    var title: String?
    var forced: Bool = false

    enum CodingKeys: String, CodingKey { case codec, language, title, forced }

    var summary: String {
        [LanguageName.display(language) ?? "不明", codec, title, forced ? "強制" : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension SubtitleStreamInfo {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codec = try c.decodeIfPresent(String.self, forKey: .codec) ?? ""
        language = try c.decodeIfPresent(String.self, forKey: .language)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        forced = try c.decodeIfPresent(Bool.self, forKey: .forced) ?? false
    }
}

enum QualityTier: Int, Codable, Comparable {
    case sd = 0, hd, fullHD, uhd

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

struct VideoFormat: Codable, Hashable {
    var container: String
    var videoCodec: String?
    var width: Int?
    var height: Int?
    var frameRate: Double?
    var bitDepth: Int?
    var hdr: HDRFormat?
    var audio: [AudioStreamInfo] = []
    var subtitles: [SubtitleStreamInfo] = []
    var duration: Double?
    var fileSize: Int64?
    var chapterCount: Int = 0

    enum CodingKeys: String, CodingKey {
        case container, videoCodec, width, height, frameRate, bitDepth, hdr, audio, subtitles, duration, fileSize, chapterCount
    }

    var bitrate: Int? {
        guard let fileSize, let duration, duration > 0 else { return nil }
        return Int(Double(fileSize) * 8 / duration)
    }

    var tier: QualityTier {
        let w = width ?? 0, h = height ?? 0
        if w >= 3200 || h >= 2000 { return .uhd }
        if w >= 1800 || h >= 1000 { return .fullHD }
        if w >= 1200 || h >= 700 { return .hd }
        return .sd
    }

    var resolutionLabel: String? {
        guard width != nil || height != nil else { return nil }
        let w = width ?? 0, h = height ?? 0
        if w >= 7000 || h >= 4000 { return "8K" }
        switch tier {
        case .uhd: return "4K"
        case .fullHD: return "1080p"
        case .hd: return "720p"
        case .sd: return h > 0 ? "\(h)p" : "SD"
        }
    }

    var dimensionText: String? {
        guard let width, let height else { return nil }
        return "\(width)×\(height)"
    }

    var frameRateText: String? {
        guard let frameRate, frameRate > 0 else { return nil }
        let r = (frameRate * 1000).rounded() / 1000
        return r == r.rounded() ? "\(Int(r)) fps" : String(format: "%.3g fps", r)
    }

    var primaryAudio: AudioStreamInfo? { audio.first }

    enum BadgeKind: Hashable {
        case resolution, hdr, videoCodec, audioChannel, audioCodec, bitrate
    }

    struct Badge: Hashable {
        let text: String
        let kind: BadgeKind
    }

    var primaryChannelBadge: String? {
        guard let ch = primaryAudio?.channels, ch > 0 else { return nil }
        return ch == 6 ? "5.1" : ch == 8 ? "7.1" : "\(ch)ch"
    }

    /// カテゴリ付きのバッジ群（一覧・詳細で統一表示する）
    var structuredBadges: [Badge] {
        var b: [Badge] = []
        if let r = resolutionLabel { b.append(Badge(text: r, kind: .resolution)) }
        if let hdr { b.append(Badge(text: hdr.short, kind: .hdr)) }
        if let videoCodec { b.append(Badge(text: videoCodec, kind: .videoCodec)) }
        if let ch = primaryChannelBadge { b.append(Badge(text: ch, kind: .audioChannel)) }
        if let codec = primaryAudio?.codec, !codec.isEmpty { b.append(Badge(text: codec, kind: .audioCodec)) }
        if let bitrate { b.append(Badge(text: Fmt.bitrate(bitrate), kind: .bitrate)) }
        return b
    }

    /// 一覧で並べる短いバッジ群（例: 1080p · AV1 · 2ch · Opus · 2.2 Mbps）
    var badges: [String] { structuredBadges.map(\.text) }

    /// 再生バー等での 1 行技術サマリー
    var technicalSummary: String {
        var parts: [String] = [resolutionLabel, hdr?.rawValue, videoCodec].compactMap { $0 }
        if let ch = primaryChannelBadge { parts.append(ch) }
        if let codec = primaryAudio?.codec, !codec.isEmpty { parts.append(codec) }
        if let bitrate { parts.append(Fmt.bitrate(bitrate)) }
        return parts.joined(separator: " · ")
    }

    /// AVFoundation でそのまま再生できそうか（できなければ VLC エンジンを使う）
    var isNativelyPlayable: Bool {
        guard ["MP4", "M4V", "MOV", "HLS"].contains(container) else { return false }
        if let v = videoCodec, !["H.264", "HEVC", "ProRes", "MPEG-4", "AV1", "Motion JPEG"].contains(v) { return false }
        let okAudio: Set = ["AAC", "AC-3", "E-AC-3", "ALAC", "MP3", "FLAC", "Opus", "PCM", "HE-AAC"]
        return audio.allSatisfy { okAudio.contains($0.codec) }
    }
}

extension VideoFormat {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        container = try c.decodeIfPresent(String.self, forKey: .container) ?? ""
        videoCodec = try c.decodeIfPresent(String.self, forKey: .videoCodec)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        frameRate = try c.decodeIfPresent(Double.self, forKey: .frameRate)
        bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth)
        hdr = try c.decodeIfPresent(HDRFormat.self, forKey: .hdr)
        audio = try c.decodeIfPresent([AudioStreamInfo].self, forKey: .audio) ?? []
        subtitles = try c.decodeIfPresent([SubtitleStreamInfo].self, forKey: .subtitles) ?? []
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize)
        chapterCount = try c.decodeIfPresent(Int.self, forKey: .chapterCount) ?? 0
    }
}

// MARK: - 外部メタデータ（TMDB）

struct CastMember: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    var character: String?
    var profilePath: String?
}

struct CrewMember: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    var job: String
    var profilePath: String?
}

struct Metadata: Codable, Hashable {
    var tmdbID: Int
    var title: String
    var originalTitle: String?
    var overview: String?
    var tagline: String?
    var genres: [String] = []
    var posterPath: String?
    var backdropPath: String?
    var stillPath: String?
    var rating: Double?
    var year: Int?
    var runtimeMinutes: Int?
    var cast: [CastMember] = []
    var crew: [CrewMember] = []
    var certification: String?

    enum CodingKeys: String, CodingKey {
        case tmdbID, title, originalTitle, overview, tagline, genres, posterPath, backdropPath, stillPath
        case rating, year, runtimeMinutes, cast, crew, certification
    }

    var directors: [CrewMember] { crew.filter { $0.job == "Director" } }
    var writers: [CrewMember] { crew.filter { ["Screenplay", "Writer", "Novel", "Story"].contains($0.job) } }
    var composers: [CrewMember] { crew.filter { $0.job == "Original Music Composer" || $0.job == "Music" } }
}

extension Metadata {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbID = try c.decode(Int.self, forKey: .tmdbID)
        title = try c.decode(String.self, forKey: .title)
        originalTitle = try c.decodeIfPresent(String.self, forKey: .originalTitle)
        overview = try c.decodeIfPresent(String.self, forKey: .overview)
        tagline = try c.decodeIfPresent(String.self, forKey: .tagline)
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        posterPath = try c.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try c.decodeIfPresent(String.self, forKey: .backdropPath)
        stillPath = try c.decodeIfPresent(String.self, forKey: .stillPath)
        rating = try c.decodeIfPresent(Double.self, forKey: .rating)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        runtimeMinutes = try c.decodeIfPresent(Int.self, forKey: .runtimeMinutes)
        cast = try c.decodeIfPresent([CastMember].self, forKey: .cast) ?? []
        crew = try c.decodeIfPresent([CrewMember].self, forKey: .crew) ?? []
        certification = try c.decodeIfPresent(String.self, forKey: .certification)
    }
}

// MARK: - ライブラリ項目

struct MediaItem: Identifiable, Codable, Hashable {
    var id: String
    var source: MediaSource
    var fileName: String
    var kind: MediaKind
    var parsedTitle: String
    var year: Int?
    var showTitle: String?
    var season: Int?
    var episode: Int?
    var episodeTitle: String?
    var format: VideoFormat?
    var addedAt: Date
    var metadata: Metadata?
    var metadataAttempted = false
    var subtitleFiles: [String] = []
    var folder: String = ""

    enum CodingKeys: String, CodingKey {
        case id, source, fileName, kind, parsedTitle, year, showTitle, season, episode, episodeTitle
        case format, addedAt, metadata, metadataAttempted, subtitleFiles, folder
    }

    var title: String {
        if kind == .episode {
            return metadata?.title ?? episodeTitle ?? episodeCode ?? parsedTitle
        }
        return metadata?.title ?? parsedTitle
    }

    var displayYear: Int? { metadata?.year ?? year }

    var episodeCode: String? {
        guard let episode else { return nil }
        return String(format: "S%02dE%02d", season ?? 1, episode)
    }

    var showKey: String? { showTitle.map(MediaItem.normalize) }

    /// 「S01E02 タイトル」（タイトルが無いときはコードだけ）
    var episodeLabel: String {
        guard let code = episodeCode else { return title }
        return title == code ? code : "\(code) \(title)"
    }

    var duration: Double? { format?.duration ?? metadata?.runtimeMinutes.map { Double($0) * 60 } }

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

extension MediaItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        source = try c.decode(MediaSource.self, forKey: .source)
        fileName = try c.decode(String.self, forKey: .fileName)
        kind = try c.decodeIfPresent(MediaKind.self, forKey: .kind) ?? .video
        parsedTitle = try c.decodeIfPresent(String.self, forKey: .parsedTitle) ?? (fileName as NSString).deletingPathExtension
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        showTitle = try c.decodeIfPresent(String.self, forKey: .showTitle)
        season = try c.decodeIfPresent(Int.self, forKey: .season)
        episode = try c.decodeIfPresent(Int.self, forKey: .episode)
        episodeTitle = try c.decodeIfPresent(String.self, forKey: .episodeTitle)
        format = try c.decodeIfPresent(VideoFormat.self, forKey: .format)
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? .now
        metadata = try c.decodeIfPresent(Metadata.self, forKey: .metadata)
        metadataAttempted = try c.decodeIfPresent(Bool.self, forKey: .metadataAttempted) ?? false
        subtitleFiles = try c.decodeIfPresent([String].self, forKey: .subtitleFiles) ?? []
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? ""
    }
}

struct PlaybackProgress: Codable, Hashable {
    var position: Double
    var duration: Double
    var updatedAt: Date
    var finished: Bool

    enum CodingKeys: String, CodingKey { case position, duration, updatedAt, finished }

    var fraction: Double { duration > 0 ? min(1, position / duration) : 0 }
    var isResumable: Bool { !finished && position > 30 && fraction < 0.95 }
}

extension PlaybackProgress {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        finished = try c.decodeIfPresent(Bool.self, forKey: .finished) ?? false
    }
}

// MARK: - TV 番組（エピソードの集約）

struct Show: Identifiable, Hashable {
    var id: String          // 正規化した番組名
    var title: String
    var episodes: [MediaItem]
    var metadata: Metadata?

    var seasons: [Int] { Array(Set(episodes.map { $0.season ?? 1 })).sorted() }
    var year: Int? { metadata?.year ?? episodes.compactMap(\.year).min() }
    var addedAt: Date { episodes.map(\.addedAt).max() ?? .distantPast }
}

// MARK: - ナビゲーション

struct ShowRoute: Hashable { let id: String }
struct PersonRoute: Hashable { let id: Int; let name: String; let profilePath: String? }
struct GenreRoute: Hashable { let name: String }
struct ItemRoute: Hashable { let id: String }

// MARK: - 言語名

enum LanguageName {
    static func display(_ code: String?) -> String? {
        guard let code, !code.isEmpty, code != "und" else { return nil }
        let normalized = iso639_2to1[code] ?? code
        return Locale(identifier: "ja_JP").localizedString(forLanguageCode: normalized) ?? code
    }

    private static let iso639_2to1: [String: String] = [
        "jpn": "ja", "eng": "en", "fre": "fr", "fra": "fr", "ger": "de", "deu": "de", "spa": "es",
        "ita": "it", "chi": "zh", "zho": "zh", "kor": "ko", "rus": "ru", "por": "pt", "dut": "nl",
        "nld": "nl", "swe": "sv", "nor": "no", "dan": "da", "fin": "fi", "pol": "pl", "tur": "tr",
        "ara": "ar", "hin": "hi", "tha": "th", "vie": "vi", "ind": "id", "heb": "he", "gre": "el",
        "ell": "el", "cze": "cs", "ces": "cs", "hun": "hu", "ukr": "uk",
    ]
}

// MARK: - 書式

enum Fmt {
    static func time(_ t: Double, forceHours: Bool = false) -> String {
        guard t.isFinite, t >= 0 else { return "--:--" }
        let s = Int(t.rounded(.down))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 || forceHours { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }

    static func runtime(_ t: Double) -> String {
        if t < 60 { return L("%d秒", max(1, Int(t.rounded()))) }
        let m = Int((t / 60).rounded())
        return m >= 60 ? L("%d時間%d分", m / 60, m % 60) : L("%d分", m)
    }

    static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    static func bitrate(_ bps: Int) -> String {
        bps >= 1_000_000 ? String(format: "%.1f Mbps", Double(bps) / 1_000_000) : "\(bps / 1000) kbps"
    }
}
