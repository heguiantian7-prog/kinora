import Foundation
import Observation
import Security

struct NetworkSource: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case webdav, smb
        var label: String { self == .webdav ? "WebDAV" : "SMB" }
        var icon: String { self == .webdav ? "globe" : "server.rack" }
        var placeholder: String { self == .webdav ? "https://nas.local:5006/video" : "smb://nas.local/share" }
    }

    var id = UUID()
    var kind: Kind
    var name: String
    var url: String
    var username: String

    var rootPath: String {
        switch kind {
        case .webdav: let p = URL(string: url)?.path ?? "/"; return p.isEmpty ? "/" : p
        case .smb: return url
        }
    }
}

/// ネットワークソースとストリーム履歴の管理、ライブラリ項目 → 再生 URL の解決
@MainActor @Observable
final class SourcesStore {
    private(set) var sources: [NetworkSource] = []
    private(set) var recentStreams: [String] = []

    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        if let data = defaults.data(forKey: "networkSources"),
           let list = try? JSONDecoder().decode([NetworkSource].self, from: data) { sources = list }
        recentStreams = defaults.stringArray(forKey: "recentStreams") ?? []
    }

    func source(id: UUID) -> NetworkSource? { sources.first { $0.id == id } }

    func save(_ source: NetworkSource, password: String?) {
        if let i = sources.firstIndex(where: { $0.id == source.id }) { sources[i] = source } else { sources.append(source) }
        if let password { Keychain.set(password, account: source.id.uuidString) }
        persist()
    }

    func remove(_ source: NetworkSource) {
        sources.removeAll { $0.id == source.id }
        Keychain.delete(account: source.id.uuidString)
        persist()
    }

    func password(for source: NetworkSource) -> String { Keychain.get(account: source.id.uuidString) ?? "" }

    func addRecentStream(_ url: String) {
        recentStreams.removeAll { $0 == url }
        recentStreams.insert(url, at: 0)
        recentStreams = Array(recentStreams.prefix(20))
        defaults.set(recentStreams, forKey: "recentStreams")
    }

    func clearRecentStreams() {
        recentStreams = []
        defaults.removeObject(forKey: "recentStreams")
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(sources), forKey: "networkSources")
    }

    // MARK: - 一覧

    func webdav(_ s: NetworkSource) -> WebDAVClient? {
        guard let u = URL(string: s.url) else { return nil }
        return WebDAVClient(baseURL: u, username: s.username, password: password(for: s))
    }

    func list(_ s: NetworkSource, path: String) async throws -> [RemoteEntry] {
        switch s.kind {
        case .webdav:
            guard let c = webdav(s) else { throw WebDAVClient.DAVError.http(0) }
            return try await c.list(path: path)
        case .smb:
            return try await LANBrowser.list(url: path, options: smbOptions(s))
        }
    }

    /// フォルダ以下の動画を再帰的に集める（ライブラリ追加用）
    func collectVideos(_ s: NetworkSource, path: String, folders: [String] = [], depth: Int = 0) async -> [(RemoteEntry, [String], [RemoteEntry])] {
        guard depth <= 5, let entries = try? await list(s, path: path) else { return [] }
        let subtitles = entries.filter(\.isSubtitle)
        var result = entries.filter(\.isVideo).map { ($0, folders, subtitles) }
        for dir in entries where dir.isDirectory {
            result += await collectVideos(s, path: dir.path, folders: folders + [dir.name], depth: depth + 1)
        }
        return result
    }

    // MARK: - 解決

    private func smbOptions(_ s: NetworkSource) -> [String] {
        guard !s.username.isEmpty else { return [] }
        var user = s.username, domain: String?
        if let r = user.firstIndex(of: "\\") {
            domain = String(user[..<r]); user = String(user[user.index(after: r)...])
        }
        var opts = [":smb-user=\(user)", ":smb-pwd=\(password(for: s))"]
        if let domain { opts.append(":smb-domain=\(domain)") }
        return opts
    }

    func resolve(_ s: NetworkSource, path: String) -> ResolvedMedia? {
        switch s.kind {
        case .webdav:
            guard let c = webdav(s) else { return nil }
            var opts: [String] = []
            if !s.username.isEmpty { opts = [":http-user=\(s.username)", ":http-pwd=\(c.password)"] }
            return ResolvedMedia(url: c.url(for: path), headers: c.authHeaders, vlcOptions: opts, sourceLabel: "WebDAV · \(s.name)")
        case .smb:
            guard let u = URL(string: path) else { return nil }
            return ResolvedMedia(url: u, vlcOptions: smbOptions(s), vlcOnly: true, sourceLabel: "SMB · \(s.name)")
        }
    }

    func resolve(_ item: MediaItem) -> ResolvedMedia? {
        switch item.source {
        case .local(let path):
            return ResolvedMedia(url: LibraryStore.localURL(path), sourceLabel: Platform.deviceName)
        case .network(let id, let path):
            guard let s = source(id: id) else { return nil }
            return resolve(s, path: path)
        case .stream(let str):
            guard let u = URL(string: str) else { return nil }
            let vlcOnly = !["http", "https", "file"].contains(u.scheme?.lowercased() ?? "")
            return ResolvedMedia(url: u, vlcOnly: vlcOnly, sourceLabel: "ネットワークストリーム")
        }
    }

    /// 項目と同じ場所にある外部字幕ファイルの URL
    func subtitleURLs(_ item: MediaItem) -> [ResolvedMedia] {
        item.subtitleFiles.compactMap { path in
            switch item.source {
            case .local: return ResolvedMedia(url: LibraryStore.localURL(path), sourceLabel: "")
            case .network(let id, _): return source(id: id).flatMap { resolve($0, path: path) }
            case .stream: return nil
            }
        }
    }
}

// MARK: - Keychain

enum Keychain {
    private static let service = "com.example.kinora.sources"

    static func set(_ value: String, account: String) {
        delete(account: account)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func get(account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    static func delete(account: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }

    private static let tmdbAccount = "tmdb-api-key"

    /// TMDB API キー（旧バージョンの UserDefaults 平文保存があれば初回に Keychain へ自動移行する）
    static var tmdbKey: String {
        get {
            if let stored = get(account: tmdbAccount) { return stored }
            if let legacy = UserDefaults.standard.string(forKey: "tmdbKey"), !legacy.isEmpty {
                set(legacy, account: tmdbAccount)
                UserDefaults.standard.removeObject(forKey: "tmdbKey")
                return legacy
            }
            return ""
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                delete(account: tmdbAccount)
            } else {
                set(trimmed, account: tmdbAccount)
            }
            UserDefaults.standard.removeObject(forKey: "tmdbKey")
        }
    }
}
