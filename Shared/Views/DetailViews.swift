import SwiftUI

// MARK: - 作品（映画・ビデオ・エピソード）

struct ItemDetailView: View {
    let itemID: String
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerModel.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var showMatch = false
    @State private var confirmDelete = false

    var body: some View {
        if let item = library.item(id: itemID) {
            content(item)
        } else {
            ContentUnavailableView("見つかりません", systemImage: "questionmark.folder")
        }
    }

    private func content(_ item: MediaItem) -> some View {
        let meta = item.metadata
        let show = library.show(for: item)
        let progress = library.progress(for: item.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                DetailHeader(backdrop: [.tmdb(meta?.backdropPath ?? show?.metadata?.backdropPath, size: "w1280"),
                                        .tmdb(meta?.stillPath, size: "w1280"), .thumbnail(item)],
                             posterItem: item.kind == .episode ? nil : item, posterShow: nil)

                VStack(alignment: .leading, spacing: 12) {
                    if let show {
                        NavigationLink(value: ShowRoute(id: show.id)) {
                            HStack(spacing: 4) {
                                Text(show.title)
                                Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                            }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                    Text(item.title).font(.system(size: 28, weight: .heavy)).fixedSize(horizontal: false, vertical: true)
                    if let o = meta?.originalTitle, o != item.title {
                        Text(o).font(.subheadline).foregroundStyle(.secondary)
                    }
                    infoLine(item)
                    FormatBadges(format: item.format)

                    actionButtons(item, progress: progress)

                    if let p = progress, p.isResumable {
                        HStack(spacing: 10) {
                            ProgressBar(fraction: p.fraction).frame(width: 120)
                            Text("残り \(Fmt.runtime(p.duration - p.position))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal)

                if let tagline = meta?.tagline {
                    Text(tagline).font(.headline).italic().foregroundStyle(.white.opacity(0.85)).padding(.horizontal)
                }
                if let overview = meta?.overview ?? (item.kind == .episode ? nil : show?.metadata?.overview) {
                    Text(overview).font(.body).foregroundStyle(.white.opacity(0.8)).lineSpacing(3).padding(.horizontal)
                }

                if let genres = (meta?.genres.isEmpty == false ? meta?.genres : show?.metadata?.genres), !genres.isEmpty {
                    GenreChips(genres: genres)
                }

                if let m = meta ?? show?.metadata { CreditsSection(meta: m) }

                if item.kind == .movie { RelatedRow(item: item) }

                FileInfoSection(item: item)
            }
            .padding(.bottom, 40)
        }
        .background(Theme.background)
        .ignoresSafeArea(edges: .top)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { showMatch = true } label: { Label("作品情報を修正…", systemImage: "wand.and.stars") }
                    if item.metadata != nil {
                        Button { library.clearMetadata(item) } label: { Label("作品情報を外す", systemImage: "xmark.circle") }
                    }
                    Button { Task { await library.reprobe(item); await ImageCache.shared.removeThumbnail(for: item.id) } } label: {
                        Label("ファイルを再解析", systemImage: "waveform.badge.magnifyingglass")
                    }
                    if case .local(let path) = item.source {
                        #if os(macOS)
                        Button { Platform.reveal(LibraryStore.localURL(path)) } label: { Label("Finder で表示", systemImage: "folder") }
                        #endif
                        Divider()
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label(Platform.isMac ? "ゴミ箱に入れる" : "ファイルを削除", systemImage: "trash")
                        }
                    }
                } label: { Image(systemName: "ellipsis") }
            }
        }
        .sheet(isPresented: $showMatch) { MatchSheet(item: item).sheetSize(width: 560, height: 600) }
        .confirmationDialog("「\(item.fileName)」を削除しますか？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(Platform.isMac ? "ゴミ箱に入れる" : "削除", role: .destructive) { library.delete(item); dismiss() }
        } message: { Text(Platform.isMac ? "ファイルをゴミ箱に移動します。" : "この iPhone からファイルが削除されます。") }
    }

    private func infoLine(_ item: MediaItem) -> some View {
        let meta = item.metadata
        var parts: [String] = []
        if let code = item.episodeCode, item.kind == .episode { parts.append(code) }
        if let y = item.displayYear { parts.append(String(y)) }
        if let d = item.duration { parts.append(Fmt.runtime(d)) }
        if let c = meta?.certification { parts.append(c) }
        return HStack(spacing: 8) {
            Text(parts.joined(separator: " · "))
            if let r = meta?.rating, r > 0 {
                Label(String(format: "%.1f", r), systemImage: "star.fill").labelStyle(.titleAndIcon).foregroundStyle(Theme.gold)
            }
        }
        .font(.subheadline).foregroundStyle(.secondary)
    }

    private func actionButtons(_ item: MediaItem, progress: PlaybackProgress?) -> some View {
        let offline = library.isOffline(item)
        return HStack(spacing: 10) {
            if offline {
                Button {} label: {
                    Label("ドライブを接続してください", systemImage: "externaldrive.badge.xmark")
                        .font(.headline).frame(maxWidth: Platform.isMac ? 260 : .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(true)
            } else {
                Button { player.play(item) } label: {
                    Label(progress?.isResumable == true ? "続きから再生" : "再生", systemImage: "play.fill")
                        .font(.headline).frame(maxWidth: Platform.isMac ? 220 : .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)

                if progress?.isResumable == true {
                    Button { player.play(item, from: 0) } label: { Image(systemName: "backward.end.fill").font(.headline) }
                        .buttonStyle(.glass).controlSize(.large)
                        .accessibilityLabel("最初から再生")
                }
            }
            let watched = library.isWatched(item.id)
            Button { library.setWatched([item.id], !watched) } label: {
                Image(systemName: watched ? "checkmark.circle.fill" : "checkmark.circle").font(.headline)
                    .foregroundStyle(watched ? Theme.accent : .primary)
            }
            .buttonStyle(.glass).controlSize(.large)
            .accessibilityLabel(watched ? "未視聴にする" : "視聴済みにする")
        }
        .padding(.top, 4)
    }
}

// MARK: - 共通: ヘッダー

struct DetailHeader: View {
    let backdrop: [ArtSource]
    var posterItem: MediaItem?
    var posterShow: Show?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ArtImage(sources: backdrop, maxPixel: 1400) { GradientPlaceholder() }
                .frame(height: Metrics.detailHeader).frame(maxWidth: .infinity).clipped()
                .overlay {
                    LinearGradient(stops: [.init(color: .black.opacity(0.4), location: 0), .init(color: .clear, location: 0.3),
                                           .init(color: Theme.background, location: 1)], startPoint: .top, endPoint: .bottom)
                }
            if posterItem?.metadata?.posterPath != nil || posterShow?.metadata?.posterPath != nil {
                PosterView(item: posterItem, show: posterShow, width: Metrics.detailPoster)
                    .shadow(color: .black.opacity(0.6), radius: 16, y: 8)
                    .padding(.leading)
                    .offset(y: 40)
            }
        }
        .padding(.bottom, posterItem?.metadata?.posterPath != nil || posterShow?.metadata?.posterPath != nil ? 40 : 0)
    }
}

struct GenreChips: View {
    let genres: [String]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(genres, id: \.self) { g in
                    NavigationLink(value: GenreRoute(name: g)) {
                        Text(g).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
            .padding(.horizontal)
        }
    }
}

/// 監督・脚本・音楽と出演者。人物をタップするとライブラリ内の関連作品へ（Roon のクレジット横断）
struct CreditsSection: View {
    let meta: Metadata
    @Environment(LibraryStore.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            let crewGroups: [(String, [CrewMember])] = [("監督", meta.directors), ("脚本・原作", meta.writers), ("音楽", meta.composers)]
                .filter { !$0.1.isEmpty }
            if !crewGroups.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(crewGroups, id: \.0) { label, people in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(label).font(.subheadline).foregroundStyle(.secondary).frame(width: 76, alignment: .leading)
                            FlowLayout(spacing: 6) {
                                ForEach(dedupe(people)) { p in
                                    NavigationLink(value: PersonRoute(id: p.id, name: p.name, profilePath: p.profilePath)) {
                                        HStack(spacing: 3) {
                                            Text(p.name)
                                            let n = library.credits(personID: p.id).count
                                            if n > 1 { Text("\(n)").font(.caption2.weight(.bold)).foregroundStyle(Theme.accent) }
                                        }
                                        .font(.subheadline.weight(.semibold))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal)
            }

            if !meta.cast.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "出演")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(meta.cast.prefix(20)) { c in
                                NavigationLink(value: PersonRoute(id: c.id, name: c.name, profilePath: c.profilePath)) {
                                    VStack(spacing: 5) {
                                        ArtImage(sources: [.tmdb(c.profilePath, size: "w185")], maxPixel: 240) { GradientPlaceholder(icon: "person.fill") }
                                            .frame(width: Metrics.personPhoto, height: Metrics.personPhoto).clipShape(Circle())
                                            .overlay(alignment: .bottomTrailing) {
                                                let n = library.credits(personID: c.id).count
                                                if n > 1 {
                                                    Text("\(n)").font(.caption2.weight(.heavy)).padding(.horizontal, 5).padding(.vertical, 1)
                                                        .background(Theme.accent, in: Capsule())
                                                }
                                            }
                                        Text(c.name).font(.caption.weight(.semibold)).lineLimit(1)
                                        if let ch = c.character, !ch.isEmpty {
                                            Text(ch).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    .frame(width: Metrics.personPhoto + 8)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    private func dedupe(_ list: [CrewMember]) -> [CrewMember] {
        var seen = Set<Int>()
        return list.filter { seen.insert($0.id).inserted }
    }
}

/// 同じジャンル・監督の他の作品
struct RelatedRow: View {
    let item: MediaItem
    @Environment(LibraryStore.self) private var library

    var body: some View {
        let related = relatedItems
        if !related.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "関連する作品")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(related) { m in
                            NavigationLink(value: ItemRoute(id: m.id)) {
                                VStack(alignment: .leading, spacing: 4) {
                                    PosterView(item: m, width: Metrics.poster)
                                    Text(m.title).font(.caption.weight(.semibold)).lineLimit(1).frame(width: Metrics.poster, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private var relatedItems: [MediaItem] {
        guard let meta = item.metadata else { return [] }
        let directors = Set(meta.directors.map(\.id))
        let cast = Set(meta.cast.prefix(6).map(\.id))
        let genres = Set(meta.genres)
        return library.movies.filter { $0.id != item.id }.compactMap { m -> (MediaItem, Int)? in
            guard let mm = m.metadata else { return nil }
            var score = 0
            if !directors.isDisjoint(with: mm.directors.map(\.id)) { score += 5 }
            score += 2 * cast.intersection(mm.cast.prefix(10).map(\.id)).count
            score += genres.intersection(mm.genres).count
            return score >= 2 ? (m, score) : nil
        }
        .sorted { $0.1 > $1.1 }.prefix(15).map(\.0)
    }
}

// MARK: - ファイル情報

struct FileInfoSection: View {
    let item: MediaItem
    @Environment(SourcesStore.self) private var sources

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "ファイル情報")
            VStack(spacing: 0) {
                row("ファイル", item.fileName)
                row("場所", location)
                if let f = item.format {
                    row("コンテナ", [f.container, f.fileSize.map(Fmt.bytes), f.bitrate.map(Fmt.bitrate)].compactMap { $0 }.joined(separator: " · "))
                    if f.videoCodec != nil || f.width != nil {
                        row("映像", [f.videoCodec, f.dimensionText, f.frameRateText, f.bitDepth.map { "\($0)bit" }, f.hdr?.rawValue]
                            .compactMap { $0 }.joined(separator: " · "))
                    }
                    ForEach(Array(f.audio.enumerated()), id: \.offset) { i, a in
                        row(i == 0 ? "音声" : "", a.summary)
                    }
                    ForEach(Array(f.subtitles.enumerated()), id: \.offset) { i, s in
                        row(i == 0 ? "字幕" : "", s.summary)
                    }
                    if f.chapterCount > 0 { row("チャプター", "\(f.chapterCount)") }
                    if let d = f.duration { row("長さ", Fmt.time(d, forceHours: true)) }
                    row("再生エンジン", VLCSupport.isAvailable && !f.isNativelyPlayable ? "libVLC（自動選択）" : "AVFoundation（自動選択）")
                }
                ForEach(item.subtitleFiles, id: \.self) { s in
                    row(s == item.subtitleFiles.first ? "外部字幕" : "", (s as NSString).lastPathComponent)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal)
        }
    }

    private var location: String {
        switch item.source {
        case .local(let p): "\(Platform.deviceName) › \((p as NSString).deletingLastPathComponent.isEmpty ? "Kinora" : ((p as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)"
        case .network(let id, let p): "\(sources.source(id: id)?.name ?? "ネットワーク") › \(p.removingPercentEncoding ?? p)"
        case .stream(let u): u
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(.footnote).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            Text(value).font(.footnote).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .overlay(alignment: .top) { if !label.isEmpty { Divider().opacity(0.4) } }
    }
}

// MARK: - 番組

struct ShowDetailView: View {
    let showID: String
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerModel.self) private var player
    @State private var season: Int?
    @State private var showMatch = false

    var body: some View {
        if let show = library.show(id: showID) {
            content(show)
        } else {
            ContentUnavailableView("見つかりません", systemImage: "questionmark.folder")
        }
    }

    private func content(_ show: Show) -> some View {
        let currentSeason = season ?? library.upNext(in: show)?.season ?? show.seasons.first ?? 1
        let episodes = show.episodes.filter { ($0.season ?? 1) == currentSeason }
        let next = library.upNext(in: show)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DetailHeader(backdrop: [.tmdb(show.metadata?.backdropPath, size: "w1280")] + show.episodes.prefix(1).map { .thumbnail($0) },
                             posterItem: nil, posterShow: show)

                VStack(alignment: .leading, spacing: 10) {
                    Text(show.title).font(.system(size: 28, weight: .heavy))
                    HStack(spacing: 8) {
                        Text([show.year.map(String.init), "\(show.seasons.count) シーズン", "\(show.episodes.count) 話"]
                            .compactMap { $0 }.joined(separator: " · "))
                        if let r = show.metadata?.rating, r > 0 {
                            Label(String(format: "%.1f", r), systemImage: "star.fill").foregroundStyle(Theme.gold)
                        }
                    }
                    .font(.subheadline).foregroundStyle(.secondary)

                    if let next {
                        if library.isOffline(next) {
                            Button {} label: {
                                Label("ドライブを接続してください", systemImage: "externaldrive.badge.xmark")
                                    .font(.headline).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass).controlSize(.large)
                            .disabled(true)
                        } else {
                            Button { player.play(next) } label: {
                                Label(nextLabel(next), systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassProminent).controlSize(.large)
                        }
                    }
                    if let overview = show.metadata?.overview {
                        Text(overview).foregroundStyle(.white.opacity(0.8)).lineSpacing(3).lineLimit(6)
                    }
                }
                .padding(.horizontal)

                if let g = show.metadata?.genres, !g.isEmpty { GenreChips(genres: g) }

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        if show.seasons.count > 1 {
                            Menu {
                                ForEach(show.seasons, id: \.self) { s in Button("シーズン \(s)") { season = s } }
                            } label: {
                                HStack(spacing: 4) {
                                    Text("シーズン \(currentSeason)").font(.title3.weight(.bold))
                                    Image(systemName: "chevron.down").font(.caption.weight(.bold))
                                }
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text("エピソード").font(.title3.weight(.bold))
                        }
                        Spacer()
                        let allWatched = episodes.allSatisfy { library.isWatched($0.id) }
                        Button(allWatched ? "すべて未視聴に" : "すべて視聴済みに") {
                            library.setWatched(episodes.map(\.id), !allWatched)
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal)

                    LazyVStack(spacing: 14) {
                        ForEach(episodes) { ep in EpisodeRow(item: ep).padding(.horizontal) }
                    }
                }

                if let m = show.metadata { CreditsSection(meta: m) }
            }
            .padding(.bottom, 40)
        }
        .background(Theme.background)
        .ignoresSafeArea(edges: .top)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showMatch = true } label: { Image(systemName: "wand.and.stars") }
            }
        }
        .sheet(isPresented: $showMatch) {
            if let first = show.episodes.first { MatchSheet(item: first, initialAsShow: true).sheetSize(width: 560, height: 600) }
        }
    }

    private func nextLabel(_ e: MediaItem) -> String {
        let code = e.episodeCode ?? ""
        if let p = library.progress(for: e.id), p.isResumable { return "\(code) を続きから" }
        return "\(code) を再生"
    }
}

struct EpisodeRow: View {
    let item: MediaItem
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerModel.self) private var player

    var body: some View {
        Button { player.play(item) } label: {
            HStack(alignment: .top, spacing: 12) {
                LandscapeArt(item: item).frame(width: Platform.isMac ? 200 : 150)
                    .overlay { Image(systemName: "play.fill").font(.title3).foregroundStyle(.white.opacity(0.85)).shadow(radius: 4) }
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(item.episode.map { "\($0). " } ?? "")\(item.title)").font(.subheadline.weight(.semibold)).lineLimit(2)
                    HStack(spacing: 6) {
                        if let d = item.duration { Text(Fmt.runtime(d)) }
                        FormatBadges(format: item.format, compact: true)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if let o = item.metadata?.overview {
                        Text(o).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            ItemMenu(item: item)
            NavigationLink(value: ItemRoute(id: item.id)) { Label("詳細とファイル情報", systemImage: "info.circle") }
        }
    }
}

// MARK: - メタデータ修正

struct MatchSheet: View {
    let item: MediaItem
    var initialAsShow = false
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var asShow = false
    @State private var results: [TMDBClient.SearchResult] = []
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if library.tmdb == nil {
                    ContentUnavailableView("TMDB の API キーが未設定です", systemImage: "key",
                                           description: Text("設定 › 作品情報 で The Movie Database の API キーを入力すると、ポスター・あらすじ・出演者を取得できます。"))
                } else {
                    Section {
                        Picker("種類", selection: $asShow) {
                            Text("映画").tag(false)
                            Text("TV 番組").tag(true)
                        }
                        .pickerStyle(.segmented)
                        HStack {
                            TextField("作品名で検索", text: $query).submitLabel(.search).onSubmit(search)
                            if searching { ProgressView() }
                        }
                    }
                    if let error { Text(error).foregroundStyle(.orange) }
                    Section {
                        ForEach(results) { r in
                            Button { apply(r) } label: {
                                HStack(spacing: 12) {
                                    ArtImage(sources: [.tmdb(r.poster_path, size: "w154")], maxPixel: 200) { GradientPlaceholder() }
                                        .frame(width: 46, height: 69).clipShape(RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(r.displayTitle).font(.subheadline.weight(.semibold))
                                        Text([r.year.map(String.init), r.original_title ?? r.original_name].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary)
                                        if let o = r.overview, !o.isEmpty { Text(o).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("作品情報を修正")
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } } }
            .onAppear {
                asShow = initialAsShow || item.kind == .episode
                query = asShow ? (item.showTitle ?? item.parsedTitle) : item.parsedTitle
                search()
            }
            .onChange(of: asShow) { search() }
        }
    }

    private func search() {
        guard let client = library.tmdb, !query.isEmpty else { return }
        searching = true
        error = nil
        Task {
            do {
                results = asShow ? try await client.searchTV(query) : try await client.searchMovie(query, year: nil)
            } catch let e {
                error = e.localizedDescription
            }
            searching = false
        }
    }

    private func apply(_ r: TMDBClient.SearchResult) {
        Task {
            do {
                try await library.applyMatch(r, asShow: asShow, to: item)
                dismiss()
            } catch let e {
                error = e.localizedDescription
            }
        }
    }
}
