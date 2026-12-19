import AVKit
import SwiftUI

enum Theme {
    static let accent = Color(red: 1.0, green: 0.45, blue: 0.38)
    static let gold = Color(red: 0.96, green: 0.78, blue: 0.38)
    static let background = Color(red: 0.04, green: 0.04, blue: 0.06)
    static let card = Color(white: 0.11)
}

extension PathQuality {
    var color: Color {
        switch self {
        case .faithful: Color(red: 0.70, green: 0.56, blue: 1.0)
        case .enhanced: Color(red: 0.35, green: 0.62, blue: 1.0)
        case .highQuality: Color(red: 0.30, green: 0.82, blue: 0.62)
        case .degraded: Color(red: 1.0, green: 0.68, blue: 0.25)
        }
    }
}

// MARK: - 画像

enum ArtSource: Hashable {
    case tmdb(String?, size: String)
    case thumbnail(MediaItem)

    var key: String {
        switch self {
        case .tmdb(let p, let s): "tmdb:\(p ?? "-"):\(s)"
        case .thumbnail(let i): "thumb:\(i.id)"
        }
    }
}

/// 候補を順に試して最初に取れた画像を表示する
struct ArtImage<Placeholder: View>: View {
    let sources: [ArtSource]
    var maxPixel = 600
    @ViewBuilder var placeholder: () -> Placeholder

    @Environment(SourcesStore.self) private var store
    @State private var image: PlatformImage?

    var body: some View {
        // 画像の縦横比がレイアウトを押し広げないよう、枠は呼び出し側の frame に従わせる
        Color.clear
            .overlay {
                if let image {
                    Image(platformImage: image).resizable().scaledToFill().transition(.opacity)
                } else {
                    placeholder()
                }
            }
            .clipped()
        .task(id: sources.map(\.key).joined(separator: "|")) {
            for s in sources {
                if let img = await load(s) {
                    withAnimation(.easeOut(duration: 0.2)) { image = img }
                    return
                }
            }
        }
    }

    private func load(_ s: ArtSource) async -> PlatformImage? {
        switch s {
        case .tmdb(let path, let size):
            guard let url = TMDBClient.imageURL(path, size: size) else { return nil }
            return await ImageCache.shared.image(url: url, maxPixel: maxPixel)
        case .thumbnail(let item):
            return await ImageCache.shared.thumbnail(for: item, media: store.resolve(item))
        }
    }
}

struct GradientPlaceholder: View {
    var title: String?
    var icon = "film"

    var body: some View {
        LinearGradient(colors: [Color(white: 0.2), Color(white: 0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: icon).font(.system(size: 22, weight: .light)).foregroundStyle(.white.opacity(0.3))
                    if let title {
                        Text(title).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
                            .foregroundStyle(.white.opacity(0.6)).lineLimit(3).padding(.horizontal, 8)
                    }
                }
            }
    }
}

// MARK: - ポスター（2:3）

struct PosterView: View {
    let item: MediaItem?
    var show: Show?
    var width: CGFloat? = nil

    @Environment(LibraryStore.self) private var library

    private var meta: Metadata? { show?.metadata ?? item?.metadata }
    private var title: String { show?.title ?? item?.title ?? "" }
    private var fallbackItem: MediaItem? { item ?? show?.episodes.first }

    private var isOffline: Bool {
        if let item { return library.isOffline(item) }
        if let show { return library.isOffline(show) }
        return false
    }

    var body: some View {
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                ArtImage(sources: sources, maxPixel: 500) { GradientPlaceholder(title: title) }
                    .opacity(isOffline ? 0.45 : 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
            }
            .overlay(alignment: .topLeading) {
                if isOffline { OfflineBadge().padding(6) }
            }
            .overlay(alignment: .topTrailing) { watchedMark.padding(6) }
            .overlay(alignment: .bottom) {
                if let item, let p = library.progress(for: item.id), p.isResumable {
                    ProgressBar(fraction: p.fraction).padding(6)
                }
            }
            .frame(width: width)
    }

    private var sources: [ArtSource] {
        var s: [ArtSource] = [.tmdb(meta?.posterPath, size: "w342")]
        if let fallbackItem { s.append(.thumbnail(fallbackItem)) }
        return s
    }

    @ViewBuilder private var watchedMark: some View {
        if let item, library.isWatched(item.id) {
            Image(systemName: "checkmark.circle.fill").font(.callout).foregroundStyle(.white, Theme.accent)
                .shadow(radius: 3)
        } else if let show {
            let left = show.episodes.filter { !library.isWatched($0.id) }.count
            if left > 0 && left < show.episodes.count || show.episodes.count > 1 && left == show.episodes.count {
                Text("\(left)").font(.caption2.weight(.bold)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.accent, in: Capsule())
            } else if left == 0 {
                Image(systemName: "checkmark.circle.fill").font(.callout).foregroundStyle(.white, Theme.accent)
            }
        }
    }
}

// MARK: - 横長カード（16:9）

struct LandscapeArt: View {
    let item: MediaItem
    var preferBackdrop = false
    var showProgress = true

    @Environment(LibraryStore.self) private var library

    private var isOffline: Bool { library.isOffline(item) }

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                ArtImage(sources: sources, maxPixel: 800) { GradientPlaceholder(icon: "play.rectangle") }
                    .opacity(isOffline ? 0.45 : 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
            }
            .overlay(alignment: .topLeading) {
                if isOffline { OfflineBadge().padding(6) }
            }
            .overlay(alignment: .bottom) {
                if showProgress, let p = library.progress(for: item.id), p.isResumable {
                    ProgressBar(fraction: p.fraction).padding(8)
                }
            }
            .overlay(alignment: .topTrailing) {
                if library.isWatched(item.id) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Theme.accent).padding(6).shadow(radius: 3)
                }
            }
    }

    private var sources: [ArtSource] {
        var s: [ArtSource] = []
        if let still = item.metadata?.stillPath { s.append(.tmdb(still, size: "w780")) }
        if preferBackdrop {
            let backdrop = item.metadata?.backdropPath ?? library.show(for: item)?.metadata?.backdropPath
            if let backdrop { s.append(.tmdb(backdrop, size: "w780")) }
        }
        s.append(.thumbnail(item))
        if !preferBackdrop, let b = item.metadata?.backdropPath ?? library.show(for: item)?.metadata?.backdropPath {
            s.append(.tmdb(b, size: "w780"))
        }
        return s
    }
}

struct OfflineBadge: View {
    var body: some View {
        Label("オフライン", systemImage: "externaldrive.badge.xmark")
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .foregroundStyle(.white)
            .background(.black.opacity(0.75), in: Capsule())
    }
}

struct ProgressBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { g in
            Capsule().fill(.white.opacity(0.25))
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.accent).frame(width: g.size.width * fraction)
                }
        }
        .frame(height: 3.5)
    }
}

// MARK: - 画質バッジ

struct FormatBadges: View {
    let format: VideoFormat?
    var compact = false

    var body: some View {
        if let format, !format.structuredBadges.isEmpty {
            FlowLayout(spacing: compact ? 4 : 5) {
                ForEach(Array(format.structuredBadges.prefix(compact ? 6 : 7).enumerated()), id: \.offset) { _, b in
                    Text(b.text)
                        .font(.system(size: compact ? 9.5 : 11, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, compact ? 5 : 7).padding(.vertical, compact ? 1.5 : 3)
                        .foregroundStyle(color(b, format))
                        .background(color(b, format).opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
        }
    }

    private func color(_ badge: VideoFormat.Badge, _ f: VideoFormat) -> Color {
        switch badge.kind {
        case .resolution: f.tier == .uhd ? Theme.gold : f.tier >= .fullHD ? .white : .gray
        case .hdr: Theme.gold
        case .videoCodec: .white.opacity(0.85)
        case .audioChannel, .audioCodec: .cyan.opacity(0.85)
        case .bitrate: .white.opacity(0.65)
        }
    }
}

// MARK: - 見出し

struct SectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.bold))
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal)
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

// MARK: - ナビゲーション

extension View {
    func libraryDestinations() -> some View {
        navigationDestination(for: ItemRoute.self) { ItemDetailView(itemID: $0.id) }
            .navigationDestination(for: ShowRoute.self) { ShowDetailView(showID: $0.id) }
            .navigationDestination(for: PersonRoute.self) { PersonView(route: $0) }
            .navigationDestination(for: GenreRoute.self) { GenreView(genre: $0.name) }
    }
}

/// 映画・ビデオ・番組のどれでもリンクにする
struct WorkLink<Label: View>: View {
    let work: CreditWork
    @ViewBuilder var label: () -> Label

    var body: some View {
        switch work {
        case .movie(let m): NavigationLink(value: ItemRoute(id: m.id), label: label)
        case .show(let s): NavigationLink(value: ShowRoute(id: s.id), label: label)
        }
    }
}

// MARK: - バナー

struct ScanBanner: View {
    @Environment(LibraryStore.self) private var library

    var body: some View {
        if library.isScanning || !library.scanStatus.isEmpty {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ライブラリを更新中").font(.caption.weight(.semibold))
                    if !library.scanStatus.isEmpty {
                        Text(library.scanStatus).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

struct ErrorBanner: View {
    let message: String
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.footnote).lineLimit(3)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .padding(.horizontal)
        .onTapGesture(perform: onDismiss)
        .task {
            try? await Task.sleep(for: .seconds(6))
            onDismiss()
        }
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

// MARK: - AirPlay

#if os(iOS)
struct RoutePickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = UIColor(Theme.accent)
        v.prioritizesVideoDevices = true
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#else
struct RoutePickerButton: NSViewRepresentable {
    var player: AVPlayer?

    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.setRoutePickerButtonColor(.white, for: .normal)
        v.setRoutePickerButtonColor(NSColor(Theme.accent), for: .active)
        return v
    }

    func updateNSView(_ v: AVRoutePickerView, context: Context) { v.player = player }
}
#endif

// MARK: - 空の状態

struct EmptyLibraryView: View {
    @State private var importing = false

    var body: some View {
        ContentUnavailableView {
            Label("動画がありません", systemImage: "film.stack")
        } description: {
            #if os(macOS)
            Text("動画の入ったフォルダを追加するか、\n「ソース」で NAS（WebDAV / SMB）を追加してください。")
            #else
            Text("「ファイル」App や Finder から Kinora フォルダに動画を入れるか、\n「ソース」タブで NAS（WebDAV / SMB）を追加してください。")
            #endif
        } actions: {
            Button { importing = true } label: { Label(Platform.isMac ? "フォルダを追加…" : "ファイルを取り込む", systemImage: Platform.isMac ? "folder.badge.plus" : "square.and.arrow.down") }
                .buttonStyle(.glassProminent)
        }
        .videoImporter(isPresented: $importing)
    }
}

struct VideoImporter: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(LibraryStore.self) private var library

    func body(content: Content) -> some View {
        #if os(macOS)
        // Mac ではコピーせず、フォルダを監視対象としてライブラリに加える
        content.fileImporter(isPresented: $isPresented, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await library.addLocalFolders(urls) } }
        }
        #else
        content.fileImporter(isPresented: $isPresented, allowedContentTypes: LibraryStore.importTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await library.importFiles(urls) } }
        }
        #endif
    }
}

extension View {
    func videoImporter(isPresented: Binding<Bool>) -> some View { modifier(VideoImporter(isPresented: isPresented)) }
}
