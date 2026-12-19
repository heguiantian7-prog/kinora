import Foundation

struct SubtitleCue: Hashable {
    let start: Double
    let end: Double
    let text: String
}

/// 外部字幕ファイル（SRT / WebVTT / ASS・SSA / SAMI）。AVFoundation エンジンではこれを自前で描画する。
struct SubtitleDocument {
    let name: String
    let cues: [SubtitleCue]

    func text(at t: Double) -> String? {
        // 二分探索で t 以前に始まる最後のキューを探し、重なっているものを集める
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= t { lo = mid + 1 } else { hi = mid }
        }
        var lines: [String] = []
        var i = lo - 1
        while i >= 0 && i >= lo - 8 {
            let c = cues[i]
            if c.start <= t && t < c.end { lines.insert(c.text, at: 0) }
            i -= 1
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func load(url: URL, headers: [String: String] = [:]) async -> SubtitleDocument? {
        let data: Data
        if url.isFileURL {
            guard let d = try? Data(contentsOf: url) else { return nil }
            data = d
        } else {
            var req = URLRequest(url: url, timeoutInterval: 20)
            headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
            guard let (d, _) = try? await URLSession.shared.data(for: req) else { return nil }
            data = d
        }
        guard let text = decode(data) else { return nil }
        let cues = parse(text, ext: url.pathExtension.lowercased())
        guard !cues.isEmpty else { return nil }
        return SubtitleDocument(name: url.lastPathComponent, cues: cues.sorted { $0.start < $1.start })
    }

    /// 文字コード判定: UTF-8 / UTF-16 (BOM) / Shift_JIS / EUC-JP / Windows-1252
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        for enc in [String.Encoding.utf8, .shiftJIS, .japaneseEUC, .windowsCP1252] {
            if let s = String(data: data, encoding: enc) { return s }
        }
        return nil
    }

    static func parse(_ raw: String, ext: String) -> [SubtitleCue] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
        if ext == "ass" || ext == "ssa" || text.contains("[Events]") { return parseASS(text) }
        if ext == "smi" || text.range(of: "<SAMI>", options: .caseInsensitive) != nil { return parseSAMI(text) }
        return parseSRTorVTT(text)
    }

    // MARK: SRT / WebVTT

    private static func parseSRTorVTT(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count == 2, let s = timestamp(parts[0]),
                  let e = timestamp(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "") else { continue }
            let body = lines[(ti + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let clean = stripTags(body)
            if !clean.isEmpty { cues.append(SubtitleCue(start: s, end: e, text: clean)) }
        }
        return cues
    }

    /// "01:02:03,456" / "02:03.456" / "1:02:03.45"
    static func timestamp(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let comps = t.split(separator: ":")
        guard (2...3).contains(comps.count) else { return nil }
        var total = 0.0
        for c in comps { guard let v = Double(c) else { return nil }; total = total * 60 + v }
        return total
    }

    private static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: " ")
    }

    // MARK: ASS / SSA

    private static func parseASS(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        var fields: [String] = []
        var inEvents = false
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("[") { inEvents = l.lowercased() == "[events]"; continue }
            guard inEvents else { continue }
            if l.hasPrefix("Format:") {
                fields = l.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            } else if l.hasPrefix("Dialogue:"), !fields.isEmpty {
                let values = l.dropFirst(9).split(separator: ",", maxSplits: fields.count - 1, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard values.count == fields.count,
                      let si = fields.firstIndex(of: "start"), let ei = fields.firstIndex(of: "end"),
                      let ti = fields.firstIndex(of: "text"),
                      let s = timestamp(values[si]), let e = timestamp(values[ei]) else { continue }
                let body = stripTags(values[ti])
                    .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\h", with: " ")
                if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    cues.append(SubtitleCue(start: s, end: e, text: body))
                }
            }
        }
        return cues
    }

    // MARK: SAMI

    private static func parseSAMI(_ text: String) -> [SubtitleCue] {
        guard let re = try? NSRegularExpression(pattern: #"<SYNC\s+Start\s*=\s*"?(\d+)"?[^>]*>(.*?)(?=<SYNC|</BODY|$)"#,
                                                options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let ns = text as NSString
        let syncs: [(Double, String)] = re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (Double(ns.substring(with: $0.range(at: 1))).map { $0 / 1000 } ?? 0,
             stripTags(ns.substring(with: $0.range(at: 2)).replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression))
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var cues: [SubtitleCue] = []
        for (i, s) in syncs.enumerated() where !s.1.isEmpty {
            let end = i + 1 < syncs.count ? syncs[i + 1].0 : s.0 + 5
            cues.append(SubtitleCue(start: s.0, end: end, text: s.1))
        }
        return cues
    }
}
