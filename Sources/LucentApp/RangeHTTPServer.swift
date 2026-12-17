import Foundation
import Network

enum PlaybackBufferPolicy: String, CaseIterable, Sendable {
    case automatic, fast, balanced, smooth, large
    static let key = "lucent.playback.bufferPolicy"
    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .automatic
    }
    var title: String {
        switch self {
        case .automatic: "自动"
        case .fast: "快速起播"
        case .balanced: "均衡"
        case .smooth: "优先流畅"
        case .large: "大容量缓冲"
        }
    }

    var mpvOptions: String {
        let policy: Self = NetworkUsagePolicy.shared.route == .cellular ? .fast : self
        let seconds: Int, mib: Int, recovery: Int
        switch policy {
        case .fast: (seconds, mib, recovery) = (12, 32, 1)
        case .automatic, .balanced: (seconds, mib, recovery) = (45, 96, 2)
        case .smooth: (seconds, mib, recovery) = (75, 128, 3)
        case .large: (seconds, mib, recovery) = (120, 160, 4)
        }
        #if os(macOS)
        let budget = mib * 2
        #else
        let budget = mib
        #endif
        return "cache=yes,cache-secs=\(seconds),demuxer-max-bytes=\(budget)MiB,demuxer-max-back-bytes=\(budget / 4)MiB,cache-pause-initial=no,cache-pause-wait=\(recovery)"
    }

    func lookahead(route: NetworkUsagePolicy.Route, throughput: Double) -> Int {
        guard route == .wifi || route == .wired else { return 0 }
        switch self {
        case .fast: return 0
        case .balanced: return 1
        case .smooth: return 2
        case .large: return 3
        case .automatic: return throughput > 0 && throughput < 8 * 1_048_576 ? 2 : 1
        }
    }
}

/// Bridges authenticated range reads to AVPlayer's ordinary HTTP byte-range requests.
final class RangeHTTPServer: @unchecked Sendable {
    private static let readQueue = DispatchQueue(label: "com.lucent.range-read", attributes: .concurrent)
    private let readRange: @Sendable (UInt64, Int) throws -> SMBScanner.RangeResult
    private let asyncReadRange: (@Sendable (UInt64, Int) async throws -> SMBScanner.RangeResult)?
    private let onReadFailure: (@Sendable (Error) -> Void)?
    private let maxReadAttempts: Int
    private let blockLength: Int
    private let fileExtension: String
    private let cacheKey: String?
    private let token = UUID().uuidString
    private let queue = DispatchQueue(label: "com.lucent.range-http")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var cachedTotalSize: UInt64?
    private var loggedBlocks = 0
    private var running = false
    private let policy = PlaybackBufferPolicy.current
    private struct Request: Hashable {
        let offset: UInt64
        let length: Int
    }
    private struct Read {
        let id = UUID()
        let task: Task<SMBScanner.RangeResult, Error>
        // Only speculative reads have an owner. Demand reads can be shared.
        var owner: ObjectIdentifier?
    }
    private var reads: [Request: Read] = [:]
    private var throughput: Double = 0
    private var joinedReads = 0
    private var preloadedReads = 0
    private var generation: UInt64 = 0

    init(source: SMBSource, password: String?, path: String) {
        cacheKey = "smb|\(source.id)|\(path)"
        fileExtension = Self.safeExtension((path as NSString).pathExtension)
        asyncReadRange = nil
        onReadFailure = nil
        maxReadAttempts = 3
        blockLength = 1_048_576
        readRange = { offset, length in
            try SMBScanner.readRange(source: source, password: password, path: path,
                                     offset: offset, length: length)
        }
    }

    init(fileExtension: String, cacheKey: String? = nil,
         maxReadAttempts: Int = 3, blockLength: Int = 1_048_576,
         readRange: @escaping @Sendable (UInt64, Int) throws -> SMBScanner.RangeResult,
         onReadFailure: (@Sendable (Error) -> Void)? = nil) {
        self.fileExtension = Self.safeExtension(fileExtension)
        self.cacheKey = cacheKey
        self.readRange = readRange
        asyncReadRange = nil
        self.onReadFailure = onReadFailure
        self.maxReadAttempts = max(1, maxReadAttempts)
        self.blockLength = min(1_048_576, max(65_536, blockLength))
    }

    init(fileExtension: String, cacheKey: String? = nil,
         asyncReadRange: @escaping @Sendable (UInt64, Int) async throws -> SMBScanner.RangeResult) {
        self.fileExtension = Self.safeExtension(fileExtension)
        self.cacheKey = cacheKey
        readRange = { _, _ in throw RangeHTTPError.asyncOnly }
        self.asyncReadRange = asyncReadRange
        onReadFailure = nil
        maxReadAttempts = 3
        blockLength = 1_048_576
    }

    func start() async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters, on: .any)
        setListener(listener)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let gate = ContinuationGate(continuation)
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard let port = listener.port else {
                        gate.resume(.failure(RangeHTTPError.noPort))
                        return
                    }
                    guard let self,
                          let url = URL(string: "http://127.0.0.1:\(port.rawValue)/\(self.token)/video.\(self.fileExtension)") else {
                        gate.resume(.failure(RangeHTTPError.noPort))
                        return
                    }
                    gate.resume(.success(url))
                case .failed(let error):
                    gate.resume(.failure(error))
                case .cancelled:
                    gate.resume(.failure(RangeHTTPError.cancelled))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        lock.lock()
        guard running else { lock.unlock(); return }
        running = false
        #if DEBUG
        let stats = (joinedReads, preloadedReads, throughput)
        #endif
        let pending = reads.values
        reads.removeAll()
        let listener = self.listener
        self.listener = nil
        let connections = self.connections
        self.connections.removeAll()
        lock.unlock()
        pending.forEach { $0.task.cancel() }
        connections.forEach { $0.cancel() }
        listener?.cancel()
        #if DEBUG
        NSLog("Lucent Range: joined=%d prefetchHits=%d readMiBps=%.2f", stats.0, stats.1, stats.2 / 1_048_576)
        #endif
        if let cacheKey { LocalMediaCache.shared.endUse(cacheKey) }
    }

    private func setListener(_ listener: NWListener) {
        lock.lock()
        self.listener = listener
        running = true
        lock.unlock()
        if let cacheKey { LocalMediaCache.shared.beginUse(cacheKey) }
    }

    private func accept(_ connection: NWConnection) {
        lock.lock()
        guard running, connections.count < 16 else {
            lock.unlock()
            connection.cancel()
            return
        }
        connections.append(connection)
        lock.unlock()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let connection else { return }
            switch state {
            case .cancelled, .failed:
                self?.remove(connection)
            default: break
            }
        }
        connection.start(queue: queue)
        receiveRequest(connection, data: Data())
    }

    private func remove(_ connection: NWConnection) {
        lock.lock()
        connections.removeAll { $0 === connection }
        lock.unlock()
        cancelPreload(for: connection)
    }

    private func isActive(_ connection: NWConnection) -> Bool {
        lock.withLock { running && connections.contains { $0 === connection } }
    }

    private func receiveRequest(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] chunk, _, complete, error in
            guard let self else { return }
            var request = data
            if let chunk { request.append(chunk) }
            if request.count > 16_384 || error != nil {
                connection.cancel()
                return
            }
            if let marker = request.range(of: Data("\r\n\r\n".utf8)) {
                self.handle(connection, request: Data(request[..<marker.upperBound]))
            } else if complete {
                connection.cancel()
            } else {
                self.receiveRequest(connection, data: request)
            }
        }
    }

    private func handle(_ connection: NWConnection, request: Data) {
        guard let text = String(data: request, encoding: .utf8),
              let firstLine = text.components(separatedBy: "\r\n").first else {
            sendError(connection, status: "400 Bad Request")
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count == 3, ["GET", "HEAD"].contains(parts[0]),
              parts[1] == "/\(token)/video.\(fileExtension)" else {
            sendError(connection, status: "404 Not Found")
            return
        }
        let headOnly = parts[0] == "HEAD"
        let rangeHeader = text.components(separatedBy: "\r\n").first {
            $0.lowercased().hasPrefix("range:")
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let size: UInt64
                if let cached = self.lock.withLock({ self.cachedTotalSize }) {
                    size = cached
                } else {
                    size = try await self.read(Request(offset: 0, length: 1)).totalSize
                }
                guard size > 0 else {
                    self.sendError(connection, status: "416 Range Not Satisfiable")
                    return
                }
                let requested = self.parseRange(rangeHeader, size: size)
                guard let requested else {
                    self.sendError(connection, status: "416 Range Not Satisfiable")
                    return
                }
                let partial = rangeHeader != nil
                let length = requested.end - requested.start + 1
                let status = partial ? "206 Partial Content" : "200 OK"
                var headers = "HTTP/1.1 \(status)\r\nContent-Type: \(self.contentType)\r\nAccept-Ranges: bytes\r\nContent-Length: \(length)\r\nConnection: close\r\n"
                if partial { headers += "Content-Range: bytes \(requested.start)-\(requested.end)/\(size)\r\n" }
                headers += "\r\n"
                if headOnly {
                    connection.send(content: Data(headers.utf8), completion: .contentProcessed { _ in connection.cancel() })
                } else {
                    // Do not advertise a successful response until the upstream
                    // source has actually supplied the first block. Otherwise a
                    // failed signed CDN redirect looks like endless buffering.
                    let epoch = self.lock.withLock { self.generation }
                    let firstLength = Int(min(UInt64(self.blockLength) - requested.start % UInt64(self.blockLength), length))
                    let first = try await self.read(Request(offset: requested.start, length: firstLength))
                    guard self.isActive(connection) else { return }
                    guard !first.data.isEmpty, UInt64(first.data.count) <= length else {
                        self.sendError(connection, status: "502 Bad Gateway")
                        return
                    }
                    self.logBlock(offset: requested.start, count: first.data.count, first: true)
                    var response = Data(headers.utf8)
                    response.append(first.data)
                    let next = requested.start + UInt64(first.data.count)
                    connection.send(content: response, completion: .contentProcessed { error in
                        if error != nil || next > requested.end { connection.cancel() }
                        else { self.sendBytes(connection, offset: next, end: requested.end, epoch: epoch) }
                    })
                }
            } catch {
                guard self.isActive(connection) else { return }
                let failure = error as NSError
                NSLog("Lucent Range: first block failed domain=%@ code=%d", failure.domain, failure.code)
                self.sendError(connection, status: "502 Bad Gateway")
                self.onReadFailure?(error)
            }
        }
    }

    private func parseRange(_ header: String?, size: UInt64) -> (start: UInt64, end: UInt64)? {
        guard let header else { return (0, size - 1) }
        let value = header.dropFirst(6).trimmingCharacters(in: .whitespaces)
        guard value.hasPrefix("bytes="), !value.contains(",") else { return nil }
        let components = value.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard components.count == 2 else { return nil }
        if components[0].isEmpty {
            guard let suffix = UInt64(components[1]), suffix > 0 else { return nil }
            return (size - min(size, suffix), size - 1)
        }
        guard let start = UInt64(components[0]), start < size else { return nil }
        let end: UInt64
        if components[1].isEmpty { end = size - 1 }
        else {
            guard let parsed = UInt64(components[1]) else { return nil }
            end = min(parsed, size - 1)
        }
        guard end >= start else { return nil }
        return (start, end)
    }

    func cancelPreload() { cancelPreload(for: nil) }

    private func cancelPreload(for connection: NWConnection?) {
        let cancelled = lock.withLock {
            if connection == nil { generation &+= 1 }
            let stale = reads.filter { _, read in
                guard let owner = read.owner else { return false }
                return connection == nil || owner == connection.map(ObjectIdentifier.init)
            }
            for key in stale.keys { reads.removeValue(forKey: key) }
            return stale.values
        }
        cancelled.forEach { $0.task.cancel() }
    }

    // Reserve the requested block before scheduling adjacent reads. A seek
    // invalidates speculative work only, never another consumer's demand.
    private func read(_ request: Request, ahead: [Request] = [], owner: ObjectIdentifier? = nil,
                      epoch: UInt64 = 0) async throws -> SMBScanner.RangeResult {
        let current: Read = try lock.withLock {
            guard running else { throw RangeHTTPError.cancelled }
            var demand: Read
            if let pending = reads[request] {
                demand = pending
                if pending.owner != nil { preloadedReads += 1 } else { joinedReads += 1 }
                demand.owner = nil
            } else {
                demand = makeRead(request, owner: nil)
            }
            reads[request] = demand
            if epoch == generation, let owner, !ahead.isEmpty,
               connections.contains(where: { ObjectIdentifier($0) == owner }) {
                var count = reads.values.filter { $0.owner != nil }.count
                for next in ahead where reads[next] == nil {
                    guard count < ahead.count else { break }
                    reads[next] = makeRead(next, owner: owner)
                    count += 1
                }
            }
            return demand
        }
        defer {
            lock.withLock {
                if reads[request]?.id == current.id { reads[request] = nil }
            }
        }
        return try await current.task.value
    }

    private func makeRead(_ request: Request, owner: ObjectIdentifier?) -> Read {
        let task = Task.detached(priority: owner == nil ? .userInitiated : .utility) { [weak self] in
            guard let self else { throw RangeHTTPError.cancelled }
            try Task.checkCancellation()
            let start = ProcessInfo.processInfo.systemUptime
            let result = try await self.readWithRetryAsync(offset: request.offset, length: request.length)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            if elapsed > 0.01, result.data.count >= self.blockLength {
                let speed = Double(result.data.count) / elapsed
                self.lock.withLock {
                    self.throughput = self.throughput == 0 ? speed : self.throughput * 0.75 + speed * 0.25
                }
            }
            return result
        }
        return Read(task: task, owner: owner)
    }

    private func sendBytes(_ connection: NWConnection, offset: UInt64, end: UInt64, epoch: UInt64) {
        guard offset <= end, isActive(connection) else { connection.cancel(); return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let length = Int(min(UInt64(self.blockLength), end - offset + 1))
                let route = NetworkUsagePolicy.shared.route
                let depth = self.cacheKey == nil ? 0 : self.policy.lookahead(
                    route: route, throughput: self.lock.withLock { self.throughput })
                var ahead: [Request] = []
                var cursor = offset + UInt64(length)
                while cursor <= end, ahead.count < depth {
                    let size = Int(min(UInt64(self.blockLength), end - cursor + 1))
                    ahead.append(Request(offset: cursor, length: size))
                    cursor += UInt64(size)
                }
                let result = try await self.read(Request(offset: offset, length: length),
                                                 ahead: ahead, owner: ObjectIdentifier(connection), epoch: epoch)
                guard self.isActive(connection) else { return }
                guard !result.data.isEmpty else { connection.cancel(); return }
                self.logBlock(offset: offset, count: result.data.count, first: false)
                connection.send(content: result.data, completion: .contentProcessed { error in
                    if error != nil { connection.cancel() }
                    else { self.sendBytes(connection, offset: offset + UInt64(result.data.count), end: end, epoch: epoch) }
                })
            } catch {
                guard self.isActive(connection) else { return }
                let failure = error as NSError
                NSLog("Lucent Range: subsequent block failed offset=%llu domain=%@ code=%d",
                      offset, failure.domain, failure.code)
                connection.cancel()
                self.onReadFailure?(error)
            }
        }
    }

    private func sendError(_ connection: NWConnection, status: String) {
        connection.send(content: Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    private func logBlock(offset: UInt64, count: Int, first: Bool) {
        let shouldLog = lock.withLock { () -> Bool in
            guard loggedBlocks < 24 else { return false }
            loggedBlocks += 1
            return true
        }
        if shouldLog {
            NSLog("Lucent Range: %@ block offset=%llu bytes=%d", first ? "first" : "next", offset, count)
        }
    }

    private func readWithRetry(offset: UInt64, length: Int) throws -> SMBScanner.RangeResult {
        var lastError: Error = RangeHTTPError.cancelled
        for attempt in 0..<maxReadAttempts {
            try RangeCancellation.current?.check()
            lock.lock()
            let active = running
            lock.unlock()
            guard active else { throw RangeHTTPError.cancelled }
            do {
                let result: SMBScanner.RangeResult
                if let cacheKey {
                    result = try LocalMediaCache.shared.readRange(key: cacheKey, offset: offset,
                        length: length, fetch: readRange)
                } else { result = try readRange(offset, length) }
                lock.withLock { cachedTotalSize = result.totalSize }
                return result
            }
            catch {
                // HTTPRangeReader has already exhausted its own redirect/retry budget.
                if error is HTTPRangeError || error is URLError || error is CancellationError { throw error }
                lastError = error
                if attempt + 1 < maxReadAttempts { Thread.sleep(forTimeInterval: 0.25 * Double(1 << attempt)) }
            }
        }
        throw lastError
    }

    private func readWithRetryAsync(offset: UInt64, length: Int) async throws -> SMBScanner.RangeResult {
        guard let asyncReadRange else {
            // Synchronous protocol adapters wait on network callbacks. Never
            // occupy Swift's cooperative executor while those callbacks run.
            let token = RangeCancellation()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    Self.readQueue.async { [self] in
                        RangeCancellation.$current.withValue(token) {
                            do { continuation.resume(returning: try readWithRetry(offset: offset, length: length)) }
                            catch { continuation.resume(throwing: error) }
                        }
                    }
                }
            } onCancel: { token.cancel() }
        }
        var lastError: Error = RangeHTTPError.cancelled
        for attempt in 0..<maxReadAttempts {
            try Task.checkCancellation()
            let active = lock.withLock { running }
            guard active else { throw RangeHTTPError.cancelled }
            do {
                let result: SMBScanner.RangeResult
                if let cacheKey {
                    result = try await LocalMediaCache.shared.readRange(key: cacheKey,
                        offset: offset, length: length, fetch: asyncReadRange)
                } else { result = try await asyncReadRange(offset, length) }
                lock.withLock { cachedTotalSize = result.totalSize }
                return result
            }
            catch {
                lastError = error
                if attempt + 1 < maxReadAttempts { try await Task.sleep(for: .milliseconds(Int64(250 * (1 << attempt)))) }
            }
        }
        throw lastError
    }

    private var contentType: String {
        switch fileExtension {
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "mkv": "video/x-matroska"
        case "webm": "video/webm"
        case "ts": "video/mp2t"
        case "avi": "video/x-msvideo"
        default: "application/octet-stream"
        }
    }

    private static func safeExtension(_ value: String) -> String {
        let normalized = value.lowercased()
        return ["mp4", "m4v", "mov", "mkv", "webm", "ts", "m2ts", "mts", "avi",
                "wmv", "flv", "vob", "mpg", "mpeg", "ogv", "iso", "bin"].contains(normalized) ? normalized : "mp4"
    }
}

private final class ContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let continuation: CheckedContinuation<URL, Error>

    init(_ continuation: CheckedContinuation<URL, Error>) { self.continuation = continuation }

    func resume(_ result: Result<URL, Error>) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        lock.unlock()
        continuation.resume(with: result)
    }
}

private enum RangeHTTPError: LocalizedError {
    case noPort, cancelled, asyncOnly
    var errorDescription: String? { "无法启动本机播放服务。" }
}
