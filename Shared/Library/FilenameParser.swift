import Foundation

/// ファイル名（とフォルダ名）から作品名・年・シーズン/エピソードを推定する。
/// 例: "The.Matrix.1999.2160p.UHD.BluRay.x265-GRP.mkv" → 映画「The Matrix」(1999)
///     "Breaking.Bad.S02E05.Breakage.1080p.mkv"      → 番組「Breaking Bad」S2E5「Breakage」
///     "[Group] 葬送のフリーレン - 07 (1080p).mkv"     → 番組「葬送のフリーレン」S1E7
struct ParsedName: Equatable {
    var kind: MediaKind
    var title: String
    var year: Int?
    var showTitle: String?
    var season: Int?
    var episode: Int?
    var episodeTitle: String?
}

enum FilenameParser {
    static func parse(fileName: String, folders: [String] = []) -> ParsedName {
        let base = (fileName as NSString).deletingPathExtension
        var name = stripBrackets(base)
        name = spaced(name)

        // S01E02 / s1e2 / 1x02
        if let m = firstMatch(#"(?i)^(.*?)[\s\-]*\bS(\d{1,2})[\s\-]*E(\d{1,3})(?:[\s\-]*E\d{1,3})?\b(.*)$"#, in: name)
            ?? firstMatch(#"(?i)^(.*?)[\s\-]*\b(\d{1,2})x(\d{2,3})\b(.*)$"#, in: name) {
            var show = cleanTitle(m[1])
            if show.isEmpty { show = showFromFolders(folders) ?? "不明な番組" }
            return ParsedName(
                kind: .episode, title: show, year: year(in: m[1]), showTitle: show,
                season: Int(m[2]), episode: Int(m[3]), episodeTitle: nonEmpty(cleanTitle(m[4]))
            )
        }

        // アニメ系: "番組名 - 07" / "番組名 第7話" / "番組名 #07"
        if let m = firstMatch(#"^(.+?)\s+(?:-\s+|#|第)(\d{1,3})(?:v\d)?(?:話)?(?:\s+(.*))?$"#, in: name),
           let ep = Int(m[2]), year(in: m[2]) == nil {
            let show = cleanTitle(m[1])
            if !show.isEmpty {
                return ParsedName(
                    kind: .episode, title: show, year: nil, showTitle: show,
                    season: seasonFromFolders(folders) ?? 1, episode: ep, episodeTitle: nonEmpty(cleanTitle(m[3]))
                )
            }
        }

        // "Season 2/05.mkv" のようにフォルダで番組を表している場合
        if let season = seasonFromFolders(folders), let show = showFromFolders(folders),
           let m = firstMatch(#"^(?:E|Ep|Episode\s*)?(\d{1,3})\b\s*(.*)$"#, in: name), let ep = Int(m[1]) {
            return ParsedName(kind: .episode, title: show, year: nil, showTitle: show,
                              season: season, episode: ep, episodeTitle: nonEmpty(cleanTitle(m[2])))
        }

        // 映画: タイトルの後ろに年
        let years = allMatches(#"(?:^|[\s(\[])((?:19|20)\d{2})(?=$|[\s)\]])"#, in: name)
        if let last = years.last(where: { $0.range.location > 0 }) {
            let ns = name as NSString
            let before = ns.substring(to: last.range.location)
            let y = Int(ns.substring(with: last.range(at: 1)))
            let title = cleanTitle(before)
            if !title.isEmpty {
                return ParsedName(kind: .movie, title: title, year: y)
            }
        }

        let title = cleanTitle(name)
        let inMovieFolder = folders.contains { ["movies", "movie", "映画", "films"].contains($0.lowercased()) }
        let looksLikeRelease = name != cleanTitle(name) // 1080p 等のタグ付き → たぶん映画
        return ParsedName(kind: inMovieFolder || looksLikeRelease ? .movie : .video,
                          title: title.isEmpty ? base : title)
    }

    // MARK: - 下請け

    private static let junk: Set<String> = [
        "2160p", "1440p", "1080p", "1080i", "720p", "576p", "480p", "4k", "8k", "uhd", "fhd", "hd", "sd",
        "bluray", "blu-ray", "bdrip", "brrip", "bdremux", "remux", "web-dl", "webdl", "webrip", "web", "hdtv",
        "dvdrip", "dvd", "hdrip", "x264", "x265", "h264", "h265", "h.264", "h.265", "hevc", "avc", "av1", "vp9",
        "hdr", "hdr10", "hdr10+", "dv", "dovi", "sdr", "10bit", "8bit", "aac", "ac3", "eac3", "dts", "dts-hd",
        "truehd", "atmos", "flac", "ddp5.1", "dd5.1", "5.1", "7.1", "proper", "repack", "extended", "unrated",
        "imax", "multi", "dual", "subbed", "dubbed", "complete", "internal", "limited", "amzn", "nf", "dsnp",
        "hulu", "atvp", "hmax",
    ]

    /// 先頭・末尾の [グループ名] や [YouTube ID]、(1080p) などを除く
    private static func stripBrackets(_ s: String) -> String {
        var r = s
        r = r.replacingOccurrences(of: #"^\s*(\[[^\]]*\]\s*)+"#, with: "", options: .regularExpression)
        r = r.replacingOccurrences(of: #"(\s*\[[^\]]*\])+\s*$"#, with: "", options: .regularExpression)
        r = r.replacingOccurrences(of: #"\((?i:[^)]*(?:1080p|720p|2160p|x26[45]|hevc|bd|web)[^)]*)\)"#, with: " ", options: .regularExpression)
        // 括弧内の年は残す: "Title (1999)" → "Title 1999"
        r = r.replacingOccurrences(of: #"\(((?:19|20)\d{2})\)"#, with: " $1 ", options: .regularExpression)
        return r
    }

    /// 区切りのドット・アンダースコアを空白に（"Mr. Robot" のような略語の後のドットは残らなくてよい）
    private static func spaced(_ s: String) -> String {
        var r = s
        if !r.contains(" ") || r.filter({ $0 == "." }).count >= 2 {
            // "5.1" "7.1" のような 1 桁.1 桁だけ残し、他のドットは区切りとみなす
            r = r.replacingOccurrences(of: #"(?<!\b\d)\.|\.(?!\d\b)"#, with: " ", options: .regularExpression)
        }
        r = r.replacingOccurrences(of: "_", with: " ")
        return r.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func cleanTitle(_ s: String) -> String {
        var words: [Substring] = []
        for w in s.split(separator: " ") {
            let lw = w.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]()-"))
            if junk.contains(lw) || lw.hasPrefix("x26") || lw.hasPrefix("h26") { break }
            words.append(w)
        }
        var r = words.joined(separator: " ")
        r = r.replacingOccurrences(of: #"[\s\-–:._]+$"#, with: "", options: .regularExpression)
        r = r.replacingOccurrences(of: #"^[\s\-–:._]+"#, with: "", options: .regularExpression)
        // 末尾のリリースグループ "-GRP" を除去（"Spider-Man" は残す）
        r = r.replacingOccurrences(of: #"\s-\s?[A-Za-z0-9]+$"#, with: "", options: .regularExpression)
        return r.trimmingCharacters(in: .whitespaces)
    }

    private static func year(in s: String) -> Int? {
        guard let m = firstMatch(#"\b((?:19|20)\d{2})\b"#, in: s) else { return nil }
        return Int(m[1])
    }

    private static func seasonFromFolders(_ folders: [String]) -> Int? {
        for f in folders.reversed() {
            if let m = firstMatch(#"(?i)^(?:season|series|シーズン|s)\s*(\d{1,2})$"#, in: f.trimmingCharacters(in: .whitespaces)) {
                return Int(m[1])
            }
            if let m = firstMatch(#"^第(\d{1,2})期$"#, in: f) { return Int(m[1]) }
        }
        return nil
    }

    private static func showFromFolders(_ folders: [String]) -> String? {
        let candidates = folders.filter { seasonFromFolders([$0]) == nil }
        guard let last = candidates.last else { return nil }
        let t = cleanTitle(spaced(stripBrackets(last)))
        return t.isEmpty ? nil : t
    }

    private static func nonEmpty(_ s: String) -> String? { s.isEmpty ? nil : s }

    private static func firstMatch(_ pattern: String, in s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : (s as NSString).substring(with: r)
        }
    }

    private static func allMatches(_ pattern: String, in s: String) -> [NSTextCheckingResult] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s))
    }
}
