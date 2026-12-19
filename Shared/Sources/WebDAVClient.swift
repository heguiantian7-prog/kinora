import Foundation

struct RemoteEntry: Identifiable, Hashable {
    var id: String { path }
    var name: String
    /// WebDAV: サーバー上の絶対パス / SMB・UPnP: URL 文字列
    var path: String
    var isDirectory: Bool
    var size: Int64?
    var modified: Date?

    var isVideo: Bool { !isDirectory && MediaProbe.isVideo(name) }
    var isSubtitle: Bool { !isDirectory && MediaProbe.isSubtitle(name) }

    static func folderFirst(_ a: RemoteEntry, _ b: RemoteEntry) -> Bool {
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}

/// 最小限の WebDAV クライアント（PROPFIND Depth:1 によるフォルダ一覧）
struct WebDAVClient {
    let baseURL: URL
    let username: String
    let password: String

    enum DAVError: LocalizedError {
        case http(Int), parse
        var errorDescription: String? {
            switch self {
            case .http(401): "ユーザー名またはパスワードが違います"
            case .http(404): "フォルダが見つかりません"
            case .http(let c): "サーバーエラー（HTTP \(c)）"
            case .parse: "サーバーの応答を読み取れませんでした"
            }
        }
    }

    var authHeaders: [String: String] {
        guard !username.isEmpty else { return [:] }
        let token = Data("\(username):\(password)".utf8).base64EncodedString()
        return ["Authorization": "Basic \(token)"]
    }

    var rootPath: String {
        let p = baseURL.path
        return p.isEmpty ? "/" : p
    }

    func url(for path: String) -> URL {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.path = path
        return comps.url!
    }

    func list(path: String) async throws -> [RemoteEntry] {
        var dirPath = path.hasSuffix("/") ? path : path + "/"
        if dirPath.isEmpty { dirPath = "/" }
        var req = URLRequest(url: url(for: dirPath), timeoutInterval: 20)
        req.httpMethod = "PROPFIND"
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        for (k, v) in authHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop>
        <d:displayname/><d:resourcetype/><d:getcontentlength/><d:getlastmodified/>
        </d:prop></d:propfind>
        """.utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 207 || code == 200 else { throw DAVError.http(code) }

        let parser = PropfindParser()
        guard parser.parse(data) else { throw DAVError.parse }
        let selfPath = normalize(dirPath)
        return parser.entries.compactMap { raw -> RemoteEntry? in
            let p = decodeHref(raw.href)
            guard normalize(p) != selfPath else { return nil }
            let name = raw.displayName?.isEmpty == false ? raw.displayName! : (normalize(p) as NSString).lastPathComponent
            guard !name.hasPrefix(".") else { return nil }
            return RemoteEntry(name: name, path: p, isDirectory: raw.isCollection, size: raw.length, modified: raw.modified)
        }
        .sorted(by: RemoteEntry.folderFirst)
    }

    private func normalize(_ p: String) -> String {
        var s = p
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private func decodeHref(_ href: String) -> String {
        var h = href
        if let u = URL(string: href), u.scheme != nil { h = u.path(percentEncoded: true) }
        return h.removingPercentEncoding ?? h
    }
}

private final class PropfindParser: NSObject, XMLParserDelegate {
    struct Raw {
        var href = ""
        var displayName: String?
        var isCollection = false
        var length: Int64?
        var modified: Date?
    }

    var entries: [Raw] = []
    private var current: Raw?
    private var text = ""
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    func parse(_ data: Data) -> Bool {
        let p = XMLParser(data: data)
        p.shouldProcessNamespaces = true
        p.delegate = self
        return p.parse()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "response": current = Raw()
        case "collection": current?.isCollection = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href": current?.href = t
        case "displayname": current?.displayName = t
        case "getcontentlength": current?.length = Int64(t)
        case "getlastmodified": current?.modified = Self.dateFormatter.date(from: t)
        case "response":
            if let c = current { entries.append(c) }
            current = nil
        default: break
        }
        text = ""
    }
}
