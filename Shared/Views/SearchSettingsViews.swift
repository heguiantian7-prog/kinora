import SwiftUI

// MARK: - 検索

struct SearchView: View {
    @Environment(LibraryStore.self) private var library
    @State private var query = ""

    private struct PersonHit: Identifiable, Hashable {
        var id: Int
        var name: String
        var profile: String?
        var count: Int
    }

    var body: some View {
        List {
            if query.isEmpty {
                if !library.genres.isEmpty {
                    Section("ジャンルから探す") {
                        ForEach(library.genres) { g in
                            NavigationLink(value: GenreRoute(name: g.name)) {
                                HStack { Text(g.name); Spacer(); Text("\(g.count)").foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            } else {
                let movies = match(library.movies)
                let videos = match(library.videos)
                let shows = library.shows.filter { s in
                    hit(s.title) || hit(s.metadata?.originalTitle) || s.episodes.contains { hit($0.title) || hit($0.fileName) }
                }
                let people = matchPeople()
                if !movies.isEmpty { Section("映画") { ForEach(movies) { m in NavigationLink(value: ItemRoute(id: m.id)) { row(m) } } } }
                if !shows.isEmpty {
                    Section("TV 番組") {
                        ForEach(shows) { s in
                            NavigationLink(value: ShowRoute(id: s.id)) {
                                HStack(spacing: 12) {
                                    PosterView(item: nil, show: s, width: 44)
                                    VStack(alignment: .leading) {
                                        Text(s.title).font(.subheadline.weight(.semibold))
                                        Text("\(s.episodes.count) 話").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                if !people.isEmpty {
                    Section("人物") {
                        ForEach(people) { p in
                            NavigationLink(value: PersonRoute(id: p.id, name: p.name, profilePath: p.profile)) {
                                HStack(spacing: 12) {
                                    ArtImage(sources: [.tmdb(p.profile, size: "w185")], maxPixel: 120) { GradientPlaceholder(icon: "person.fill") }
                                        .frame(width: 40, height: 40).clipShape(Circle())
                                    Text(p.name)
                                    Spacer()
                                    Text("\(p.count) 作品").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if !videos.isEmpty { Section("ビデオ") { ForEach(videos) { v in NavigationLink(value: ItemRoute(id: v.id)) { row(v) } } } }
                if movies.isEmpty && shows.isEmpty && videos.isEmpty && people.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .navigationTitle("検索")
        .searchable(text: $query, prompt: "タイトル・人物・ファイル名")
    }

    private func hit(_ s: String?) -> Bool { s?.localizedStandardContains(query) == true }

    private func match(_ items: [MediaItem]) -> [MediaItem] {
        items.filter { hit($0.title) || hit($0.metadata?.originalTitle) || hit($0.fileName) || hit($0.parsedTitle) }
    }

    private func matchPeople() -> [PersonHit] {
        var map: [Int: PersonHit] = [:]
        for m in library.movies.compactMap(\.metadata) + library.shows.compactMap(\.metadata) {
            for c in m.cast where hit(c.name) { map[c.id, default: PersonHit(id: c.id, name: c.name, profile: c.profilePath, count: 0)].count += 1 }
            for c in m.crew where hit(c.name) {
                if map[c.id] == nil { map[c.id] = PersonHit(id: c.id, name: c.name, profile: c.profilePath, count: 0) }
                map[c.id]!.count += 1
            }
        }
        return map.values.sorted { $0.count > $1.count }.prefix(20).map { $0 }
    }

    private func row(_ m: MediaItem) -> some View {
        HStack(spacing: 12) {
            if m.metadata?.posterPath != nil { PosterView(item: m, width: 44) } else { LandscapeArt(item: m).frame(width: 80) }
            VStack(alignment: .leading, spacing: 2) {
                Text(m.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text([m.displayYear.map(String.init), m.format?.resolutionLabel].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 設定

struct SettingsView: View {
    @Environment(LibraryStore.self) private var library
    @AppStorage("enginePreference") private var engine: EngineKind = .auto
    @AppStorage("defaultRate") private var defaultRate = 1.0
    @AppStorage("resumePolicy") private var resumePolicy = "auto"
    @AppStorage("autoplayNext") private var autoplayNext = true
    @AppStorage("backgroundAudio") private var backgroundAudio = true
    @AppStorage("seekStep") private var seekStep = 10
    @AppStorage("gesturesEnabled") private var gestures = true
    @AppStorage("hardwareDecoding") private var hardwareDecoding = true
    @AppStorage("networkCaching") private var networkCaching = 1500
    @AppStorage("autoSubtitles") private var autoSubtitles = true
    @AppStorage("subtitleSize") private var subtitleSize = 22.0
    @AppStorage("subtitleStyle") private var subtitleStyle = "shadow"
    @AppStorage("subtitleColor") private var subtitleColor = "white"
    @AppStorage("metadataLanguage") private var metadataLanguage = "ja-JP"
    @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.system.rawValue
    @State private var tmdbKey = Keychain.tmdbKey
    @State private var cacheSize: Int64 = 0

    var body: some View {
        Form {
            Section {
                Picker("表示言語", selection: Binding(
                    get: { AppLanguage(rawValue: appLanguageRaw) ?? .system },
                    set: { newLang in
                        appLanguageRaw = newLang.rawValue
                        AppLanguage.apply(newLang)
                    }
                )) {
                    Text("システムに従う").tag(AppLanguage.system)
                    Text("日本語").tag(AppLanguage.japanese)
                    Text("English").tag(AppLanguage.english)
                }
            } header: {
                Text("一般")
            } footer: {
                Text("画面の表示言語を切り替えます。メニューバーなど一部の項目はアプリを再起動すると完全に反映されます。")
            }

            Section {
                Picker("再生エンジン", selection: $engine) {
                    ForEach(EngineKind.allCases) { Text($0.label).tag($0) }
                }
                Picker("続きから再生", selection: $resumePolicy) {
                    Text("自動で続きから").tag("auto")
                    Text("常に最初から").tag("never")
                }
                Toggle("次のエピソードを自動再生", isOn: $autoplayNext)
                #if os(iOS)
                Toggle("バックグラウンドで音声を再生", isOn: $backgroundAudio)
                #endif
                Picker("既定の再生速度", selection: $defaultRate) {
                    ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { Text(SignalPath.rateText(Float($0))).tag($0) }
                }
                Picker("スキップ間隔", selection: $seekStep) {
                    ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) 秒").tag($0) }
                }
                #if os(iOS)
                Toggle("スワイプ操作（シーク・明るさ・音量）", isOn: $gestures)
                #endif
            } header: {
                Text("再生")
            } footer: {
                Text("自動: MP4 / MOV など \(Platform.isMac ? "macOS" : "iOS") が直接扱える形式は AVFoundation（PiP・AirPlay・HDR 対応）、MKV・AVI・DTS 音声・ASS 字幕などは libVLC で再生します。AVFoundation で開けなかった場合も自動で libVLC に切り替えます。")
            }

            if VLCSupport.isAvailable {
                Section {
                    Toggle("ハードウェアデコード", isOn: $hardwareDecoding)
                    VStack(alignment: .leading) {
                        Text("ネットワークキャッシュ  \(networkCaching) ms")
                        Slider(value: Binding(get: { Double(networkCaching) }, set: { networkCaching = Int($0) }), in: 300...10000, step: 100)
                    }
                } header: { Text("libVLC") } footer: {
                    Text("Wi-Fi が不安定で途切れる場合はネットワークキャッシュを増やしてください。")
                }
            }

            Section("字幕") {
                Toggle("外部字幕ファイルを自動で表示", isOn: $autoSubtitles)
                VStack(alignment: .leading) {
                    Text("文字サイズ  \(Int(subtitleSize))")
                    Slider(value: $subtitleSize, in: 14...40, step: 1)
                }
                Picker("背景", selection: $subtitleStyle) {
                    Text("影").tag("shadow")
                    Text("半透明の帯").tag("box")
                    Text("なし").tag("none")
                }
                Picker("文字色", selection: $subtitleColor) {
                    Text("白").tag("white")
                    Text("黄").tag("yellow")
                }
                SubtitleOverlayText(text: "字幕のプレビュー\nSubtitle preview")
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(LinearGradient(colors: [.gray, .black], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 8))
            }

            Section {
                SecureField("TMDB API キー / 読み取りアクセストークン", text: $tmdbKey)
                    .plainInput()
                    .onChange(of: tmdbKey) { _, newValue in Keychain.tmdbKey = newValue }
                Picker("言語", selection: $metadataLanguage) {
                    Text("日本語").tag("ja-JP")
                    Text("English").tag("en-US")
                }
                Button("作品情報を今すぐ取得") { Task { await library.enrichMetadata(force: true) } }
                    .disabled(tmdbKey.isEmpty || library.isScanning)
                Link("API キーを取得（themoviedb.org）", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
            } header: {
                Text("作品情報")
            } footer: {
                Text("ポスター・あらすじ・出演者・ジャンルを The Movie Database から取得します。This product uses the TMDB API but is not endorsed or certified by TMDB.")
            }

            Section("ライブラリとストレージ") {
                LabeledContent("動画", value: "\(library.items.count) 本")
                Button("ライブラリを再スキャン") { Task { await library.rescan() } }.disabled(library.isScanning)
                LabeledContent("画像キャッシュ", value: Fmt.bytes(cacheSize))
                Button("キャッシュを消去", role: .destructive) {
                    Task { await ImageCache.shared.clearAll(); cacheSize = await ImageCache.shared.diskUsage() }
                }
            }

            Section {
                LabeledContent("バージョン", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                LabeledContent("libVLC", value: VLCSupport.isAvailable ? VLCSupport.version : "未組み込み")
            } header: { Text("情報") } footer: {
                Text("Kinora は libVLC（VideoLAN, LGPL 2.1）を使用しています。")
            }
        }
        .navigationTitle("設定")
        .task { cacheSize = await ImageCache.shared.diskUsage() }
    }
}

/// 字幕の描画（設定の見た目を反映）
struct SubtitleOverlayText: View {
    let text: String
    var scale: CGFloat = 1
    @AppStorage("subtitleSize") private var size = 22.0
    @AppStorage("subtitleStyle") private var style = "shadow"
    @AppStorage("subtitleColor") private var color = "white"

    var body: some View {
        Text(text)
            .font(.system(size: size * scale, weight: .semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(color == "yellow" ? Color(red: 1, green: 0.92, blue: 0.35) : .white)
            .shadow(color: .black.opacity(style == "shadow" ? 0.95 : 0), radius: 1, x: 1, y: 1)
            .shadow(color: .black.opacity(style == "shadow" ? 0.8 : 0), radius: 4)
            .padding(.horizontal, style == "box" ? 10 : 0)
            .padding(.vertical, style == "box" ? 4 : 0)
            .background(style == "box" ? Color.black.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}
