import Foundation

/// The Movie Database (TMDB) からポスター・あらすじ・出演者などを取得する。
/// API キー（v3）または読み取りアクセストークン（v4）を設定画面で入れたときだけ使う。
struct TMDBClient {
    let credential: String
    var language = "ja-JP"

    static let imageBase = "https://image.tmdb.org/t/p/"

    static func imageURL(_ path: String?, size: String = "w500") -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: imageBase + size + path)
    }

    enum TMDBError: LocalizedError {
        case http(Int), invalidKey
        var errorDescription: String? {
            switch self {
            case .invalidKey: "TMDB の API キーが正しくありません"
            case .http(let c): "TMDB への接続に失敗しました（HTTP \(c)）"
            }
        }
    }

    // MARK: - 検索結果

    struct SearchResult: Decodable, Identifiable, Hashable {
        let id: Int
        let title: String?
        let name: String?
        let original_title: String?
        let original_name: String?
        let release_date: String?
        let first_air_date: String?
        let poster_path: String?
        let overview: String?
        let popularity: Double?

        var displayTitle: String { title ?? name ?? "" }
        var year: Int? { (release_date ?? first_air_date).flatMap { Int($0.prefix(4)) } }
    }

    private struct Page<T: Decodable>: Decodable { let results: [T] }

    func searchMovie(_ query: String, year: Int?) async throws -> [SearchResult] {
        var q = ["query": query, "include_adult": "false"]
        if let year { q["year"] = String(year) }
        let page: Page<SearchResult> = try await get("search/movie", q)
        if page.results.isEmpty, year != nil { return try await searchMovie(query, year: nil) }
        return page.results
    }

    func searchTV(_ query: String) async throws -> [SearchResult] {
        let page: Page<SearchResult> = try await get("search/tv", ["query": query])
        return page.results
    }

    // MARK: - 詳細

    private struct Genre: Decodable { let name: String }
    private struct Credits: Decodable {
        struct Cast: Decodable { let id: Int; let name: String; let character: String?; let profile_path: String? }
        struct Crew: Decodable { let id: Int; let name: String; let job: String; let profile_path: String? }
        let cast: [Cast]
        let crew: [Crew]
    }
    private struct ReleaseDates: Decodable {
        struct Country: Decodable {
            let iso_3166_1: String
            let release_dates: [Entry]
        }
        struct Entry: Decodable { let certification: String }
        let results: [Country]
    }
    private struct MovieDetail: Decodable {
        let id: Int
        let title: String
        let original_title: String?
        let overview: String?
        let tagline: String?
        let genres: [Genre]
        let poster_path: String?
        let backdrop_path: String?
        let vote_average: Double?
        let release_date: String?
        let runtime: Int?
        let credits: Credits?
        let release_dates: ReleaseDates?
    }
    private struct TVDetail: Decodable {
        let id: Int
        let name: String
        let original_name: String?
        let overview: String?
        let tagline: String?
        let genres: [Genre]
        let poster_path: String?
        let backdrop_path: String?
        let vote_average: Double?
        let first_air_date: String?
        let episode_run_time: [Int]?
        let credits: Credits?
        let created_by: [Creator]?
        struct Creator: Decodable { let id: Int; let name: String; let profile_path: String? }
    }
    private struct SeasonDetail: Decodable {
        struct Episode: Decodable {
            let episode_number: Int
            let name: String?
            let overview: String?
            let still_path: String?
            let air_date: String?
            let runtime: Int?
            let vote_average: Double?
        }
        let episodes: [Episode]
    }

    func movie(id: Int) async throws -> Metadata {
        let d: MovieDetail = try await get("movie/\(id)", ["append_to_response": "credits,release_dates"])
        let region = language.split(separator: "-").last.map(String.init) ?? "JP"
        let cert = d.release_dates?.results.first { $0.iso_3166_1 == region }?
            .release_dates.first { !$0.certification.isEmpty }?.certification
        return Metadata(
            tmdbID: d.id, title: d.title, originalTitle: d.original_title, overview: d.overview.nonEmpty,
            tagline: d.tagline.nonEmpty, genres: d.genres.map(\.name), posterPath: d.poster_path,
            backdropPath: d.backdrop_path, rating: d.vote_average, year: d.release_date.flatMap { Int($0.prefix(4)) },
            runtimeMinutes: d.runtime, cast: cast(d.credits), crew: crew(d.credits), certification: cert
        )
    }

    func tv(id: Int) async throws -> Metadata {
        let d: TVDetail = try await get("tv/\(id)", ["append_to_response": "credits"])
        var crewList = crew(d.credits)
        for c in d.created_by ?? [] { crewList.insert(CrewMember(id: c.id, name: c.name, job: "Director", profilePath: c.profile_path), at: 0) }
        return Metadata(
            tmdbID: d.id, title: d.name, originalTitle: d.original_name, overview: d.overview.nonEmpty,
            tagline: d.tagline.nonEmpty, genres: d.genres.map(\.name), posterPath: d.poster_path,
            backdropPath: d.backdrop_path, rating: d.vote_average, year: d.first_air_date.flatMap { Int($0.prefix(4)) },
            runtimeMinutes: d.episode_run_time?.first, cast: cast(d.credits), crew: crewList
        )
    }

    /// シーズン内の各話（話数 → メタデータ）
    func season(showID: Int, season: Int) async throws -> [Int: Metadata] {
        let d: SeasonDetail = try await get("tv/\(showID)/season/\(season)", [:])
        var result: [Int: Metadata] = [:]
        for e in d.episodes {
            result[e.episode_number] = Metadata(
                tmdbID: showID, title: e.name ?? "第\(e.episode_number)話", overview: e.overview.nonEmpty,
                stillPath: e.still_path, rating: e.vote_average, year: e.air_date.flatMap { Int($0.prefix(4)) },
                runtimeMinutes: e.runtime
            )
        }
        return result
    }

    private func cast(_ c: Credits?) -> [CastMember] {
        (c?.cast ?? []).prefix(30).map { CastMember(id: $0.id, name: $0.name, character: $0.character, profilePath: $0.profile_path) }
    }

    private func crew(_ c: Credits?) -> [CrewMember] {
        let jobs: Set = ["Director", "Screenplay", "Writer", "Novel", "Story", "Original Music Composer", "Music", "Director of Photography", "Producer"]
        var seen = Set<String>()
        return (c?.crew ?? []).filter { jobs.contains($0.job) }.compactMap {
            let key = "\($0.id)-\($0.job)"
            guard seen.insert(key).inserted else { return nil }
            return CrewMember(id: $0.id, name: $0.name, job: $0.job, profilePath: $0.profile_path)
        }
    }

    // MARK: - HTTP

    private func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        var comps = URLComponents(string: "https://api.themoviedb.org/3/\(path)")!
        var items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.append(URLQueryItem(name: "language", value: language))
        let isBearer = credential.count > 40
        if !isBearer { items.append(URLQueryItem(name: "api_key", value: credential)) }
        comps.queryItems = items
        var req = URLRequest(url: comps.url!, timeoutInterval: 20)
        if isBearer { req.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization") }
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        for attempt in 0..<3 {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 429, attempt < 2 { try await Task.sleep(for: .seconds(2 << attempt)); continue }
            if code == 401 { throw TMDBError.invalidKey }
            guard (200..<300).contains(code) else { throw TMDBError.http(code) }
            return try JSONDecoder().decode(T.self, from: data)
        }
        throw TMDBError.http(429)
    }
}

private extension Optional where Wrapped == String {
    var nonEmpty: String? {
        guard let s = self?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
}
