import Foundation
import Security
import CryptoKit

private final class SubtitleTransport: NSObject, URLSessionTaskDelegate {
    let certificate: Data?
    init(_ certificate: Data?) { self.certificate = certificate }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust, let certificate,
              let leaf = SecCertificateCreateWithData(nil, certificate as CFData),
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil),
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let actual = chain.first, SecCertificateCopyData(actual) as Data == certificate else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

struct LucentSubtitleClient: Sendable {
    struct Match: Decodable, Identifiable, Sendable {
        let id: String
        let title: String
        let language: String?
        let source: String
        let download: String?
        var summary: String {
            let label = ["thunder":"迅雷影音", "shooter":"射手", "assrt":"ASSRT", "local":"本地",
                         "subdl":"SubDL", "opensubtitles":"OpenSubtitles"][source] ?? source
            return [label, language].compactMap { $0 }.joined(separator: " · ")
        }
    }

    struct Results: Decodable, Sendable {
        struct Provider: Decodable, Sendable { let state: String }
        let providers: [Provider]
        var items: [Match]
        var notice: String? {
            let failed = providers.filter { ["failed","limited"].contains($0.state) }
            return !failed.isEmpty && items.isEmpty ? "部分字幕源暂不可用，其他来源未找到匹配字幕。" : nil
        }
    }

    struct Pairing: Decodable, Sendable {
        let host: String
        let token: String
        let certificate: Data
    }
    static let shared: Self = {
        #if os(macOS) || targetEnvironment(simulator)
        return Self(base: URL(string: "http://127.0.0.1:8787"))
        #else
        guard let url = Bundle.main.url(forResource: "connection", withExtension: "json", subdirectory: "ServerConfig"),
              let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(Pairing.self, from: data) else { return Self(base: nil) }
        return Self(base: URL(string: "https://"+config.host+":8788"), pairing: config)
        #endif
    }()

    private let base: URL?
    private let token: String?
    private let session: URLSession
    init(base: URL?, pairing: Pairing? = nil, configuration: URLSessionConfiguration = .ephemeral) {
        self.base = base
        token = pairing?.token
        configuration.timeoutIntervalForResource = 25
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: SubtitleTransport(pairing?.certificate), delegateQueue: nil)
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private func fetch(_ path: String, params: [URLQueryItem] = []) async throws -> (Data, HTTPURLResponse) {
        guard let base, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw Failure("当前构建未连接 LucentServer。")
        }
        parts.path = path
        parts.queryItems = params.isEmpty ? nil : params
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        if let token { request.setValue("Bearer "+token, forHTTPHeaderField: "Authorization") }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { throw Failure("无法连接 LucentServer，请确认 Mac 上的服务已启动且设备位于同一局域网。") }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 200: return (data, http)
        case 403: throw Failure("LucentServer 设备授权已失效。")
        case 410: throw Failure("字幕链接已过期，请重新搜索。")
        case 422: throw Failure("字幕包中没有对应剧集。")
        case 429: throw Failure("请求过于频繁，请稍后重试。")
        default: throw Failure("字幕服务请求失败（\(http.statusCode)）。")
        }
    }

    func search(item: MediaItem, query: String, language: String, videoURL: URL?) async throws -> Results {
        var params = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "language", value: language)]
        if case .episode(_, let season, let episode, _) = item.identity {
            params.append(.init(name: "season", value: String(season)))
            params.append(.init(name: "episode", value: String(episode)))
        }
        if [item.title, item.identity?.seriesName, item.metadata?.localizedTitle].contains(query) {
            if let id = item.metadata?.providerID, id > 0 { params.append(.init(name: "tmdb", value: String(id))) }
            if let year = item.metadata?.year { params.append(.init(name: "year", value: String(year))) }
            if let videoURL {
                let tags = videoURL.lastPathComponent.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { ["2160p","1080p","720p","bluray","remux","webrip","hdr","x264","x265"].contains($0) }
                if !tags.isEmpty { params.append(.init(name: "release", value: tags.prefix(10).joined(separator: "."))) }
                if let hash = await Self.fingerprint(videoURL) { params.append(.init(name: "shooterHash", value: hash)) }
            }
        }
        let (data, _) = try await fetch("/v1/subtitles", params: params)
        var results = try JSONDecoder().decode(Results.self, from: data)
        results.items.removeAll { $0.download == nil }
        return results
    }

    func download(_ match: Match) async throws -> (Data, String) {
        let path = "/v1/subtitles/"+match.id+"/download"
        guard UUID(uuidString: match.id) != nil, match.download == path else { throw URLError(.badURL) }
        let (data, response) = try await fetch(path)
        let name = response.suggestedFilename ?? ""
        guard data.count <= 5_000_000, !data.isEmpty, ["srt","vtt","ssa","ass"].contains((name as NSString).pathExtension.lowercased()) else {
            throw Failure("字幕格式无效或超过 5 MB。")
        }
        return (data, name)
    }

    private static func fingerprint(_ url: URL) async -> String? {
        guard !["m3u8","mpd","m3u"].contains(url.pathExtension.lowercased()) else { return nil }
        let cancellation = RangeCancellation()
        let timer = Task {
            do { try await Task.sleep(for: .seconds(3)); cancellation.cancel() } catch {}
        }
        defer { timer.cancel() }
        return await Task.detached(priority: .utility) { () -> String? in
            try? RangeCancellation.$current.withValue(cancellation) {
                let file = url.isFileURL ? try FileHandle(forReadingFrom: url) : nil
                defer { try? file?.close() }
                func block(_ offset: UInt64) throws -> (Data, UInt64) {
                    try cancellation.check()
                    if let file {
                        let size = try file.seekToEnd()
                        try file.seek(toOffset: offset)
                        return (try file.read(upToCount: 4096) ?? Data(), size)
                    }
                    let result = try HTTPRangeReader.read(url: url, headers: [:], offset: offset, length: 4096)
                    return (result.data, result.totalSize)
                }
                let (first, size) = try block(4096)
                guard size >= 12288, first.count == 4096 else { return nil }
                var parts = [first]
                for offset in [size / 3 * 2, size / 3, size - 8192] {
                    let (data, total) = try block(offset)
                    guard total == size, data.count == 4096 else { return nil }
                    parts.append(data)
                }
                return parts.map { Insecure.MD5.hash(data: $0).map { String(format: "%02x", $0) }.joined() }.joined(separator: ";")
            }
        }.value
    }
}
