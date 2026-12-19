import SwiftUI

struct HomeView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerModel.self) private var player
    @State private var importing = false
    @State private var heroIndex = 0

    var body: some View {
        Group {
            if library.items.isEmpty && !library.isScanning {
                EmptyLibraryView()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        if !featured.isEmpty { hero }
                        continueWatching
                        posterRow("最近追加", items: library.recentlyAdded.filter { $0.kind != .episode }, shows: recentShows)
                        if !library.genres.isEmpty { genreChips }
                        if !library.movies.isEmpty {
                            posterRow("映画", subtitle: "\(library.movies.count) 本", items: Array(library.movies.prefix(20)), shows: [])
                        }
                        if !library.shows.isEmpty {
                            posterRow("TV 番組", subtitle: "\(library.shows.count) 番組", items: [], shows: Array(library.shows.prefix(20)))
                        }
                        if !uhd.isEmpty { posterRow("4K・HDR", subtitle: "最高画質で観る", items: uhd, shows: []) }
                        if !people.isEmpty { peopleRow }
                        if !library.videos.isEmpty { videoRow }
                    }
                    .padding(.bottom, 40)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .ignoresSafeArea(edges: featured.isEmpty ? [] : .top)
            }
        }
        .background(Theme.background)
        .navigationTitle(featured.isEmpty ? "ホーム" : "")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { importing = true } label: { Image(systemName: "plus") }
                Button { Task { await library.rescan() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(library.isScanning)
            }
        }
        .videoImporter(isPresented: $importing)
        .refreshable { await library.rescan() }
    }

    // MARK: ヒーロー

    private struct Featured: Identifiable {
        var id: String
        var title: String
        var tagline: String?
        var backdrop: String?
        var logoYear: String
        var format: VideoFormat?
        var item: MediaItem
        var showID: String?
    }

    private var featured: [Featured] {
        var result: [Featured] = []
        for item in library.continueWatching.prefix(2) {
            let show = library.show(for: item)
            result.append(Featured(
                id: "cw-" + item.id, title: show?.title ?? item.title,
                tagline: show != nil ? "\(item.episodeCode ?? "") \(item.title)" : item.metadata?.tagline,
                backdrop: item.metadata?.backdropPath ?? show?.metadata?.backdropPath ?? item.metadata?.stillPath,
                logoYear: "続きを観る", format: item.format, item: item,
                showID: show?.id))
        }
        let pool = library.movies.filter { $0.metadata?.backdropPath != nil && !library.isWatched($0.id) }
        for m in pool.shuffledStable().prefix(5 - result.count) where !result.contains(where: { $0.item.id == m.id }) {
            result.append(Featured(id: m.id, title: m.title, tagline: m.metadata?.tagline ?? m.metadata?.overview,
                                   backdrop: m.metadata?.backdropPath,
                                   logoYear: [m.displayYear.map(String.init), m.metadata?.genres.prefix(2).joined(separator: "・")].compactMap { $0 }.joined(separator: " · "),
                                   format: m.format, item: m))
        }
        if result.isEmpty, let m = library.recentlyAdded.first {
            result.append(Featured(id: m.id, title: library.show(for: m)?.title ?? m.title, tagline: nil, backdrop: nil,
                                   logoYear: "最近追加", format: m.format, item: m))
        }
        return result
    }

    private var hero: some View {
        let list = featured
        #if os(macOS)
        // Mac: 一枚ずつ切り替えるヒーロー（矢印・ページ点・自動送り）
        let i = list.isEmpty ? 0 : heroIndex % list.count
        return ZStack {
            heroCard(list[i]).id(list[i].id).transition(.opacity)
        }
        .frame(height: Metrics.heroHeight)
        .overlay(alignment: .bottomTrailing) {
            if list.count > 1 {
                HStack(spacing: 10) {
                    Button { withAnimation(.easeInOut(duration: 0.5)) { heroIndex = (i + list.count - 1) % list.count } } label: { Image(systemName: "chevron.left") }
                    HStack(spacing: 6) {
                        ForEach(list.indices, id: \.self) { n in
                            Circle().fill(n == i ? Color.white : Color.white.opacity(0.3)).frame(width: 6, height: 6)
                        }
                    }
                    Button { withAnimation(.easeInOut(duration: 0.5)) { heroIndex = (i + 1) % list.count } } label: { Image(systemName: "chevron.right") }
                }
                .buttonStyle(.glass).buttonBorderShape(.circle)
                .padding(.trailing, Metrics.hPadding).padding(.bottom, 52)
            }
        }
        .task(id: list.count) {
            while !Task.isCancelled, list.count > 1 {
                try? await Task.sleep(for: .seconds(9))
                withAnimation(.easeInOut(duration: 0.8)) { heroIndex += 1 }
            }
        }
        #else
        return TabView(selection: $heroIndex) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, f in
                heroCard(f).tag(i)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: list.count > 1 ? .always : .never))
        .frame(height: Metrics.heroHeight)
        #endif
    }

    private func heroCard(_ f: Featured) -> some View {
        ZStack(alignment: .bottomLeading) {
            ArtImage(sources: [.tmdb(f.backdrop, size: "w1280"), .thumbnail(f.item)], maxPixel: 1400) {
                GradientPlaceholder(icon: "film")
            }
            .frame(height: Metrics.heroHeight)
            .clipped()
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.25),
                                       .init(color: Theme.background.opacity(0.6), location: 0.6), .init(color: Theme.background, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text(f.logoYear.uppercased()).font(.caption.weight(.heavy)).tracking(1.2).foregroundStyle(Theme.accent)
                Text(f.title).font(.system(size: Platform.isMac ? 48 : 34, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.7)
                if let t = f.tagline {
                    Text(t).font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                }
                FormatBadges(format: f.format)
                HStack(spacing: 12) {
                    Button { player.play(f.item) } label: {
                        Label(resumeLabel(f.item), systemImage: "play.fill").font(.headline).padding(.horizontal, 6)
                    }
                    .buttonStyle(.glassProminent)
                    Group {
                        if let showID = f.showID {
                            NavigationLink(value: ShowRoute(id: showID)) { Label("詳細", systemImage: "info.circle").font(.headline) }
                        } else {
                            NavigationLink(value: ItemRoute(id: f.item.id)) { Label("詳細", systemImage: "info.circle").font(.headline) }
                        }
                    }
                    .buttonStyle(.glass)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: Platform.isMac ? 640 : nil, alignment: .leading)
            .padding(.horizontal, Platform.isMac ? Metrics.hPadding + 8 : 20)
            .padding(.bottom, 44)
        }
    }

    private func resumeLabel(_ item: MediaItem) -> String {
        guard let p = library.progress(for: item.id), p.isResumable else { return "再生" }
        return "続きから · 残り\(Fmt.runtime(p.duration - p.position))"
    }

    // MARK: 続きを観る

    @ViewBuilder private var continueWatching: some View {
        let list = library.continueWatching
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "続きを観る")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(list) { item in
                            Button { player.play(item) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    LandscapeArt(item: item, preferBackdrop: true)
                                        .overlay { Image(systemName: "play.circle.fill").font(.system(size: 36)).foregroundStyle(.white.opacity(0.9)).shadow(radius: 6) }
                                    Text(library.show(for: item)?.title ?? item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(cwSubtitle(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(width: Metrics.landscape + 30)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { ItemMenu(item: item) }
                        }
                    }
                    .padding(.horizontal, Metrics.hPadding)
                }
            }
        }
    }

    private func cwSubtitle(_ item: MediaItem) -> String {
        var parts: [String] = []
        if item.kind == .episode { parts.append(item.episodeLabel) }
        if let p = library.progress(for: item.id), p.isResumable { parts.append("残り\(Fmt.runtime(p.duration - p.position))") }
        else if item.kind == .episode { parts.append("次のエピソード") }
        return parts.joined(separator: " · ")
    }

    // MARK: 行

    private var recentShows: [Show] {
        let recentKeys = library.recentlyAdded.compactMap(\.showKey)
        var seen = Set<String>()
        return recentKeys.compactMap { k in seen.insert(k).inserted ? library.show(id: k) : nil }
    }

    private var uhd: [MediaItem] {
        library.movies.filter { $0.format?.tier == .uhd || $0.format?.hdr != nil }
    }

    private func posterRow(_ title: String, subtitle: String? = nil, items: [MediaItem], shows: [Show]) -> some View {
        Group {
            if !items.isEmpty || !shows.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: title, subtitle: subtitle)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(shows) { s in
                                NavigationLink(value: ShowRoute(id: s.id)) { posterCell(nil, s, s.title, s.year.map(String.init) ?? "\(s.episodes.count) 話") }
                                    .buttonStyle(.plain)
                            }
                            ForEach(items) { m in
                                NavigationLink(value: ItemRoute(id: m.id)) { posterCell(m, nil, m.title, m.displayYear.map(String.init) ?? m.format?.resolutionLabel ?? "") }
                                    .buttonStyle(.plain)
                                    .contextMenu { ItemMenu(item: m) }
                            }
                        }
                        .padding(.horizontal, Metrics.hPadding)
                    }
                }
            }
        }
    }

    private func posterCell(_ item: MediaItem?, _ show: Show?, _ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            PosterView(item: item, show: show, width: Metrics.poster + 16)
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
            Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: Metrics.poster + 16)
    }

    private var genreChips: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "ジャンル")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(library.genres) { g in
                        NavigationLink(value: GenreRoute(name: g.name)) {
                            HStack(spacing: 6) {
                                Text(g.name).font(.subheadline.weight(.semibold))
                                Text("\(g.count)").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                }
                .padding(.horizontal, Metrics.hPadding)
            }
        }
    }

    // MARK: 人物

    private struct PersonCount: Identifiable {
        var id: Int
        var name: String
        var profile: String?
        var count: Int
        var role: String
    }

    private var people: [PersonCount] {
        var map: [Int: PersonCount] = [:]
        let metas = library.movies.compactMap(\.metadata) + library.shows.compactMap(\.metadata)
        for m in metas {
            for c in m.cast.prefix(8) {
                map[c.id, default: PersonCount(id: c.id, name: c.name, profile: c.profilePath, count: 0, role: "出演")].count += 1
            }
            for d in m.directors {
                map[d.id, default: PersonCount(id: d.id, name: d.name, profile: d.profilePath, count: 0, role: "監督")].count += 1
            }
        }
        let list = map.values.filter { $0.profile != nil }.sorted { ($0.count, $0.name) > ($1.count, $1.name) }
        return Array(list.prefix(16))
    }

    private var peopleRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "監督・出演者", subtitle: "ライブラリによく登場する人物")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(people) { p in
                        NavigationLink(value: PersonRoute(id: p.id, name: p.name, profilePath: p.profile)) {
                            VStack(spacing: 6) {
                                ArtImage(sources: [.tmdb(p.profile, size: "w185")], maxPixel: 240) { GradientPlaceholder(icon: "person.fill") }
                                    .frame(width: 84, height: 84).clipShape(Circle())
                                    .overlay(Circle().strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
                                Text(p.name).font(.caption.weight(.semibold)).lineLimit(1)
                                Text("\(p.role) · \(p.count) 作品").font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(width: 92)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Metrics.hPadding)
            }
        }
    }

    private var videoRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "ビデオ", subtitle: "\(library.videos.count) 本")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(library.videos.prefix(30)) { v in
                        NavigationLink(value: ItemRoute(id: v.id)) {
                            VStack(alignment: .leading, spacing: 5) {
                                LandscapeArt(item: v)
                                    .overlay(alignment: .bottomTrailing) {
                                        if let d = v.duration {
                                            Text(Fmt.time(d)).font(.caption2.weight(.bold)).monospacedDigit()
                                                .padding(.horizontal, 5).padding(.vertical, 2)
                                                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4)).padding(6)
                                        }
                                    }
                                Text(v.title).font(.caption.weight(.semibold)).lineLimit(2)
                            }
                            .frame(width: Metrics.landscape - 20)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { ItemMenu(item: v) }
                    }
                }
                .padding(.horizontal, Metrics.hPadding)
            }
        }
    }
}

/// 長押しメニュー
struct ItemMenu: View {
    let item: MediaItem
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerModel.self) private var player

    var body: some View {
        Button { player.play(item) } label: { Label("再生", systemImage: "play.fill") }
        if library.progress(for: item.id)?.isResumable == true {
            Button { player.play(item, from: 0) } label: { Label("最初から再生", systemImage: "backward.end.fill") }
        }
        if library.isWatched(item.id) {
            Button { library.setWatched([item.id], false) } label: { Label("未視聴にする", systemImage: "eye.slash") }
        } else {
            Button { library.setWatched([item.id], true) } label: { Label("視聴済みにする", systemImage: "checkmark.circle") }
        }
    }
}

extension Array where Element == MediaItem {
    /// 日替わりで並びが変わるシャッフル（再描画のたびに変わらないように）
    func shuffledStable() -> [MediaItem] {
        let day = Int(Date().timeIntervalSince1970 / 86400)
        return sorted { ($0.id.hashValueStable &+ day) % 9973 < ($1.id.hashValueStable &+ day) % 9973 }
    }
}

extension String {
    var hashValueStable: Int {
        var h = 5381
        for b in utf8 { h = (h &* 33) &+ Int(b) }
        return abs(h % 1_000_003)
    }
}
