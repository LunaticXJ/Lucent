import Foundation
import CryptoKit
#if canImport(FoundationXML)
import FoundationXML
#endif

struct DanmakuComment: Codable, Equatable, Sendable {
    enum Mode: Int, Codable, Sendable { case scroll = 1, bottom = 4, top = 5 }
    let time: Double
    let text: String
    let color: UInt32
    let mode: Mode
}

enum DanmakuCache {
    // Disk caching is optional. A write failure must not prevent playback.
    @discardableResult
    static func store(_ data: Data, at url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            NSLog("Lucent Danmaku: cache write failed (%@ %ld)", (error as NSError).domain, (error as NSError).code)
            return false
        }
    }
}

enum DanmakuParser {
    static let maximumBytes = 15_000_000
    static func parse(_ data: Data) throws -> [DanmakuComment] {
        guard data.count <= maximumBytes else { throw DanmakuError.invalidFile }
        let data = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        let values: [DanmakuComment]
        if data.first(where: { ![9,10,13,32].contains($0) }) == 60 {
            let delegate = CommentXMLParser()
            let parser = XMLParser(data: data); parser.shouldResolveExternalEntities = false; parser.delegate = delegate
            guard parser.parse() else { throw DanmakuError.invalidFile }
            values = delegate.values
        } else {
            struct Entry: Decodable { let p: String?; let m: String? }
            struct Response: Decodable { let comments: [Entry] }
            let result = try JSONDecoder().decode(Response.self, from: data)
            values = result.comments.prefix(100_000).compactMap { entry in
                guard let parameters = entry.p, let message = entry.m else { return nil }
                let fields = parameters.split(separator: ",", omittingEmptySubsequences: false)
                guard fields.count >= 3, let time = Double(fields[0]), let mode = Int(fields[1]),
                      let color = UInt32(fields[2]) else { return nil }
                return validated(time: time, text: message, color: color, mode: mode)
            }
        }
        var seen = Set<String>()
        return values.filter { seen.insert("\(Int($0.time * 10))|\($0.mode.rawValue)|\($0.text)").inserted }
            .sorted { $0.time < $1.time }
    }
    static func validated(time: Double, text: String, color: UInt32, mode: Int) -> DanmakuComment? {
        guard time.isFinite, time >= 0, time <= 7 * 24 * 3600,
              let mode = DanmakuComment.Mode(rawValue: mode) else { return nil }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        guard !clean.isEmpty, clean.count <= 200 else { return nil }
        return .init(time: time, text: clean, color: color & 0xFFFFFF, mode: mode)
    }
    private final class CommentXMLParser: NSObject, XMLParserDelegate {
        var values: [DanmakuComment] = []
        var fields: [Substring] = []
        var text = ""
        var active = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String:String]) {
            if name == "d", values.count < 100_000 { fields = (attributes["p"] ?? "").split(separator: ",", omittingEmptySubsequences: false); text = ""; active = true }
        }
        func parser(_ parser: XMLParser, foundCharacters value: String) { if active, text.count < 1024 { text += value } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard name == "d", active else { return }; active = false
            guard fields.count >= 4, let time = Double(fields[0]), let mode = Int(fields[1]), let color = UInt32(fields[3]),
                  let comment = DanmakuParser.validated(time: time, text: text, color: color, mode: mode) else { return }
            values.append(comment)
        }
    }
}

struct CustomDanmakuServer: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name = ""
    var address = ""
    var enabled = true
    var displayName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    func endpoint() throws -> DandanplayClient.Server {
        guard !displayName.isEmpty else { throw DanmakuError.invalidServer }
        return try .custom(id: id.uuidString, name: displayName, address: address)
    }
}

enum CustomDanmakuServers {
    static let key = "lucent.danmaku.customServers"
    static func decode(_ data: Data) -> [CustomDanmakuServer] {
        (try? JSONDecoder().decode([CustomDanmakuServer].self, from: data)) ?? []
    }
    static func available(_ data: Data) -> [DandanplayClient.Server] {
        decode(data).filter(\.enabled).compactMap { try? $0.endpoint() }
    }
}

enum DanmakuError: LocalizedError {
    case credentials, request(Int), invalidFile, noComments, invalidServer, invalidResponse
    static func message(for error: Error) -> String {
        if let error = error as? URLError {
            if error.code == .appTransportSecurityRequiresSecureConnection {
                return "系统阻止了此 HTTP 连接，请使用 HTTPS 地址。"
            }
            return "连接失败，请检查服务器地址和网络。"
        }
        return error.localizedDescription
    }
    var errorDescription: String? {
        switch self {
        case .credentials: "弹弹play 官方源未配置，请配置自定义弹幕服务器。"
        case .request(429): "弹幕源请求过于频繁（429），请稍后再试。"
        case .request(let code): "弹幕请求失败（\(code)），请检查服务授权或稍后再试。"
        case .invalidFile: "弹幕文件无效或超过 15 MB，支持弹弹play JSON 和 Bilibili XML。"
        case .noComments: "没有可显示的弹幕。"
        case .invalidServer: "请输入名称和有效的 HTTP 或 HTTPS API 地址。"
        case .invalidResponse: "服务器未返回兼容弹弹play协议的数据，请检查 API 地址。"
        }
    }
}

/// 弹弹play official API credentials are a build-time configuration item, not a
/// user-facing setting. Fill them in here before enabling the official source.
enum DandanplayCredentials {
    static let appID = ""
    static let appSecret = ""
    static var isConfigured: Bool { !appID.isEmpty && !appSecret.isEmpty }
}

enum DandanplayClient {
    struct Server: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let baseURL: URL
        var isOfficial: Bool { id == "official" }
        static let official = Server(id: "official", name: "弹弹play", baseURL: URL(string: "https://api.dandanplay.net/api/v2")!)
        static func custom(id: String, name: String, address: String) throws -> Server {
            let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard var components = URLComponents(string: text),
                  ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
                  let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil, components.fragment == nil else { throw DanmakuError.invalidServer }
            components.scheme = components.scheme?.lowercased()
            var path = components.percentEncodedPath
            while path.hasSuffix("/") { path.removeLast() }
            if !path.hasSuffix("/api/v2") { path += "/api/v2" }
            components.percentEncodedPath = path
            guard let url = components.url else { throw DanmakuError.invalidServer }
            return Server(id: "custom:" + id, name: name, baseURL: url)
        }
    }
    struct Episode: Identifiable, Sendable {
        let id: Int64
        let anime: String
        let title: String
        var server: Server = .official
    }
    private struct SearchResponse: Decodable {
        struct Anime: Decodable {
            struct Episode: Decodable { let episodeId: Int64; let episodeTitle: String? }
            let animeTitle: String?; let episodes: [Episode]?
        }
        let animes: [Anime]
    }
    static func exactMatch(for item: MediaItem, server: Server, preferredTitle: String?) async throws -> Episode? {
        func normalized(_ title: String) -> String {
            title.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                .filter { $0.isLetter || $0.isNumber }
        }
        let suffix = #"\s*[（(][0-9]{4}[）)]\s*(?:【[^】]+】\s*)?(?:from\s+[a-z0-9_-]+)?\s*$"#
        let title = item.metadata?.localizedTitle ?? item.title
        if case .episode(let series, let season, let number, let name) = item.identity {
            guard season >= 0, number > 0 else { return nil }
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.numberStyle = .spellOut
            let spelledSeason = formatter.string(from: NSNumber(value: season)) ?? String(season)
            var seasonTitles = ["\(series) 第\(spelledSeason)季", "\(series) 第\(season)季", "\(series) Season \(season)", "\(series) S\(season)", "\(series) S\(String(format: "%02d", season))"]
            if season == 0 {
                seasonTitles.insert(contentsOf: ["\(series) 特别篇", "\(series) 特別篇", "\(series) Specials", "\(series) Special", "\(series) SP"], at: 0)
            }
            let titles = Set((seasonTitles + (season == 1 ? [series] : [])).map(normalized))
            let episodeName = name.map(normalized)
            func matchesEpisode(_ candidate: Episode) -> Bool {
                let label = candidate.title.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                    .replacingOccurrences(of: #"^\s*(?:【[^】]+】\s*|\[[^\]]+\]\s*)+"#, with: "", options: .regularExpression)
                let seriesPrefix = normalized(candidate.anime.replacingOccurrences(of: suffix, with: "", options: [.regularExpression, .caseInsensitive]))
                let compactLabel = normalized(label)
                if titles.contains(seriesPrefix) || candidate.anime == preferredTitle {
                    let numbered = #"第\s*0*\#(number)\s*[集话話回]"#
                    if label.range(of: numbered, options: .regularExpression) != nil { return true }
                }
                if normalized(candidate.anime) == normalized(preferredTitle ?? ""), !candidate.anime.isEmpty,
                   compactLabel.hasSuffix("第" + String(number) + "集") { return true }
                if titles.contains(seriesPrefix) {
                    for prefix in [seriesPrefix, normalized(series)] where compactLabel.hasPrefix(prefix) {
                        if compactLabel.dropFirst(prefix.count).range(of: #"^第0*\#(number)[集话話回]"#, options: .regularExpression) != nil {
                            return true
                        }
                    }
                }
                let pattern = #"^\s*(?:第\s*0*\#(number)\s*[集话話回]|s0*\#(season)e0*\#(number)|(?:(?:episode|ep|e)[ ._-]*)?0*\#(number))(?=$|[^0-9a-z.]|\.(?![0-9]))"#
                if label.range(of: pattern, options: .regularExpression) != nil { return true }
                // Accept a title-only result when the episode name matches exactly.
                return episodeName == normalized(label) && episodeName?.isEmpty == false
            }
            let query = season == 1 ? series : seasonTitles[0]
            var results: [Episode]
            do { results = try await search(query, episode: number, server: server) }
            catch DanmakuError.request(400) { results = [] }
            catch DanmakuError.request(404) { results = [] }
            if results.isEmpty, season != 1 {
                results = try await search(season == 0 ? series : seasonTitles[1], episode: number, server: server)
            }
            var episodes = results.filter(matchesEpisode)
            if episodes.isEmpty, number > 0 {
                // Some compatible endpoints interpret the episode filter as a literal title.
                let all = try await search(query, server: server)
                episodes = all.filter(matchesEpisode)
            }
            if let preferredTitle,
               let preferred = episodes.first(where: { normalized($0.anime) == normalized(preferredTitle) }) {
                return preferred
            }
            let exact = episodes.filter { titles.contains(normalized($0.anime)) }
            if exact.count == 1 { return exact.first }
            // Providers frequently offer the same episode from several sites.
            // Only resolve duplicates when their episode labels agree on the number.
            if exact.count > 1 {
                return exact.first { candidate in
                    candidate.title.range(of: #"第\s*0*\#(number)\s*[集话話回]"#, options: .regularExpression) != nil
                }
            }

            // Aggregators append release year, category and upstream provider to the series title.
            return episodes.first { candidate in
                let name = candidate.anime.replacingOccurrences(of: suffix, with: "", options: [.regularExpression, .caseInsensitive])
                return titles.contains(normalized(name))
            }
        }
        guard case .movie(let releaseYear) = item.identity, !normalized(title).isEmpty else { return nil }
        let results = try await search(title, tmdbID: item.metadata?.providerID, movie: true, server: server)
        let matches = results.filter { normalized($0.anime) == normalized(title) }
        if matches.count == 1 { return matches.first }
        let year = item.metadata?.year ?? releaseYear
        let qualified = results.filter { candidate in
            guard let range = candidate.anime.range(of: suffix, options: [.regularExpression, .caseInsensitive]),
                  normalized(String(candidate.anime[..<range.lowerBound])) == normalized(title) else { return false }
            let qualifier = candidate.anime[range]
            let resultYear = qualifier.range(of: "[0-9]{4}", options: .regularExpression).flatMap { Int(qualifier[$0]) }
            return year == nil || resultYear == year
        }
        let features = qualified.filter { candidate in
            let label = normalized(candidate.title)
            let filmEntry = candidate.anime.range(of: #"【[^】]*(?:电影|劇場版|剧场版)】"#, options: .regularExpression) != nil
                && label.range(of: #"^[a-z0-9]*第0*1[集话話]$"#, options: .regularExpression) != nil
            return !["普通话", "国语", "配音版", "预告", "花絮", "片段"].contains(where: label.contains)
                && (label.contains(normalized(title)) || label.hasSuffix("正片") || filmEntry)
        }
        return features.first { normalized($0.title).contains("原声版") } ?? features.first
    }

    static func signature(appID: String, secret: String, timestamp: String, path: String) -> String {
        Data(SHA256.hash(data: Data((appID + timestamp + path + secret).utf8))).base64EncodedString()
    }
    static func search(_ query: String, tmdbID: Int? = nil, movie: Bool = false, episode: Int? = nil, server: Server = .official) async throws -> [Episode] {
        var parameters: [URLQueryItem] = [.init(name: "v2", value: "true")]
        if let tmdbID, server.isOfficial {
            parameters += [.init(name: "tmdbId", value: String(tmdbID)), .init(name: "tmdbIdType", value: movie ? "1" : "0")]
        } else { parameters.append(.init(name: "anime", value: query)) }
        if let episode, episode > 0 { parameters.append(.init(name: "episode", value: String(episode))) }
        let data = try await fetch(path: "search/episodes", parameters: parameters, server: server)
        return try decodeSearch(data, server: server)
    }
    static func decodeSearch(_ data: Data, server: Server) throws -> [Episode] {
        guard let response = try? JSONDecoder().decode(SearchResponse.self, from: data) else { throw DanmakuError.invalidResponse }
        var seen = Set<Int64>()
        return response.animes.flatMap { anime in
            (anime.episodes ?? []).compactMap { value -> Episode? in
                guard value.episodeId > 0, seen.insert(value.episodeId).inserted else { return nil }
                return Episode(id: value.episodeId, anime: anime.animeTitle ?? "", title: value.episodeTitle ?? "未命名剧集", server: server)
            }
        }
    }
    static let cacheLifetime: TimeInterval = 24 * 3600

    private struct StoredEpisode: Codable, Sendable {
        let id: Int64
        let title: String
    }

    static func episodeListURL(server: Server, anime: String) -> URL {
        let key = [server.id, server.baseURL.absoluteString, anime].joined(separator: "\u{0}")
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheURL("Series").appendingPathComponent(hash + ".json")
    }

    static func cachedEpisodes(server: Server, anime: String) -> (episodes: [Episode], fresh: Bool)? {
        let url = episodeListURL(server: server, anime: anime)
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              let data = try? Data(contentsOf: url),
              let rows = try? JSONDecoder().decode([StoredEpisode].self, from: data), !rows.isEmpty else { return nil }
        let age = Date().timeIntervalSince(date)
        return (rows.map { Episode(id: $0.id, anime: anime, title: $0.title, server: server) },
                age >= 0 && age < cacheLifetime)
    }

    static func saveEpisodes(_ episodes: [Episode], server: Server, anime: String) {
        let rows = episodes.filter { $0.server == server && $0.anime == anime }
            .map { StoredEpisode(id: $0.id, title: $0.title) }
        guard !rows.isEmpty, let data = try? JSONEncoder().encode(rows) else { return }
        DanmakuCache.store(data, at: episodeListURL(server: server, anime: anime))
    }

    static func comments(episodeID: Int64, server: Server = .official) async throws -> Data {
        let cache = commentsCacheURL(episodeID: episodeID, server: server)
        if let date = try? cache.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           Date().timeIntervalSince(date) < cacheLifetime, let data = try? Data(contentsOf: cache),
           (try? DanmakuParser.parse(data).isEmpty) == false { return data }
        let path = "comment/\(episodeID)"
        let data: Data
        do {
            let primary = try await fetch(path: path, parameters: [.init(name: "withRelated", value: "true"), .init(name: "format", value: "json")], server: server)
            guard !(try DanmakuParser.parse(primary)).isEmpty else { throw DanmakuError.noComments }
            data = primary
        } catch {
            try Task.checkCancellation()
            guard !server.isOfficial else { throw error }
            if case DanmakuError.request(let code) = error, ![400, 406, 415, 422].contains(code) { throw error }
            if error is URLError { throw error }
            let alternate = try await fetch(path: path, parameters: [.init(name: "withRelated", value: "false"), .init(name: "format", value: "xml")], server: server)
            guard !(try DanmakuParser.parse(alternate)).isEmpty else { throw DanmakuError.noComments }
            data = alternate
        }
        if DanmakuCache.store(data, at: cache) { trimCache(keeping: cache) }
        return data
    }
    private static func trimCache(keeping current: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: current.deletingLastPathComponent(),
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        let entries = files.filter { $0.pathExtension == "json" }.compactMap { url -> (URL, Int, Date)? in
            guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (url, info.fileSize ?? 0, info.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var bytes = entries.reduce(0) { $0 + $1.1 }
        for (url, size, date) in entries where url != current {
            if bytes > 100 * 1024 * 1024 || Date().timeIntervalSince(date) > cacheLifetime {
                if (try? FileManager.default.removeItem(at: url)) != nil { bytes -= size }
            }
        }
    }
    static func cacheURL(_ name: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Danmaku", isDirectory: true).appendingPathComponent(name)
    }
    static func commentsCacheURL(episodeID: Int64, server: Server) -> URL {
        let scope = SHA256.hash(data: Data(server.baseURL.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheURL("\(scope)-episode-\(episodeID).json")
    }
    static func makeRequest(path: String, parameters: [URLQueryItem], server: Server,
                            appID: String? = nil, secret: String? = nil,
                            timestamp: String = String(Int(Date().timeIntervalSince1970))) throws -> URLRequest {
        guard var components = URLComponents(url: server.baseURL, resolvingAgainstBaseURL: false) else { throw DanmakuError.invalidServer }
        components.percentEncodedPath += "/" + path
        let names = Set(parameters.map(\.name))
        components.queryItems = (components.queryItems ?? []).filter { !names.contains($0.name) } + parameters
        guard let url = components.url else { throw DanmakuError.invalidServer }
        var request = URLRequest(url: url); request.timeoutInterval = 25
        if server.isOfficial {
            guard let appID, !appID.isEmpty, let secret, !secret.isEmpty else { throw DanmakuError.credentials }
            request.setValue(appID, forHTTPHeaderField: "X-AppId")
            request.setValue(timestamp, forHTTPHeaderField: "X-Timestamp")
            request.setValue(signature(appID: appID, secret: secret, timestamp: timestamp, path: components.path), forHTTPHeaderField: "X-Signature")
        }
        return request
    }
    private static func fetch(path: String, parameters: [URLQueryItem], server: Server) async throws -> Data {
        // Never forward official credentials to a user-defined endpoint.
        let appID = server.isOfficial ? DandanplayCredentials.appID : nil
        let secret = server.isOfficial ? DandanplayCredentials.appSecret : nil
        var request = try makeRequest(path: path, parameters: parameters, server: server, appID: appID, secret: secret)
        request.setValue("Lucent/1.0", forHTTPHeaderField: "User-Agent")
        // Strip signing headers when the provider redirects comment bodies to its CDN.
        let delegate = DandanRedirectDelegate(origin: server.baseURL)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DanmakuError.request(0) }
        guard http.statusCode == 200 else { throw DanmakuError.request(http.statusCode) }
        guard data.count <= DanmakuParser.maximumBytes else { throw DanmakuError.invalidFile }
        if let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any], body["success"] as? Bool == false {
            throw DanmakuError.request(body["errorCode"] as? Int ?? -1)
        }
        return data
    }
}

final class DandanRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let origin: URL
    init(origin: URL) { self.origin = origin }
    func redirectedRequest(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url, ["http", "https"].contains(url.scheme ?? ""),
              !(origin.scheme == "https" && url.scheme != "https") else { return nil }
        var safe = request
        func port(_ url: URL) -> Int { url.port ?? (url.scheme == "https" ? 443 : 80) }
        if url.host != origin.host || url.scheme != origin.scheme || port(url) != port(origin) {
            for key in ["X-AppId", "X-AppSecret", "X-Timestamp", "X-Signature", "Authorization", "Cookie"] {
                safe.setValue(nil, forHTTPHeaderField: key)
            }
        }
        return safe
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(redirectedRequest(request))
    }
}
