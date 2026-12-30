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
        guard certificate != nil else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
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
        let certificate: Data
    }
    static let shared: Self = {
        if Bundle.main.object(forInfoDictionaryKey: "LucentEnvironment") as? String == "staging" {
            let host = Bundle.main.object(forInfoDictionaryKey: "LucentStagingHost") as? String
            return Self(base: stagingURL(host))
        }
        #if os(macOS) || targetEnvironment(simulator)
        return Self(base: URL(string: "http://127.0.0.1:8787"))
        #else
        guard let url = Bundle.main.url(forResource: "connection", withExtension: "json", subdirectory: "ServerConfig"),
              let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(Pairing.self, from: data) else { return Self(base: nil) }
        return Self(base: URL(string: "https://"+config.host+":8788"), pairing: config)
        #endif
    }()

    static func stagingURL(_ host: String?) -> URL? {
        guard let host, host.contains("."), host.count <= 253,
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  (1...63).contains($0.count) && $0.first != "-" && $0.last != "-" &&
                  $0.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
              }) else { return nil }
        return URL(string: "https://" + host.lowercased())
    }

    private let base: URL?
    private let device: SubtitleDevice?
    init(base: URL?, pairing: Pairing? = nil, configuration: URLSessionConfiguration = .ephemeral) {
        self.base = base
        configuration.timeoutIntervalForResource = 25
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: SubtitleTransport(pairing?.certificate), delegateQueue: nil)
        device = base.map { SubtitleDevice(base: $0, session: session) }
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
        guard let device else { throw URLError(.badURL) }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await device.get(url) }
        catch let error as SubtitleDevice.AuthError { throw error }
        catch { throw Failure("无法连接 LucentServer，请检查网络与服务地址。") }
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

#if os(iOS)
import DeviceCheck
#endif

private actor SubtitleDevice {
    struct Tokens: Decodable, Sendable {
        let access: String
        let refresh: String
        let expiresIn: Int
    }
    struct Challenge: Decodable {
        let challenge: String
        let attest: Bool
    }
    struct State: Codable {
        let key: Data
        var refresh: String?
    }
    enum AuthError: LocalizedError {
        case denied, limited, unsupported, storage
        case pending(String), rejected
        var errorDescription: String? {
            switch self {
            case .pending(let code): "设备待审批（\(code)），管理员批准后请重试。"
            case .rejected: "设备申请已被拒绝或授权已撤销，请联系管理员。"
            case .denied: "设备认证失败，请检查设备时间及授权状态。"
            case .limited: "请求过于频繁，请稍后重试。"
            case .unsupported: "此服务要求 Apple App Attest，当前设备或签名不支持。"
            case .storage: "无法访问字幕服务的设备凭据。"
            }
        }
    }

    let base: URL
    let session: URLSession
    private var current: (String, Date)?
    private var pending: Task<String, Error>?
    private var state: State?
    private var transientOnly = false

    init(base: URL, session: URLSession) {
        self.base = base
        self.session = session
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Lucent.SubtitleDevice.v1",
         kSecAttrAccount as String: base.absoluteString,
         kSecUseDataProtectionKeychain as String: true]
    }

    private func load() throws -> State {
        if let state { return state }
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            let saved = try JSONDecoder().decode(State.self, from: data)
            state = saved
            return saved
        }
        #if os(macOS)
        if status == errSecMissingEntitlement {
            transientOnly = true
            let transient = State(key: P256.Signing.PrivateKey().rawRepresentation)
            state = transient
            return transient
        }
        #endif
        guard status == errSecItemNotFound else { throw AuthError.storage }
        let fresh = State(key: P256.Signing.PrivateKey().rawRepresentation)
        var entry = query
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        entry[kSecValueData as String] = try JSONEncoder().encode(fresh)
        let added = SecItemAdd(entry as CFDictionary, nil)
        #if os(macOS)
        transientOnly = added == errSecMissingEntitlement
        #endif
        guard added == errSecSuccess || transientOnly else { throw AuthError.storage }
        state = fresh
        return fresh
    }

    private func post<T: Decodable>(_ action: String, _ body: [String:String]) async throws -> T {
        var request = URLRequest(url: base.appendingPathComponent("v1/auth/" + action))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data,response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try JSONDecoder().decode(T.self, from: data)
        case 401: throw URLError(.userAuthenticationRequired)
        case 403:
            let reason = try? JSONDecoder().decode([String:String].self, from: data)
            if reason?["error"] == "pending", let id = reason?["id"] {
                throw AuthError.pending(String(id.prefix(12)))
            }
            if let code = reason?["error"], ["rejected", "revoked"].contains(code) {
                throw AuthError.rejected
            }
            throw AuthError.denied
        case 429: throw AuthError.limited
        default: throw AuthError.denied
        }
    }

    private func sign(_ text: String) throws -> String {
        let key = try P256.Signing.PrivateKey(rawRepresentation: load().key)
        return try key.signature(for: Data(text.utf8)).derRepresentation.base64EncodedString()
    }

    private func register() async throws -> Tokens {
        let challenge: Challenge = try await post("challenge", [:])
        let key = try P256.Signing.PrivateKey(rawRepresentation: load().key).publicKey.derRepresentation.base64EncodedString()
        let proof = ["lucent-register-v1", challenge.challenge, key].joined(separator: "\n")
        var body = ["challenge": challenge.challenge, "key": key, "signature": try sign(proof)]
        if challenge.attest {
            #if os(iOS) && !targetEnvironment(simulator)
            let service = DCAppAttestService.shared
            guard service.isSupported else { throw AuthError.unsupported }
            let id = try await service.generateKey()
            let hash = Data(SHA256.hash(data: Data(proof.utf8)))
            let evidence = try await service.attestKey(id, clientDataHash: hash)
            body["attestation"] = evidence.base64EncodedString()
            body["keyId"] = id
            #else
            throw AuthError.unsupported
            #endif
        }
        return try await post("register", body)
    }

    private func renew() async throws -> String {
        var saved = try load()
        let tokens: Tokens
        if let refresh = saved.refresh {
            do {
                tokens = try await post("refresh", ["refresh": refresh, "signature": try sign("lucent-refresh-v1\n" + refresh)])
            } catch URLError.userAuthenticationRequired {
                tokens = try await register()
            }
        } else {
            tokens = try await register()
        }
        saved.refresh = tokens.refresh
        if !transientOnly {
            let update = [kSecValueData as String: try JSONEncoder().encode(saved)]
            guard SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecSuccess else { throw AuthError.storage }
        }
        state = saved
        current = (tokens.access, Date().addingTimeInterval(Double(tokens.expiresIn)-30))
        return tokens.access
    }

    private func access() async throws -> String {
        if let current, current.1 > Date() { return current.0 }
        if let pending { return try await pending.value }
        let task = Task { try await self.renew() }
        pending = task
        defer { pending = nil }
        return try await task.value
    }

    func get(_ url: URL) async throws -> (Data, URLResponse) {
        for attempt in 0...1 {
            let token = try await access()
            let time = String(Int(Date().timeIntervalSince1970))
            let nonce = SHA256.hash(data: Data(UUID().uuidString.utf8)).map { String(format: "%02x", $0) }.joined()
            let path = url.path(percentEncoded: true) + (url.query(percentEncoded: true).map { "?" + $0 } ?? "")
            let proof = ["lucent-v1","GET",path,token,time,nonce].joined(separator: "\n")
            var request = URLRequest(url: url)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.setValue(time, forHTTPHeaderField: "X-Lucent-Time")
            request.setValue(nonce, forHTTPHeaderField: "X-Lucent-Nonce")
            request.setValue(try sign(proof), forHTTPHeaderField: "X-Lucent-Signature")
            let result = try await session.data(for: request)
            if (result.1 as? HTTPURLResponse)?.statusCode != 401 { return result }
            if current?.0 == token { current = nil }
            if attempt == 1 { throw AuthError.denied }
        }
        throw AuthError.denied
    }
}

enum IntroLookupError: Error {
    case noSubmissions, unknownEpisode, unknownMedia
    case unavailable(Int)
    case bothFailed(String, String)

    static func summary(_ error: Error) -> String {
        if case IntroLookupError.unavailable(let status) = error { return "HTTP " + String(status) }
        if let network = error as? URLError { return network.code == .timedOut ? "超时" : "网络错误" }
        if error is DecodingError { return "数据解析失败" }
        if let failure = error as? LocalizedError, let message = failure.errorDescription { return message }
        return "请求失败"
    }

    var isMissing: Bool {
        switch self {
        case .unavailable, .bothFailed: return false
        default: return true
        }
    }
}

extension LucentSubtitleClient {
    func introDB(id: String, number: String, season: Int?, episode: Int?, duration: Double) async throws -> IntroDBResponse {
        var params = [URLQueryItem(name: id, value: number)]
        if let season, let episode {
            params.append(.init(name: "season", value: String(season)))
            params.append(.init(name: "episode", value: String(episode)))
        }
        if duration > 0 && duration <= 86400 {
            params.append(.init(name: "duration_ms", value: String(Int(duration.rounded()) * 1000)))
        }
        func direct(_ query: [URLQueryItem]) async throws -> IntroDBResponse {
            try Task.checkCancellation()
            var endpoint = URLComponents(string: "https://api.theintrodb.org/v4/media")
            endpoint?.queryItems = query
            guard let url = endpoint?.url else { throw URLError(.badURL) }
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 {
                let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                switch body?["code"] as? String {
                case "no_submissions": throw IntroLookupError.noSubmissions
                case "episode_not_found": throw IntroLookupError.unknownEpisode
                case "media_not_found": throw IntroLookupError.unknownMedia
                default: break
                }
            }
            guard status == 200 else { throw IntroLookupError.unavailable(status) }
            return try JSONDecoder().decode(IntroDBMedia.self, from: data).normalized()
        }
        do {
            do {
                return try await direct(params)
            } catch IntroLookupError.unavailable(500) where params.contains(where: { $0.name == "duration_ms" }) {
                return try await direct(params.filter { $0.name != "duration_ms" })
            }
        } catch let lookup as IntroLookupError where lookup.isMissing {
            throw lookup
        } catch {
            try Task.checkCancellation()
            let directError = error
            let data: Data
            do { (data, _) = try await fetch("/v1/segments", params: params) }
            catch {
                try Task.checkCancellation()
                throw IntroLookupError.bothFailed(IntroLookupError.summary(directError), IntroLookupError.summary(error))
            }
            return try JSONDecoder().decode(IntroDBResponse.self, from: data)
        }
    }
}

private struct IntroDBMedia: Decodable {
    struct Window: Decodable {
        let start_ms: Double?
        let end_ms: Double?
    }
    let intro: [Window]?
    let credits: [Window]?

    func normalized() throws -> IntroDBResponse {
        guard intro != nil || credits != nil else { throw URLError(.cannotParseResponse) }
        return IntroDBResponse(
            intro: (intro ?? []).map { .init(start_ms: $0.start_ms ?? 0, end_ms: $0.end_ms) },
            credits: (credits ?? []).compactMap { window in
                guard let start = window.start_ms else { return nil }
                return .init(start_ms: start, end_ms: window.end_ms)
            }
        )
    }
}
