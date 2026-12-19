import Foundation

// 実行方法:
// swiftc -module-cache-path /tmp/kinora_test_modcache \
//   Shared/Models/MediaItem.swift Shared/Library/FilenameParser.swift \
//   Shared/Library/MKVReader.swift Shared/Player/Subtitles.swift \
//   Tests/KinoraTests.swift -o /tmp/kinora_tests && /tmp/kinora_tests

private var passed = 0
private var failed = 0

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("FAIL [\(file):\(line)] \(message)")
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    if actual == expected {
        passed += 1
    } else {
        failed += 1
        print("FAIL [\(file):\(line)] \(message) expected=\(expected) actual=\(actual)")
    }
}

// MARK: - FilenameParser

func testFilenameParser() {
    let movie = FilenameParser.parse(fileName: "The.Matrix.1999.2160p.UHD.BluRay.x265-GRP.mkv")
    expectEqual(movie.kind, .movie, "movie kind")
    expectEqual(movie.title, "The Matrix", "movie title")
    expectEqual(movie.year, 1999, "movie year")

    let tv = FilenameParser.parse(fileName: "Breaking.Bad.S02E05.Breakage.1080p.mkv")
    expectEqual(tv.kind, .episode, "tv kind")
    expectEqual(tv.showTitle, "Breaking Bad", "tv showTitle")
    expectEqual(tv.season, 2, "tv season")
    expectEqual(tv.episode, 5, "tv episode")
    expectEqual(tv.episodeTitle, "Breakage", "tv episodeTitle")

    let anime = FilenameParser.parse(fileName: "[Group] 葬送のフリーレン - 07 (1080p).mkv")
    expectEqual(anime.kind, .episode, "anime kind")
    expectEqual(anime.showTitle, "葬送のフリーレン", "anime showTitle")
    expectEqual(anime.season, 1, "anime season")
    expectEqual(anime.episode, 7, "anime episode")

    let folderEp = FilenameParser.parse(fileName: "05.mkv", folders: ["Frieren", "Season 2"])
    expectEqual(folderEp.kind, .episode, "folder episode kind")
    expectEqual(folderEp.showTitle, "Frieren", "folder showTitle")
    expectEqual(folderEp.season, 2, "folder season")
    expectEqual(folderEp.episode, 5, "folder episode")

    let clip = FilenameParser.parse(fileName: "vacation_clip.mp4")
    expectEqual(clip.kind, .video, "clip kind")
    expectEqual(clip.title, "vacation clip", "clip title")
}

// MARK: - MKVReader

private func ebmlSize(_ n: Int) -> Data {
    if n < 0x7F { return Data([UInt8(0x80 | n)]) }
    if n < 0x3FFF { return Data([UInt8(0x40 | (n >> 8)), UInt8(n & 0xFF)]) }
    fatalError("size too large for test helper")
}

private func ebmlElement(_ id: [UInt8], _ payload: Data) -> Data {
    var d = Data(id)
    d.append(ebmlSize(payload.count))
    d.append(payload)
    return d
}

private func ebmlUInt(_ id: [UInt8], _ value: UInt64) -> Data {
    var bytes: [UInt8] = []
    var v = value
    repeat {
        bytes.insert(UInt8(v & 0xFF), at: 0)
        v >>= 8
    } while v > 0
    return ebmlElement(id, Data(bytes))
}

private func ebmlFloat64(_ id: [UInt8], _ value: Double) -> Data {
    var bits = value.bitPattern.bigEndian
    return ebmlElement(id, Data(bytes: &bits, count: 8))
}

private func ebmlString(_ id: [UInt8], _ s: String) -> Data {
    ebmlElement(id, Data(s.utf8))
}

func testMKVReader() {
    // 合成 MKV ヘッダ: AV1 1920x1080 + Opus 2ch 48kHz + SRT, 120秒
    let ebmlHeader = ebmlElement([0x1A, 0x45, 0xDF, 0xA3], ebmlString([0x42, 0x82], "matroska"))
    let info = ebmlElement([0x15, 0x49, 0xA9, 0x66],
        ebmlUInt([0x2A, 0xD7, 0xB1], 1_000_000) + ebmlFloat64([0x44, 0x89], 120_000.0)
    )
    let videoSettings = ebmlElement([0xE0], ebmlUInt([0xB0], 1920) + ebmlUInt([0xBA], 1080))
    let videoTrack = ebmlElement([0xAE],
        ebmlUInt([0x83], 1) + ebmlString([0x86], "V_AV1") + videoSettings
    )
    let audioSettings = ebmlElement([0xE1], ebmlUInt([0x9F], 2) + ebmlFloat64([0xB5], 48000.0))
    let audioTrack = ebmlElement([0xAE],
        ebmlUInt([0x83], 2) + ebmlString([0x86], "A_OPUS") + ebmlString([0x22, 0xB5, 0x9C], "jpn") + audioSettings
    )
    let subTrack = ebmlElement([0xAE],
        ebmlUInt([0x83], 17) + ebmlString([0x86], "S_TEXT/UTF8") + ebmlString([0x22, 0xB5, 0x9C], "jpn")
    )
    let tracks = ebmlElement([0x16, 0x54, 0xAE, 0x6B], videoTrack + audioTrack + subTrack)
    let segment = ebmlElement([0x18, 0x53, 0x80, 0x67], info + tracks)
    let mkvData = ebmlHeader + segment

    let fmt = MKVReader.probe(data: mkvData, fileSize: 30_000_000)
    expect(fmt != nil, "MKVReader should parse valid synthetic MKV")
    if let fmt {
        expectEqual(fmt.container, "MKV", "container")
        expectEqual(fmt.videoCodec, "AV1", "videoCodec")
        expectEqual(fmt.width, 1920, "width")
        expectEqual(fmt.height, 1080, "height")
        expectEqual(fmt.duration, 120.0, "duration")
        expectEqual(fmt.audio.count, 1, "audio count")
        expectEqual(fmt.audio.first?.codec, "Opus", "audio codec")
        expectEqual(fmt.audio.first?.channels, 2, "audio channels")
        expectEqual(fmt.subtitles.count, 1, "subtitle count")
        expectEqual(fmt.subtitles.first?.codec, "SRT", "subtitle codec")
        expectEqual(fmt.badges, ["1080p", "AV1", "2ch", "Opus", "2.0 Mbps"], "badges")
        expectEqual(fmt.technicalSummary, "1080p · AV1 · 2ch · Opus · 2.0 Mbps", "technicalSummary")
    }

    expect(MKVReader.probe(data: Data([0x00, 0x01, 0x02, 0x03]), fileSize: 4) == nil, "invalid header returns nil")
    expect(MKVReader.probe(data: Data(), fileSize: 0) == nil, "empty data returns nil")
}

// MARK: - Subtitles

func testSubtitles() {
    let srt = """
    1
    00:00:01,500 --> 00:00:04,000
    <i>Hello</i>
    World

    2
    00:00:05,000 --> 00:00:07,250
    Second line
    """
    let cues = SubtitleDocument.parse(srt, ext: "srt")
    expectEqual(cues.count, 2, "srt cue count")
    expectEqual(cues[0].text, "Hello\nWorld", "srt stripped tags")
    expectEqual(cues[0].start, 1.5, "srt start")
    expectEqual(cues[0].end, 4.0, "srt end")

    let doc = SubtitleDocument(name: "test.srt", cues: cues)
    expectEqual(doc.text(at: 1.0), nil, "before first cue")
    expectEqual(doc.text(at: 2.0), "Hello\nWorld", "inside first cue")
    expectEqual(doc.text(at: 4.0), nil, "at end boundary")
    expectEqual(doc.text(at: 6.0), "Second line", "inside second cue")

    let ass = """
    [Events]
    Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
    Dialogue: 0,0:00:10.00,0:00:12.50,Default,,0,0,0,,{\\i1}テスト\\N2行目
    """
    let assCues = SubtitleDocument.parse(ass, ext: "ass")
    expectEqual(assCues.count, 1, "ass cue count")
    expectEqual(assCues[0].start, 10.0, "ass start")
    expectEqual(assCues[0].end, 12.5, "ass end")
    expectEqual(assCues[0].text, "テスト\n2行目", "ass text")

    let sjis = "日本語字幕".data(using: .shiftJIS)!
    expectEqual(SubtitleDocument.decode(sjis), "日本語字幕", "Shift_JIS decode")
}

// MARK: - Codable 後方互換

func testCodableBackwardCompatibility() {
    // metadataAttempted, subtitleFiles, folder, chapterCount, genres, cast, crew 等が欠けた最小 JSON
    let minimalJSON = """
    {
      "id": "local:/Movies/sample.mkv",
      "source": { "local": { "path": "/Movies/sample.mkv" } },
      "fileName": "sample.mkv",
      "format": { "container": "MKV", "videoCodec": "AV1" },
      "metadata": { "tmdbID": 42, "title": "Sample" }
    }
    """
    let item = try? JSONDecoder().decode(MediaItem.self, from: Data(minimalJSON.utf8))
    expect(item != nil, "minimal MediaItem JSON should decode")
    if let item {
        expectEqual(item.kind, .video, "default kind")
        expectEqual(item.parsedTitle, "sample", "default parsedTitle")
        expectEqual(item.metadataAttempted, false, "default metadataAttempted")
        expectEqual(item.subtitleFiles, [], "default subtitleFiles")
        expectEqual(item.folder, "", "default folder")
        expectEqual(item.format?.chapterCount, 0, "default chapterCount")
        expectEqual(item.format?.audio.count, 0, "default audio")
        expectEqual(item.metadata?.genres, [], "default genres")
    }

    let minimalProgress = try? JSONDecoder().decode(PlaybackProgress.self, from: Data("{}".utf8))
    expect(minimalProgress != nil, "minimal PlaybackProgress should decode")
    expectEqual(minimalProgress?.position, 0, "default position")
    expectEqual(minimalProgress?.finished, false, "default finished")
}

@main
struct TestRunner {
    static func main() {
        testFilenameParser()
        testMKVReader()
        testSubtitles()
        testCodableBackwardCompatibility()
        print("KinoraTests: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
