import Foundation

struct TMDBSearchResult: Decodable, Identifiable, Sendable {
    let id: Int
    let mediaType: String?
    let title: String?
    let originalTitle: String?
    let originalName: String?
    let name: String?
    let overview: String?
    let posterPath: String?
    let voteAverage: Double?
    let releaseDate: String?
    let firstAirDate: String?

    enum CodingKeys: String, CodingKey {
        case id, title, name, overview
        case mediaType = "media_type"
        case originalTitle = "original_title", originalName = "original_name"
        case posterPath = "poster_path"
        case voteAverage = "vote_average"
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
    }

    var displayTitle: String { title ?? name ?? "未知标题" }
    var year: String? { (releaseDate ?? firstAirDate)?.prefix(4).description }
    var metadata: MediaMetadata {
        MediaMetadata(providerID: id, summary: overview, posterPath: posterPath, rating: voteAverage, catalogKind: recognitionKind)
    }
}

enum TMDBService {
    static var deviceLanguage: String { LocalizationPreferences.current.contentLanguage }
    private static func authorize(_ components: inout URLComponents, credential: String) -> String? {
        var credential = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        if credential.lowercased().hasPrefix("bearer ") { credential = String(credential.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines) }
        if credential.count == 32 && credential.allSatisfy({ $0.isHexDigit }) {
            components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "api_key", value: credential)]
            return nil
        }
        if credential.hasPrefix("api_key:") {
            components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "api_key", value: String(credential.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines))]
            return nil
        }
        return "Bearer \(credential)"
    }
    struct DetailArtwork: Codable, Sendable {
        var posterURL: URL?
        var logoURL: URL?
        var localizedTitle: String? = nil
        var backdropURL: URL? = nil
        var officialRating: String? = nil
        // Older home snapshots may contain only image URLs or an empty server artwork marker.
        var ratingCheckedAt: Date? = nil

        var hasRecentRatingLookup: Bool {
            guard let ratingCheckedAt else { return false }
            return Date().timeIntervalSince(ratingCheckedAt) < 86_400
        }
    }
    private struct ArtworkImage: Decodable {
        let file_path: String
        let iso_639_1: String?
        let iso_3166_1: String?
        let width: Int
        let height: Int
        let vote_average: Double?
    }
    private struct Images: Decodable {
        let posters: [ArtworkImage]
        let logos: [ArtworkImage]
        let backdrops: [ArtworkImage]?
    }
    // Movie releases carry certifications per release, TV shows have one rating per region.
    private struct RatingResults: Decodable {
        struct Region: Decodable {
            struct Release: Decodable {
                let certification: String?
                let type: Int?
            }
            let iso_3166_1: String
            let rating: String?
            let release_dates: [Release]?

            var label: String? {
                if let rating, !rating.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return rating }
                let releases = (release_dates ?? []).filter {
                    $0.certification?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                }
                return (releases.first { $0.type == 3 } ?? releases.first)?.certification
            }
        }
        let results: [Region]

        func rating(for country: String) -> String? {
            results.first { $0.iso_3166_1 == country && $0.label != nil }?.label
                ?? results.first { $0.iso_3166_1 == "US" && $0.label != nil }?.label
        }
    }

    private static func ratingsPath(television: Bool) -> String {
        television ? "content_ratings" : "release_dates"
    }

    private struct ArtworkResponse: Decodable {
        let release_dates: RatingResults?
        let content_ratings: RatingResults?
        let title: String?
        let name: String?
        let images: Images
    }

    static func artworkID(remote: JellyfinItem?, metadata: MediaMetadata?) -> Int? {
        if let value = remote?.providerIds?.first(where: { $0.key.lowercased() == "tmdb" })?.value,
           let id = Int(value) { return id }
        return metadata?.providerID
    }

    /// A server poster, including a cached one, says nothing about the presence of a certification.
    static func homeArtwork(remote: JellyfinItem?, metadata: MediaMetadata?, cached: DetailArtwork?,
                            title: String, television: Bool, language: String, token: String,
                            displayWidthPixels: Int, knownRating: String? = nil) async throws -> DetailArtwork {
        let serverArtwork = remote?.imageTags?.primary != nil || remote?.backdropImageTags?.isEmpty == false
        guard cached != nil || serverArtwork else {
            var artwork = try await detailArtwork(remote: remote, metadata: metadata, title: title, television: television,
                language: language, token: token, displayWidthPixels: displayWidthPixels)
            artwork.ratingCheckedAt = Date()
            return artwork
        }

        var artwork = cached ?? DetailArtwork(posterURL: nil, logoURL: nil)
        if let rating = [remote?.officialRating, knownRating, metadata?.officialRating, artwork.officialRating]
            .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) {
            artwork.officialRating = rating
            return artwork
        }
        guard !artwork.hasRecentRatingLookup else { return artwork }
        let id: Int
        if let matched = artworkID(remote: remote, metadata: metadata) {
            id = matched
        } else {
            let results = try await search(title: title, television: television, token: token)
            // Never assign another title's classification just because it was the first search hit.
            guard let match = results.first(where: { candidate in
                candidate.displayTitle.localizedCaseInsensitiveCompare(title) == .orderedSame &&
                (remote?.productionYear.map { candidate.year == String($0) } ?? true)
            }) else { return artwork }
            id = match.id
        }
        try Task.checkCancellation()
        let region = LocalizationPreferences.current.regionCode
        let data = try await mediaData(id: id, television: television, language: language, token: token)
        let details = try JSONDecoder().decode(ArtworkResponse.self, from: data)
        artwork.officialRating = (details.release_dates ?? details.content_ratings)?.rating(for: region)
        artwork.ratingCheckedAt = Date()
        return artwork
    }

    static func detailArtwork(remote: JellyfinItem?, metadata: MediaMetadata?,
                              title: String, television: Bool, language: String,
                              token: String, displayWidthPixels: Int) async throws -> DetailArtwork {
        if let remote, remote.imageTags?.primary != nil || remote.backdropImageTags?.isEmpty == false {
            return DetailArtwork(posterURL: nil, logoURL: nil)
        }
        let id: Int
        if let matched = artworkID(remote: remote, metadata: metadata) {
            id = matched
        } else {
            let results = try await search(title: title, television: television, token: token)
            let year = remote?.productionYear
            guard let match = results.first(where: { candidate in
                candidate.displayTitle.localizedCaseInsensitiveCompare(title) == .orderedSame &&
                (year.map { candidate.year == String($0) } ?? true)
            }) ?? results.first else {
                return DetailArtwork(posterURL: nil, logoURL: nil)
            }
            id = match.id
        }
        return try await detailArtwork(id: id, television: television,
            language: language, token: token, displayWidthPixels: displayWidthPixels)
    }

    static func detailArtwork(id: Int, television: Bool, language: String, token: String,
                              displayWidthPixels: Int = 1200) async throws -> DetailArtwork {
        let locale = language.replacingOccurrences(of: "_", with: "-")
        let lang = locale.split(separator: "-").first.map(String.init) ?? "zh"
        let region = LocalizationPreferences.current.regionCode
        let data = try await mediaData(id: id, television: television, language: locale, token: token)
        let details = try JSONDecoder().decode(ArtworkResponse.self, from: data)
        let images = details.images
        func best(_ candidates: [ArtworkImage]) -> ArtworkImage? {
            candidates.sorted {
                if ($0.iso_639_1 == lang) != ($1.iso_639_1 == lang) { return $0.iso_639_1 == lang }
                if $0.width != $1.width { return $0.width > $1.width }
                return ($0.vote_average ?? 0) > ($1.vote_average ?? 0)
            }.first
        }
        func url(_ image: ArtworkImage?, size: String) -> URL? {
            guard let path = image?.file_path, path.hasPrefix("/") else { return nil }
            // The image CDN provides raster versions of SVG logos for native decoders.
            let rasterPath = path.hasSuffix(".svg") ? String(path.dropLast(4)) + ".png" : path
            return URL(string: "https://image.tmdb.org/t/p/\(size)\(rasterPath)")
        }
        // Never crop a backdrop into a poster or substitute another language's title.
        // TMDB marks text-free posters with a null language. A localized
        // poster usually contains its own title and must not sit behind a logo.
        let poster = images.posters.filter { $0.iso_639_1 == nil && $0.height > $0.width }
            .sorted { ($0.vote_average ?? 0) > ($1.vote_average ?? 0) }.first
        // TMDB labels Chinese logos `zh`, with optional region metadata.
        // Follow FlickIsle's region preference and use English only when no
        // matching-language logo exists.
        let usableLogos = images.logos
        let nativeLogos = usableLogos.filter { $0.iso_639_1?.caseInsensitiveCompare(lang) == .orderedSame }
        let logo: ArtworkImage?
        if lang == "zh", !nativeLogos.isEmpty {
            let preferredRegions = locale.uppercased().hasSuffix("-TW") || locale.uppercased().hasSuffix("-HK")
                ? ["TW", "HK"] : ["CN", "SG"]
            logo = nativeLogos.sorted {
                func rank(_ image: ArtworkImage) -> Int {
                    guard let region = image.iso_3166_1?.uppercased() else { return 2 }
                    return preferredRegions.firstIndex(of: region) ?? 3
                }
                if rank($0) != rank($1) { return rank($0) < rank($1) }
                return ($0.vote_average ?? 0) > ($1.vote_average ?? 0)
            }.first
        } else {
            logo = best(nativeLogos) ?? best(usableLogos.filter { $0.iso_639_1 == "en" })
                ?? best(usableLogos.filter { $0.iso_639_1 == nil })
        }
        let backdrops = (images.backdrops ?? []).filter { $0.width > $0.height }
        let backdrop = best(backdrops.filter { $0.iso_639_1 == nil }) ?? best(backdrops)
        let posterSize = "w780"
        let logoSize = displayWidthPixels <= 780 ? "w500" : displayWidthPixels <= 1920 ? "w780" : "original"
        let localizedTitle = (television ? details.name : details.title)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return DetailArtwork(posterURL: url(poster, size: posterSize),
                             logoURL: url(logo, size: logoSize),
                             localizedTitle: localizedTitle?.isEmpty == false ? localizedTitle : nil,
                             backdropURL: url(backdrop, size: "w1280"),
                             officialRating: (details.release_dates ?? details.content_ratings)?.rating(for: region))
    }
    // All consumers of a movie or series share the same URL and in-flight task.
    // Width affects local artwork selection only. Credentials never enter the disk key.
    private static func mediaData(id: Int, television: Bool, language: String, token: String) async throws -> Data {
        let locale = language.replacingOccurrences(of: "_", with: "-")
        let lang = locale.split(separator: "-").first.map(String.init) ?? "zh"
        let region = LocalizationPreferences.current.regionCode
        let mediaType = television ? "tv" : "movie"
        var components = URLComponents(string: "https://api.themoviedb.org/3/\(mediaType)/\(id)")!
        components.queryItems = [
            URLQueryItem(name: "append_to_response", value: "images,credits,videos,alternative_titles,translations,\(ratingsPath(television: television))"),
            URLQueryItem(name: "language", value: locale),
            URLQueryItem(name: "region", value: region),
            URLQueryItem(name: "include_image_language", value: "\(locale),\(lang),en,null")
        ]
        let authorization = authorize(&components, credential: token)
        var request = URLRequest(url: components.url!)
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        request.timeoutInterval = 15
        let cacheKey = "tmdb-media-v1|\(mediaType)|\(id)|\(locale)|\(region)"
        let detailRequest = request
        return try await LocalMediaCache.shared.imageData(key: cacheKey) {
            let (data, response) = try await TMDBRoutes.shared.data(for: detailRequest)
            guard let http = response as? HTTPURLResponse else { throw TMDBError.requestFailed }
            guard (200..<300).contains(http.statusCode) else { throw TMDBError.http(http.statusCode) }
            struct Identity: Decodable { let id: Int }
            guard try JSONDecoder().decode(Identity.self, from: data).id == id else { throw TMDBError.requestFailed }
            return data
        }
    }

    private struct CatalogResponse: Decodable {
        let release_dates: RatingResults?
        let content_ratings: RatingResults?
        struct Genre: Decodable { let id: Int?; let name: String }
        struct Cast: Decodable { let id: Int; let name: String; let character: String?; let profile_path: String? }
        struct Crew: Decodable { let id: Int; let name: String; let job: String; let profile_path: String? }
        struct Credits: Decodable {
            let cast: [Cast]
            let crew: [Crew]?
            var people: [CatalogPerson] {
                var seen = Set<Int>()
                let jobs = ["Director": "导演".lucentLocalized, "Writer": "编剧".lucentLocalized, "Screenplay": "编剧".lucentLocalized]
                let staff = (crew ?? []).compactMap { member -> CatalogPerson? in
                    guard let role = jobs[member.job] else { return nil }
                    return CatalogPerson(id: member.id, name: member.name, character: role, profilePath: member.profile_path)
                }
                let actors = cast.map { CatalogPerson(id: $0.id, name: $0.name, character: $0.character, profilePath: $0.profile_path) }
                return (staff + actors).filter { seen.insert($0.id).inserted }
            }
        }
        let id: Int
        let title: String?
        let name: String?
        let overview: String?
        let poster_path: String?
        let backdrop_path: String?
        let vote_average: Double?
        let release_date: String?
        let first_air_date: String?
        let status: String?
        let last_air_date: String?
        let genres: [Genre]?
        let origin_country: [String]?
        struct Country: Decodable { let iso_3166_1: String }
        let production_countries: [Country]?
        let original_language: String?
        let credits: Credits?
    }

    static func catalog(id: Int, television: Bool, token: String) async throws -> MediaMetadata {
        let localizationKey = LocalizationPreferences.current.contentID
        let data = try await mediaData(id: id, television: television, language: deviceLanguage, token: token)
        let value = try JSONDecoder().decode(CatalogResponse.self, from: data)
        let date = value.release_date ?? value.first_air_date
        return MediaMetadata(providerID: value.id, summary: value.overview, posterPath: value.poster_path,
            rating: value.vote_average, catalogVersion: 2, catalogKind: television ? .tv : .movie, localizedTitle: value.title ?? value.name,
            year: date.flatMap { Int($0.prefix(4)) }, releaseDate: date,
            genres: value.genres?.map(\.name), genreIDs: value.genres?.compactMap(\.id) ?? [],
            officialRating: (value.release_dates ?? value.content_ratings)?.rating(for: LocalizationPreferences.current.regionCode),
            originCountries: value.origin_country ?? value.production_countries?.map(\.iso_3166_1) ?? [],
            originalLanguage: value.original_language, backdropPath: value.backdrop_path,
            cast: value.credits?.people,
            localizationKey: localizationKey, seriesStatus: television ? value.status : nil,
            seriesEndDate: television && ["Ended", "Canceled", "Cancelled"].contains(value.status ?? "") ? value.last_air_date : nil)
    }

    static func catalogEpisode(id: Int, season: Int, number: Int, token: String) async throws -> CatalogEpisode {
        struct Episode: Decodable {
            let name: String; let overview: String?; let still_path: String?; let air_date: String?; let vote_average: Double?
        }
        let localizationKey = LocalizationPreferences.current.contentID
        let value = try JSONDecoder().decode(Episode.self, from: await episodeData(path: "tv/\(id)/season/\(season)/episode/\(number)", token: token))
        return .init(name: value.name, overview: value.overview, stillPath: value.still_path, airDate: value.air_date, rating: value.vote_average, localizationKey: localizationKey)
    }

    private static func episodeData(path: String, token: String) async throws -> Data {
        var components = URLComponents(string: "https://api.themoviedb.org/3/\(path)")!
        components.queryItems = [.init(name: "language", value: deviceLanguage), .init(name: "region", value: LocalizationPreferences.current.regionCode)]
        let authorization = authorize(&components, credential: token)
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await TMDBRoutes.shared.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { throw TMDBError.requestFailed }
        return data
    }

    // Search, external ID lookup and episode groups use separate endpoints.
    private static func recognitionData(path: String, query: [URLQueryItem] = [], token: String) async throws -> Data? {
        var components = URLComponents(string: "https://api.themoviedb.org/3/\(path)")!
        components.queryItems = [.init(name: "language", value: deviceLanguage), .init(name: "region", value: LocalizationPreferences.current.regionCode)] + query
        let authorization = authorize(&components, credential: token)
        var request = URLRequest(url: components.url!); request.timeoutInterval = 20
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        try Task.checkCancellation()
        let (data, response) = try await TMDBRoutes.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TMDBError.requestFailed }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw TMDBError.http(http.statusCode) }
        return data
    }
    static func recognitionSearch(title: String, kind: CatalogMediaKind, year: Int?, token: String) async throws -> [TMDBSearchResult] {
        let endpoint = kind == .unknown ? "multi" : kind.rawValue
        var query: [URLQueryItem] = [.init(name: "query", value: title), .init(name: "include_adult", value: "false")]
        if let year, kind != .unknown { query.append(.init(name: kind == .tv ? "first_air_date_year" : "year", value: String(year))) }
        guard let data = try await recognitionData(path: "search/\(endpoint)", query: query, token: token) else { return [] }
        return try JSONDecoder().decode(SearchResponse.self, from: data).results
    }
    static func recognitionDetails(id: Int, kind: CatalogMediaKind, token: String) async throws -> CatalogCandidateDetails? {
        guard kind != .unknown else { return nil }
        do {
            let data = try await mediaData(id: id, television: kind == .tv, language: deviceLanguage, token: token)
            return try JSONDecoder().decode(CatalogCandidateDetails.self, from: data)
        } catch TMDBError.http(404) {
            return nil
        }
    }
    static func recognitionExternal(id: String, token: String) async throws -> [TMDBSearchResult] {
        struct Found: Decodable { var movie_results: [TMDBSearchResult]; var tv_results: [TMDBSearchResult] }
        guard let data = try await recognitionData(path: "find/\(id)", query: [.init(name: "external_source", value: "imdb_id")], token: token) else { return [] }
        let value = try JSONDecoder().decode(Found.self, from: data)
        return value.movie_results + value.tv_results
    }
    static func recognitionEpisodeGroup(id: String, token: String) async throws -> CatalogEpisodeGroup {
        guard let data = try await recognitionData(path: "tv/episode_group/\(id)", token: token) else { throw TMDBError.http(404) }
        return try JSONDecoder().decode(CatalogEpisodeGroup.self, from: data)
    }

    private struct SearchResponse: Decodable { let results: [TMDBSearchResult] }
    struct Person: Decodable, Identifiable {
        let id: Int
        let name: String
        let character: String?
    }
    struct Video: Decodable, Identifiable {
        let id: String
        let key: String
        let name: String
        let site: String
        let type: String
        var externalURL: URL? {
            guard site.caseInsensitiveCompare("YouTube") == .orderedSame,
                  key.range(of: "^[A-Za-z0-9_-]{6,20}$", options: .regularExpression) != nil else { return nil }
            return URL(string: "https://www.youtube.com/watch?v=\(key)")
        }
    }
    struct Extras: Decodable {
        struct Credits: Decodable { let cast: [Person] }
        struct Videos: Decodable { let results: [Video] }
        let credits: Credits?
        let videos: Videos?
    }

    static func search(title: String, television: Bool, token: String) async throws -> [TMDBSearchResult] {
        var components = URLComponents(string: "https://api.themoviedb.org/3/search/\(television ? "tv" : "movie")")!
        components.queryItems = [
            URLQueryItem(name: "query", value: title),
            URLQueryItem(name: "language", value: deviceLanguage), .init(name: "region", value: LocalizationPreferences.current.regionCode),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        let authorization = authorize(&components, credential: token)
        var request = URLRequest(url: components.url!)
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        request.timeoutInterval = 15
        let (data, response) = try await TMDBRoutes.shared.data(for: request)
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else {
            throw TMDBError.requestFailed
        }
        return try JSONDecoder().decode(SearchResponse.self, from: data).results
    }

    static func extras(id: Int, television: Bool, token: String) async throws -> Extras {
        let data = try await mediaData(id: id, television: television, language: deviceLanguage, token: token)
        return try JSONDecoder().decode(Extras.self, from: data)
    }
}

private enum TMDBError: LocalizedError {
    case requestFailed, http(Int)
    var errorDescription: String? {
        switch self {
        case .http(401): "TMDB 认证失败（HTTP 401），请检查 API 密钥或读取令牌。"
        case .http(403): "TMDB 拒绝访问（HTTP 403），请检查账户权限或网络访问限制。"
        case .http(429): "TMDB 请求过于频繁，请稍后重试。"
        case .http(let code): "TMDB 请求失败（HTTP \(code)）。"
        case .requestFailed: "无法获取 TMDB 资料，请检查令牌和网络连接。"
        }
    }
}

// Keep the canonical URL as the artwork cache key across route changes.
private final class TMDBRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor TMDBRoutes {
    static let shared = TMDBRoutes()
    private let relay = "https://tmdb.398000.xyz"
    private let session = URLSession(configuration: .ephemeral, delegate: TMDBRedirectGuard(), delegateQueue: nil)
    private var blocked: [String: Date] = [:]
    private var fastest: String?
    private var refresh = Date.distantPast
    private var probe: Task<String?, Never>?

    private func best(_ hosts: [String]) async -> String? {
        if refresh > Date() { return fastest }
        if let probe { return await probe.value }
        let task = Task { [session] in
            await withTaskGroup(of: String?.self) { group -> String? in
                for host in hosts {
                    group.addTask {
                        guard let url = URL(string: host + "/3/configuration"),
                              let (_, response) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 2)),
                              let http = response as? HTTPURLResponse, [200,401].contains(http.statusCode),
                              http.mimeType == "application/json" else { return nil }
                        return host
                    }
                }
                for await result in group {
                    if let result { group.cancelAll(); return result }
                }
                return nil
            }
        }
        probe = task
        fastest = await task.value
        refresh = Date().addingTimeInterval(600)
        probe = nil
        return fastest
    }

    func data(for original: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = original.url, let host = url.host,
              ["api.themoviedb.org","image.tmdb.org"].contains(host),
              url.scheme == "https", original.httpMethod == "GET",
              original.value(forHTTPHeaderField: "X-Emby-Token") == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return try await URLSession.shared.data(for: original)
        }
        let image = host == "image.tmdb.org"
        var routes = image ? ["https://image.tmdb.org"] : ["https://api.tmdb.org", "https://api.themoviedb.org"]
        if !image, let winner = await best(routes), winner == routes.last { routes.reverse() }
        routes.append(relay)
        let key = image ? "image|" : "api|"
        let ready = routes.filter { (blocked[key + $0] ?? .distantPast) <= Date() }
        var failure: Error = URLError(.cannotConnectToHost)
        for base in ready + routes.filter({ !ready.contains($0) }) {
            try Task.checkCancellation()
            guard let target = URL(string: base + parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")) else { continue }
            var request = original
            request.url = target
            request.timeoutInterval = base == relay ? 10 : 4
            if base == relay { request.setValue("Lucent", forHTTPHeaderField: "X-Lucent-Client") }
            do {
                let (bytes, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                let status = http.statusCode
                if status == 429 || (400..<500).contains(status) && (status == 404 || http.mimeType == "application/json") {
                    return (bytes, response)
                }
                guard status == 200, !bytes.isEmpty,
                      image ? http.mimeType?.hasPrefix("image/") == true : http.mimeType == "application/json"
                else { throw URLError(.badServerResponse) }
                blocked[key + base] = nil
                return (bytes, response)
            } catch {
                try Task.checkCancellation()
                failure = error
                blocked[key + base] = Date().addingTimeInterval(120)
            }
        }
        throw failure
    }
}
