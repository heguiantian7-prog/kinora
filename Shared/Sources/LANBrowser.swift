import Foundation
import Observation

/// ローカルネットワーク上の UPnP / SMB サーバーを libVLC のディスカバリで探す（VLC の「ローカルネットワーク」相当）
@MainActor @Observable
final class LANDiscovery {
    struct Server: Identifiable, Hashable {
        var id: String { url }
        var name: String
        var url: String
        var protocolLabel: String   // "UPnP" / "SMB"
    }

    private(set) var servers: [Server] = []
    private(set) var isRunning = false

    #if canImport(MobileVLCKit) || canImport(VLCKit)
    @ObservationIgnored private var discoverers: [(VLCMediaDiscoverer, String)] = []
    @ObservationIgnored private var poll: Task<Void, Never>?
    #endif

    func start() {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard !isRunning else { return }
        isRunning = true
        for (service, label) in [("upnp", "UPnP"), ("dsm", "SMB")] {
            let d = VLCMediaDiscoverer(name: service)
            if d.start() == 0 { discoverers.append((d, label)) }
        }
        // 発見は非同期に増えていくので、軽くポーリングして一覧へ反映
        poll = Task { [weak self] in
            for _ in 0..<120 {
                self?.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        #endif
    }

    func stop() {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        poll?.cancel()
        discoverers.forEach { $0.0.stop() }
        discoverers = []
        isRunning = false
        #endif
    }

    #if canImport(MobileVLCKit) || canImport(VLCKit)
    private func refresh() {
        var found: [Server] = []
        for (d, label) in discoverers {
            guard let list = d.discoveredMedia else { continue }
            list.lock()
            for i in 0..<list.count {
                guard let m = list.media(at: UInt(i)), let url = m.url else { continue }
                LANBrowser.remember(m)
                let name = m.metaData.title ?? url.host ?? url.absoluteString
                found.append(Server(name: name, url: url.absoluteString, protocolLabel: label))
            }
            list.unlock()
        }
        if found != servers { servers = found }
    }
    #endif
}

/// SMB 共有・UPnP サーバーの中身を libVLC で列挙する
enum LANBrowser {
    #if canImport(MobileVLCKit) || canImport(VLCKit)
    /// UPnP のコンテナは URL だけでは辿れないことがあるので、見つけた VLCMedia を保持しておく
    @MainActor private static var mediaCache: [String: VLCMedia] = [:]

    @MainActor static func remember(_ m: VLCMedia) {
        if let key = m.url?.absoluteString { mediaCache[key] = m }
    }
    #endif

    enum BrowseError: LocalizedError {
        case unavailable, failed
        var errorDescription: String? {
            switch self {
            case .unavailable: "このビルドには libVLC が含まれていないため、SMB / UPnP は使えません"
            case .failed: "フォルダを開けませんでした。アドレスやログイン情報を確認してください"
            }
        }
    }

    @MainActor
    static func list(url: String, options: [String]) async throws -> [RemoteEntry] {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard let u = URL(string: url) else { throw BrowseError.failed }
        let media = mediaCache[url] ?? VLCMedia(url: u)
        options.forEach { media.addOption($0) }
        if media.parsedStatus != .done {
            guard await ParseWaiter(media: media).parse(timeout: 15) else { throw BrowseError.failed }
        }
        guard let items = media.subitems else { return [] }
        var result: [RemoteEntry] = []
        items.lock()
        for i in 0..<items.count {
            guard let m = items.media(at: UInt(i)), let mu = m.url else { continue }
            remember(m)
            let isDir = m.mediaType == .directory || (m.mediaType != .file && !MediaProbe.isVideo(mu.lastPathComponent) && mu.pathExtension.isEmpty)
            let name = m.metaData.title ?? mu.lastPathComponent.removingPercentEncoding ?? mu.lastPathComponent
            guard !name.hasPrefix(".") else { continue }
            result.append(RemoteEntry(name: name, path: mu.absoluteString, isDirectory: isDir))
        }
        items.unlock()
        return result.sorted(by: RemoteEntry.folderFirst)
        #else
        throw BrowseError.unavailable
        #endif
    }
}
