import SwiftUI

enum LibrarySection: String, CaseIterable, Identifiable {
    case movies, shows, videos
    var id: String { rawValue }
    var label: String {
        switch self {
        case .movies: "映画"
        case .shows: "TV 番組"
        case .videos: "ビデオ"
        }
    }
}

struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    /// Mac のサイドバーから開いたときは種類を固定し、切り替えを出さない
    var fixedSection: LibrarySection? = nil
    @AppStorage("librarySection") private var storedSection: LibrarySection = .movies
    private var section: LibrarySection { fixedSection ?? storedSection }
    @AppStorage("librarySort") private var sort: LibrarySort = .title
    @State private var focus = FocusFilter()
    @State private var showFocus = false

    private let columns = [GridItem(.adaptive(minimum: Metrics.posterGridMin, maximum: Metrics.posterGridMax), spacing: 12, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if fixedSection == nil {
                    Picker("種類", selection: $storedSection) {
                        ForEach(LibrarySection.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, Metrics.hPadding)
                }

                if focus.isActive { FocusBar(focus: $focus).padding(.horizontal) }

                Text(countText).font(.caption).foregroundStyle(.secondary).padding(.horizontal, Metrics.hPadding)

                switch section {
                case .movies: movieGrid
                case .shows: showGrid
                case .videos: videoList
                }
            }
            .padding(.vertical, 8)
            .padding(.bottom, 30)
        }
        .background(Theme.background)
        .navigationTitle(fixedSection?.label ?? "ライブラリ")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Picker("並べ替え", selection: $sort) {
                        ForEach(LibrarySort.allCases) { Text($0.label).tag($0) }
                    }
                } label: { Image(systemName: "arrow.up.arrow.down") }
                Button { showFocus = true } label: {
                    Image(systemName: focus.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .badge(focus.activeCount)
            }
        }
        .sheet(isPresented: $showFocus) {
            FocusSheet(focus: $focus, section: section).presentationDetents([.medium, .large]).sheetSize(width: 520, height: 600)
        }
        .overlay {
            if library.items.isEmpty && !library.isScanning { EmptyLibraryView() }
        }
    }

    private var movies: [MediaItem] {
        sort.sort(library.movies.filter { focus.matches($0, watched: library.isWatched($0.id)) })
    }
    private var shows: [Show] {
        sort.sort(library.shows.filter { focus.matches($0, watched: library.isWatched) })
    }
    private var videos: [MediaItem] {
        sort.sort(library.videos.filter { focus.matches($0, watched: library.isWatched($0.id)) })
    }

    private var countText: String {
        switch section {
        case .movies: "\(movies.count) 本の映画"
        case .shows: "\(shows.count) 番組 · \(shows.reduce(0) { $0 + $1.episodes.count }) エピソード"
        case .videos: "\(videos.count) 本のビデオ"
        }
    }

    private var movieGrid: some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(movies) { m in
                NavigationLink(value: ItemRoute(id: m.id)) {
                    VStack(alignment: .leading, spacing: 4) {
                        PosterView(item: m)
                        Text(m.title).font(.caption.weight(.semibold)).lineLimit(1)
                        HStack(spacing: 4) {
                            if let y = m.displayYear { Text(String(y)) }
                            if let r = m.format?.resolutionLabel { Text(r).foregroundStyle(m.format?.tier == .uhd ? Theme.gold : .secondary) }
                        }
                        .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .contextMenu { ItemMenu(item: m) }
            }
        }
        .padding(.horizontal, Metrics.hPadding)
    }

    private var showGrid: some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(shows) { s in
                NavigationLink(value: ShowRoute(id: s.id)) {
                    VStack(alignment: .leading, spacing: 4) {
                        PosterView(item: nil, show: s)
                        Text(s.title).font(.caption.weight(.semibold)).lineLimit(1)
                        Text("\(s.seasons.count > 1 ? "\(s.seasons.count) シーズン · " : "")\(s.episodes.count) 話")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Metrics.hPadding)
    }

    private var videoList: some View {
        LazyVStack(spacing: 12) {
            ForEach(videos) { v in
                NavigationLink(value: ItemRoute(id: v.id)) {
                    HStack(spacing: 12) {
                        LandscapeArt(item: v).frame(width: Platform.isMac ? 200 : 150)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(v.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                            HStack(spacing: 6) {
                                if let d = v.duration { Text(Fmt.time(d)).monospacedDigit() }
                                if !v.folder.isEmpty { Text(v.folder).lineLimit(1) }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                            FormatBadges(format: v.format, compact: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { ItemMenu(item: v) }
            }
        }
        .padding(.horizontal, Metrics.hPadding)
    }
}

// MARK: - Focus

/// 有効な絞り込みをチップで並べる（タップで外せる）
struct FocusBar: View {
    @Binding var focus: FocusFilter

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "scope").foregroundStyle(Theme.accent)
                ForEach(Array(focus.genres).sorted(), id: \.self) { g in chip(g) { focus.genres.remove(g) } }
                ForEach(Array(focus.decades).sorted(), id: \.self) { d in chip("\(d)年代") { focus.decades.remove(d) } }
                ForEach(Array(focus.tiers).sorted(by: >), id: \.self) { t in chip(t.label) { focus.tiers.remove(t) } }
                if focus.hdrOnly { chip("HDR") { focus.hdrOnly = false } }
                ForEach(Array(focus.codecs).sorted(), id: \.self) { c in chip(c) { focus.codecs.remove(c) } }
                if focus.unwatchedOnly { chip("未視聴") { focus.unwatchedOnly = false } }
                if focus.place != .any { chip(focus.place.label) { focus.place = .any } }
                Button("クリア") { focus = FocusFilter() }.font(.caption.weight(.semibold))
            }
        }
    }

    private func chip(_ text: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 4) {
                Text(text)
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.accent.opacity(0.2), in: Capsule())
            .foregroundStyle(Theme.accent)
        }
        .buttonStyle(.plain)
    }
}

struct FocusSheet: View {
    @Binding var focus: FocusFilter
    let section: LibrarySection
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    private var formats: [VideoFormat] {
        switch section {
        case .movies: library.movies.compactMap(\.format)
        case .shows: library.shows.flatMap { $0.episodes.compactMap(\.format) }
        case .videos: library.videos.compactMap(\.format)
        }
    }

    private var years: [Int] {
        switch section {
        case .movies: library.movies.compactMap(\.displayYear)
        case .shows: library.shows.compactMap(\.year)
        case .videos: library.videos.compactMap(\.displayYear)
        }
    }

    private var genreCounts: [(String, Int)] {
        let metas: [Metadata] = switch section {
        case .movies: library.movies.compactMap(\.metadata)
        case .shows: library.shows.compactMap(\.metadata)
        case .videos: library.videos.compactMap(\.metadata)
        }
        var c: [String: Int] = [:]
        for m in metas { for g in m.genres { c[g, default: 0] += 1 } }
        return c.sorted { $0.value > $1.value }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    group("視聴状況・場所") {
                        Toggle("未視聴のみ", isOn: $focus.unwatchedOnly)
                        Picker("場所", selection: $focus.place) {
                            ForEach(FocusFilter.Place.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if !genreCounts.isEmpty {
                        group("ジャンル") {
                            FlowLayout(spacing: 8) {
                                ForEach(genreCounts, id: \.0) { g, n in
                                    toggleChip(g, count: n, on: focus.genres.contains(g)) { focus.genres.formSymmetricDifference([g]) }
                                }
                            }
                        }
                    }
                    let decades = Dictionary(grouping: years, by: { $0 / 10 * 10 }).mapValues(\.count).sorted { $0.key > $1.key }
                    if !decades.isEmpty {
                        group("年代") {
                            FlowLayout(spacing: 8) {
                                ForEach(decades, id: \.key) { d, n in
                                    toggleChip("\(d)年代", count: n, on: focus.decades.contains(d)) { focus.decades.formSymmetricDifference([d]) }
                                }
                            }
                        }
                    }
                    group("画質") {
                        FlowLayout(spacing: 8) {
                            ForEach(QualityTier.allCases, id: \.self) { t in
                                let n = formats.filter { $0.tier == t && $0.width != nil }.count
                                if n > 0 { toggleChip(t.label, count: n, on: focus.tiers.contains(t)) { focus.tiers.formSymmetricDifference([t]) } }
                            }
                            let hdr = formats.filter { $0.hdr != nil }.count
                            if hdr > 0 { toggleChip("HDR / Dolby Vision", count: hdr, on: focus.hdrOnly) { focus.hdrOnly.toggle() } }
                        }
                    }
                    let codecs = Dictionary(grouping: formats.compactMap(\.videoCodec), by: { $0 }).mapValues(\.count).sorted { $0.value > $1.value }
                    if !codecs.isEmpty {
                        group("映像コーデック") {
                            FlowLayout(spacing: 8) {
                                ForEach(codecs, id: \.key) { c, n in
                                    toggleChip(c, count: n, on: focus.codecs.contains(c)) { focus.codecs.formSymmetricDifference([c]) }
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Focus")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("リセット") { focus = FocusFilter() }.disabled(!focus.isActive) }
                ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() }.fontWeight(.semibold) }
            }
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
    }

    private func toggleChip(_ text: String, count: Int, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(text)
                Text("\(count)").foregroundStyle(on ? .white.opacity(0.8) : .secondary)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(on ? Theme.accent : Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// 折り返し配置
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing
            maxX = max(maxX, x - spacing)
            rowH = max(rowH, s.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}

// MARK: - ジャンル

struct GenreView: View {
    let genre: String
    @Environment(LibraryStore.self) private var library
    private let columns = [GridItem(.adaptive(minimum: Metrics.posterGridMin, maximum: Metrics.posterGridMax), spacing: 12, alignment: .top)]

    var body: some View {
        let (movies, shows) = library.items(inGenre: genre)
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(shows) { s in
                    NavigationLink(value: ShowRoute(id: s.id)) { cell(PosterView(item: nil, show: s), s.title, "TV 番組") }.buttonStyle(.plain)
                }
                ForEach(movies) { m in
                    NavigationLink(value: ItemRoute(id: m.id)) { cell(PosterView(item: m), m.title, m.displayYear.map(String.init) ?? "") }
                        .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .background(Theme.background)
        .navigationTitle(genre)
    }

    private func cell(_ poster: PosterView, _ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            poster
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
            Text(sub).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 人物

struct PersonView: View {
    let route: PersonRoute
    @Environment(LibraryStore.self) private var library
    private let columns = [GridItem(.adaptive(minimum: Metrics.posterGridMin, maximum: Metrics.posterGridMax), spacing: 12, alignment: .top)]

    var body: some View {
        let credits = library.credits(personID: route.id)
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    ArtImage(sources: [.tmdb(route.profilePath, size: "h632")], maxPixel: 500) { GradientPlaceholder(icon: "person.fill") }
                        .frame(width: 140, height: 140).clipShape(Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                    Text(route.name).font(.title2.weight(.bold))
                    Text("ライブラリ内 \(credits.count) 作品").font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.top, 10)

                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(credits, id: \.work.id) { c in
                        WorkLink(work: c.work) {
                            VStack(alignment: .leading, spacing: 4) {
                                switch c.work {
                                case .movie(let m): PosterView(item: m)
                                case .show(let s): PosterView(item: nil, show: s)
                                }
                                Text(title(c.work)).font(.caption.weight(.semibold)).lineLimit(1)
                                Text(c.role).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Metrics.hPadding)
            }
            .padding(.bottom, 30)
        }
        .background(Theme.background)
        .navigationTitle(route.name)
        .inlineNavigationTitle()
    }

    private func title(_ w: CreditWork) -> String {
        switch w {
        case .movie(let m): m.title
        case .show(let s): s.title
        }
    }
}
