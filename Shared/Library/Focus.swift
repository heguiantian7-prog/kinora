import Foundation

/// Roon の「Focus」にあたる絞り込み。ジャンル・年代・画質・HDR・コーデック・視聴状況・場所を掛け合わせる。
struct FocusFilter: Equatable {
    enum Place: String, CaseIterable { case any, local, network
        var label: String { switch self { case .any: L("すべて"); case .local: Platform.deviceName; case .network: L("ネットワーク") } }
    }

    var genres: Set<String> = []
    var decades: Set<Int> = []
    var tiers: Set<QualityTier> = []
    var hdrOnly = false
    var codecs: Set<String> = []
    var unwatchedOnly = false
    var place: Place = .any

    var activeCount: Int {
        genres.count + decades.count + tiers.count + codecs.count + (hdrOnly ? 1 : 0) + (unwatchedOnly ? 1 : 0) + (place == .any ? 0 : 1)
    }
    var isActive: Bool { activeCount > 0 }

    func matches(_ item: MediaItem, watched: Bool) -> Bool {
        matches(genres: item.metadata?.genres ?? [], year: item.displayYear, formats: [item.format].compactMap { $0 },
                unwatched: !watched, isLocal: item.source.isLocal)
    }

    func matches(_ show: Show, watched: (String) -> Bool) -> Bool {
        matches(genres: show.metadata?.genres ?? [], year: show.year, formats: show.episodes.compactMap(\.format),
                unwatched: show.episodes.contains { !watched($0.id) }, isLocal: show.episodes.contains { $0.source.isLocal })
    }

    private func matches(genres g: [String], year: Int?, formats: [VideoFormat], unwatched: Bool, isLocal: Bool) -> Bool {
        if !genres.isEmpty && genres.isDisjoint(with: g) { return false }
        if !decades.isEmpty { guard let year, decades.contains(year / 10 * 10) else { return false } }
        if !tiers.isEmpty && !formats.contains(where: { tiers.contains($0.tier) }) { return false }
        if hdrOnly && !formats.contains(where: { $0.hdr != nil }) { return false }
        if !codecs.isEmpty && !formats.contains(where: { $0.videoCodec.map(codecs.contains) == true }) { return false }
        if unwatchedOnly && !unwatched { return false }
        switch place {
        case .any: break
        case .local: if !isLocal { return false }
        case .network: if isLocal { return false }
        }
        return true
    }
}

extension QualityTier: CaseIterable {
    static var allCases: [QualityTier] { [.uhd, .fullHD, .hd, .sd] }
    var label: String {
        switch self {
        case .uhd: "4K UHD"
        case .fullHD: "1080p"
        case .hd: "720p"
        case .sd: "SD"
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case title, added, year, rating, duration
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: L("タイトル")
        case .added: L("追加日")
        case .year: L("公開年")
        case .rating: L("評価")
        case .duration: L("長さ")
        }
    }

    func sort(_ items: [MediaItem]) -> [MediaItem] {
        switch self {
        case .title: items
        case .added: items.sorted { $0.addedAt > $1.addedAt }
        case .year: items.sorted { ($0.displayYear ?? 0) > ($1.displayYear ?? 0) }
        case .rating: items.sorted { ($0.metadata?.rating ?? 0) > ($1.metadata?.rating ?? 0) }
        case .duration: items.sorted { ($0.duration ?? 0) > ($1.duration ?? 0) }
        }
    }

    func sort(_ shows: [Show]) -> [Show] {
        switch self {
        case .title: shows
        case .added: shows.sorted { $0.addedAt > $1.addedAt }
        case .year: shows.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        case .rating: shows.sorted { ($0.metadata?.rating ?? 0) > ($1.metadata?.rating ?? 0) }
        case .duration: shows.sorted { $0.episodes.count > $1.episodes.count }
        }
    }
}
