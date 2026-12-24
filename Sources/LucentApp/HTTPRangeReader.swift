import Foundation

// Synchronous adapters run on a dispatch queue, outside Swift task cancellation.
// Bind the current URLSession task only for the lifetime of this range read.
final class RangeCancellation: @unchecked Sendable {
    @TaskLocal static var current: RangeCancellation?
    private(set) var usedHTTP = false
    var onVideoBytes: (@Sendable (Int) -> Void)?
    private let lock = NSLock()
    private var cancelled = false
    private var task: URLSessionTask?

    func cancel() {
        let active = lock.withLock { cancelled = true; return task }
        active?.cancel()
    }

    func check() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    func bind(_ value: URLSessionTask?) {
        if value != nil { usedHTTP = true }
        let stop = lock.withLock { task = value; return cancelled }
        if stop { value?.cancel() }
    }
}

enum HTTPRangeReader {
    private static let signedRedirects = SignedRedirectCache()

    static func read(url: URL, headers: [String: String], offset: UInt64,
                     length: Int) throws -> SMBScanner.RangeResult {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return try read(request: request, offset: offset, length: length)
    }

    static func read(request original: URLRequest, offset: UInt64,
                     length: Int) throws -> SMBScanner.RangeResult {
        guard length > 0, length <= 4 * 1_048_576,
              offset <= UInt64.max - UInt64(length), let url = original.url else {
            throw HTTPRangeError.invalidRange
        }
        var request = original
        request.timeoutInterval = 20
        let range = "bytes=\(offset)-\(offset + UInt64(length) - 1)"
        request.setValue(range, forHTTPHeaderField: "Range")
        // 115 signs its CDN redirects for the client's User-Agent. Keep a stable
        // value on the Emby request and every redirected range request.
        let userAgent = request.value(forHTTPHeaderField: "User-Agent") ?? "Python-urllib/3.9"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let redirectKey = url.absoluteString + "|" +
            (request.value(forHTTPHeaderField: "X-Emby-Token") ?? "")
        if let cachedURL = signedRedirects.url(for: redirectKey) {
            var cachedRequest = URLRequest(url: cachedURL)
            cachedRequest.timeoutInterval = request.timeoutInterval
            cachedRequest.setValue(range, forHTTPHeaderField: "Range")
            cachedRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let cachedDelegate = LimitedRangeDelegate(maximumBytes: length, originalURL: cachedURL,
                                                      range: range, userAgent: userAgent)
            if let result = try? perform(request: cachedRequest, offset: offset, length: length,
                                         delegate: cachedDelegate) {
                return result
            }
            try RangeCancellation.current?.check()
            signedRedirects.remove(redirectKey)
        }
        var lastError: Error = HTTPRangeError.timeout
        // CDN edges can close a TLS connection before the first byte. Each
        // retry asks Emby for a fresh signed redirect through the system's
        // configured network path; bypassing that path breaks some edges.
        for attempt in 0..<3 {
            try RangeCancellation.current?.check()
            let delegate = LimitedRangeDelegate(maximumBytes: length, originalURL: url,
                                                range: range, userAgent: userAgent)
            do {
                let result = try perform(request: request, offset: offset, length: length,
                                         delegate: delegate)
                if let redirect = delegate.signedRedirectURL {
                    signedRedirects.insert(redirect, for: redirectKey)
                }
                return result
            } catch {
                try RangeCancellation.current?.check()
                if let failure = error as? HTTPRangeError {
                    switch failure {
                    case .invalidRange, .unsupported: throw failure
                    case .httpStatus(let code) where [400, 404, 410, 416].contains(code): throw failure
                    default: break
                    }
                }
                lastError = error
                // A signed CDN edge can briefly close TLS while another edge
                // serves the same byte range. Space out fresh Emby redirects.
                if attempt < 2 { Thread.sleep(forTimeInterval: 0.4 * Double(1 << attempt)) }
            }
        }
        throw lastError
    }

    private static func perform(request: URLRequest, offset: UInt64, length: Int,
                                delegate: LimitedRangeDelegate) throws -> SMBScanner.RangeResult {
        let task = RangeHTTPSession.shared.task(request: request, receiver: delegate)
        RangeCancellation.current?.bind(task)
        defer { RangeCancellation.current?.bind(nil) }
        task.resume()
        guard delegate.semaphore.wait(timeout: .now() + 25) == .success else {
            task.cancel()
            throw HTTPRangeError.timeout
        }
        let (data, response, error) = delegate.result
        if let error { throw error }
        guard let response = response as? HTTPURLResponse,
              response.statusCode == 206,
              let range = response.value(forHTTPHeaderField: "Content-Range"),
              let data, !data.isEmpty, data.count <= length,
              let parsed = parseContentRange(range),
              parsed.start == offset,
              parsed.end >= parsed.start,
              parsed.end - parsed.start + 1 == UInt64(data.count),
              parsed.total > parsed.end else { throw HTTPRangeError.unsupported }
        return SMBScanner.RangeResult(data: data, totalSize: parsed.total)
    }

    private static func parseContentRange(_ header: String) -> (start: UInt64, end: UInt64, total: UInt64)? {
        let text = header.trimmingCharacters(in: .whitespaces)
        guard text.lowercased().hasPrefix("bytes ") else { return nil }
        let values = text.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard values.count == 2, let total = UInt64(values[1]) else { return nil }
        let bounds = values[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = UInt64(bounds[0]), let end = UInt64(bounds[1]) else { return nil }
        return (start, end, total)
    }
}

/// One transport keeps TLS connections alive across successive ranges. Each
/// task still has its own bounded buffer, redirect policy and completion gate.
private final class RangeHTTPSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = RangeHTTPSession()
    private let lock = NSLock()
    private var receivers: [Int: LimitedRangeDelegate] = [:]
    private var session: URLSession!

    private override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpMaximumConnectionsPerHost = 4
        #if targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["LUCENT_HTTP_PROXY"],
           let proxy = URLComponents(string: value),
           proxy.scheme == "http", let host = proxy.host, let port = proxy.port {
            configuration.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": host, "HTTPPort": port,
                "HTTPSEnable": 1, "HTTPSProxy": host, "HTTPSPort": port
            ]
        }
        #endif
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    func task(request: URLRequest, receiver: LimitedRangeDelegate) -> URLSessionDataTask {
        let task = session.dataTask(with: request)
        lock.withLock { receivers[task.taskIdentifier] = receiver }
        return task
    }

    private func receiver(_ task: URLSessionTask) -> LimitedRangeDelegate? {
        lock.withLock { receivers[task.taskIdentifier] }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let receiver = receiver(dataTask) else { completionHandler(.cancel); return }
        receiver.urlSession(session, dataTask: dataTask, didReceive: response, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        receiver(dataTask)?.urlSession(session, dataTask: dataTask, didReceive: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let receiver = lock.withLock { receivers.removeValue(forKey: task.taskIdentifier) }
        receiver?.urlSession(session, task: task, didCompleteWithError: error)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let receiver = receiver(task) else { completionHandler(nil); return }
        receiver.urlSession(session, task: task, willPerformHTTPRedirection: response,
                            newRequest: request, completionHandler: completionHandler)
    }
}

private final class SignedRedirectCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (URL, Date)] = [:]

    func url(for key: String) -> URL? {
        lock.withLock {
            guard let entry = entries[key], entry.1 > Date() else {
                entries.removeValue(forKey: key)
                return nil
            }
            return entry.0
        }
    }

    func insert(_ url: URL, for key: String) {
        lock.withLock { entries[key] = (url, Date().addingTimeInterval(30)) }
    }

    func remove(_ key: String) { _ = lock.withLock { entries.removeValue(forKey: key) } }
}

private final class LimitedRangeDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
    private let onVideoBytes = RangeCancellation.current?.onVideoBytes
    private let maximumBytes: Int
    private let originalURL: URL
    private let range: String
    private let userAgent: String
    private var redirectCount = 0
    private(set) var signedRedirectURL: URL?
    private var bytes = Data()
    private var response: URLResponse?
    private var error: Error?

    init(maximumBytes: Int, originalURL: URL, range: String, userAgent: String) {
        self.maximumBytes = maximumBytes
        self.originalURL = originalURL
        self.range = range
        self.userAgent = userAgent
    }

    var result: (Data?, URLResponse?, Error?) { (bytes, response, error) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response
        guard let http = response as? HTTPURLResponse else {
            error = HTTPRangeError.unsupported
            completionHandler(.cancel)
            return
        }
        guard http.statusCode == 206 else {
            error = HTTPRangeError.httpStatus(http.statusCode)
            completionHandler(.cancel)
            return
        }
        guard response.expectedContentLength < 0 || response.expectedContentLength <= Int64(maximumBytes) else {
            error = HTTPRangeError.unsupported
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard bytes.count + data.count <= maximumBytes else {
            dataTask.cancel()
            return
        }
        bytes.append(data)
        onVideoBytes?(data.count)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        self.error = self.error ?? error
        semaphore.signal()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let destination = request.url,
              let scheme = destination.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              redirectCount < 5 else {
            completionHandler(nil)
            return
        }
        redirectCount += 1
        if destination.host?.lowercased().hasSuffix(".115cdn.net") == true {
            signedRedirectURL = destination
        }
        let sameOrigin = destination.scheme?.caseInsensitiveCompare(originalURL.scheme ?? "") == .orderedSame &&
            destination.host?.caseInsensitiveCompare(originalURL.host ?? "") == .orderedSame &&
            destination.port == originalURL.port
        // Remote media servers may redirect static streams to a CDN. Keep the
        // byte range, but never forward the server's authorization to that host.
        guard sameOrigin || scheme == "https" else {
            completionHandler(nil)
            return
        }
        var redirected = request
        if !sameOrigin {
            for name in ["Authorization", "Proxy-Authorization", "Cookie", "X-Emby-Token",
                         "X-Emby-Authorization", "X-Jellyfin-Token", "X-Plex-Token"] {
                redirected.setValue(nil, forHTTPHeaderField: name)
            }
        }
        redirected.setValue(range, forHTTPHeaderField: "Range")
        redirected.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        completionHandler(redirected)
    }
}

enum HTTPRangeError: LocalizedError {
    case invalidRange, timeout, unsupported, httpStatus(Int)
    var errorDescription: String? {
        switch self {
        case .invalidRange: "无效的视频读取范围。"
        case .timeout: "视频服务器响应超时。"
        case .unsupported: "服务器未正确支持视频范围读取。"
        case .httpStatus(let code): "视频源返回 HTTP \(code)。"
        }
    }
}
