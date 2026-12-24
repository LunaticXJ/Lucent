import Foundation

struct DownloadJob: Codable, Sendable {
    enum Phase: String, Codable {
        case waiting, running, paused, failed, network, retrying
    }
    var phase: Phase = .waiting
    var created = Date()
    var bytes: Int64 = 0
    var total: Int64 = 0
    var rate: Double = 0
    var message: String?
    var sampled: TimeInterval = 0
    var attempts = 0
    private var lastFailureBytes: Int64?
    var active: Bool { phase == .retrying || phase == .waiting || phase == .running || phase == .network }
    var fraction: Double { total > 0 ? min(1, Double(bytes) / Double(total)) : 0 }

    // Only count consecutive failures at the same offset. A restarted transfer
    // must advance beyond its previous high-water mark to earn a new budget.
    mutating func retryDelay(for error: Error, limit: Int) -> Int? {
        guard (error as? URLError)?.isTransferInterruption == true else { return nil }
        if let lastFailureBytes, bytes > lastFailureBytes { attempts = 0 }
        guard attempts < min(5, limit) else { return nil }
        lastFailureBytes = max(lastFailureBytes ?? 0, bytes)
        attempts += 1
        return min(5, attempts - 1)
    }

    mutating func restart() {
        phase = .waiting
        message = nil
        attempts = 0
        lastFailureBytes = nil
        rate = 0
    }

    mutating func sample(_ count: Int64, _ size: Int64, now: TimeInterval) -> Bool {
        let elapsed = now - sampled
        guard elapsed >= 0.45 || count == size || count < bytes else { return false }
        let current = Double(max(0, count - bytes)) / max(0.001, elapsed)
        rate = sampled == 0 || count < bytes ? 0 : (rate == 0 ? current : 0.65 * rate + 0.35 * current)
        bytes = count
        total = max(0, size)
        sampled = now
        return true
    }
}

private extension URLError {
    var isTransferInterruption: Bool {
        [.timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet].contains(code)
    }
}

enum DownloadOptions {
    static let tasks = "lucent.download.tasks"
    static let streams = "lucent.download.streams"
    static let reserve = "lucent.download.reserve"
    static let retries = "lucent.download.retries"
    static func value(_ key: String, _ fallback: Int) -> Int {
        UserDefaults.standard.object(forKey: key) as? Int ?? fallback
    }
    static var reserved: Int64 { Int64(min(50, max(0, value(reserve, 5)))) * 1_000_000_000 }
    static func checkSpace(_ folder: URL, remaining: Int64 = 0) throws {
        if let available = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           Int64(available) - reserved < max(0, remaining) { throw CocoaError(.fileWriteOutOfSpace) }
    }
}

// Accept only exact, identity-encoded ranges of a single, strongly validated representation.
private final class RangeGuard: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let limit: Int64
    init(limit: Int64) { self.limit = limit }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if (downloadTask.response as? HTTPURLResponse)?.statusCode != 206 ||
            totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}

enum RangeDownload {
    private struct Checkpoint: Codable {
        let etag: String
        let length: Int64
        var completed: Set<Int64>
    }
    private static let block: Int64 = 4 * 1024 * 1024
    static func clear(_ file: URL) {
        for ext in ["ranges", "chunks"] { try? FileManager.default.removeItem(at: file.appendingPathExtension(ext)) }
    }

    static func copy(_ request: URLRequest, file: URL, destination: URL,
                     progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> Bool {
        let setting = DownloadOptions.value(DownloadOptions.streams, 0)
        guard setting != 1, !FileManager.default.fileExists(atPath: file.path),
              (request.httpMethod ?? "GET") == "GET" else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = NetworkUsagePolicy.allowsDownloads
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 8
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var head = request
        head.httpMethod = "HEAD"
        head.timeoutInterval = 5
        head.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let response: URLResponse
        do {
            (_, response) = try await session.data(for: head)
        } catch {
            try Task.checkCancellation()
            // A failed capability probe must not discard completed ranges.
            if FileManager.default.fileExists(atPath: file.appendingPathExtension("ranges").path) { throw error }
            return false
        }
        guard let info = response as? HTTPURLResponse, info.statusCode == 200,
              info.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes",
              let tag = info.value(forHTTPHeaderField: "ETag"), tag.hasPrefix("\""), tag.hasSuffix("\""),
              info.expectedContentLength >= block * 2 else { return false }
        let size = info.expectedContentLength
        let width = setting == 0 ? (size >= 256 * 1024 * 1024 ? 4 : 2) : min(8, max(1, setting))
        let index = file.appendingPathExtension("ranges")
        let partial = file.appendingPathExtension("chunks")
        var state = Checkpoint(etag: tag, length: size, completed: [])
        if let data = try? Data(contentsOf: index), let saved = try? JSONDecoder().decode(Checkpoint.self, from: data),
           saved.etag == tag, saved.length == size,
           let actual = try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           saved.completed.allSatisfy({ $0 >= 0 && $0 < size && $0 % block == 0 && min(size, $0 + block) <= actual }) {
            state = saved
        } else {
            clear(file)
            guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        var written = state.completed.reduce(Int64(0)) { $0 + min(block, size - $1) }
        try DownloadOptions.checkSpace(file.deletingLastPathComponent(), remaining: size - written)
        progress(written, size)
        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        var offsets = stride(from: Int64(0), to: size, by: Int(block)).lazy.filter { [done = state.completed] in !done.contains($0) }.makeIterator()
        do {
            try await withThrowingTaskGroup(of: (Int64, Data).self) { group in
                func enqueue(_ start: Int64) {
                    group.addTask {
                        try Task.checkCancellation()
                        try NetworkUsagePolicy.shared.requireDownloadAllowed()
                        var part = request
                        let end = min(start + block, size) - 1
                        part.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                        part.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                        part.setValue(tag, forHTTPHeaderField: "If-Match")
                        let (url, response): (URL, URLResponse)
                        do {
                            (url, response) = try await session.download(for: part, delegate: RangeGuard(limit: end - start + 1))
                        } catch URLError.cancelled {
                            try Task.checkCancellation()
                            throw URLError(.badServerResponse)
                        }
                        defer { try? FileManager.default.removeItem(at: url) }
                        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
                              http.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(end)/\(size)",
                              http.value(forHTTPHeaderField: "ETag") == tag else { throw URLError(.badServerResponse) }
                        let data = try Data(contentsOf: url)
                        guard data.count == end - start + 1 else { throw URLError(.badServerResponse) }
                        return (start, data)
                    }
                }
                let initial = state.completed.isEmpty ? 1 : width
                for _ in 0..<initial {
                    guard let next = offsets.next() else { break }
                    enqueue(next)
                }
                var parallel = initial > 1
                var interruption: URLError?
                while let result = await group.nextResult() {
                    let offset: Int64
                    let bytes: Data
                    switch result {
                    case .failure(let error):
                        try Task.checkCancellation()
                        guard let network = error as? URLError, network.isTransferInterruption else { throw error }
                        // Drain the other in-flight ranges without scheduling more.
                        interruption = network
                        continue
                    case .success(let range):
                        (offset, bytes) = range
                    }
                    try Task.checkCancellation()
                    try DownloadOptions.checkSpace(file.deletingLastPathComponent(), remaining: Int64(bytes.count))
                    try handle.seek(toOffset: UInt64(offset))
                    try handle.write(contentsOf: bytes)
                    state.completed.insert(offset)
                    try JSONEncoder().encode(state).write(to: index, options: .atomic)
                    written += Int64(bytes.count)
                    progress(written, size)
                    guard interruption == nil else { continue }
                    for _ in 0..<(parallel ? 1 : width) {
                        guard let next = offsets.next() else { break }
                        enqueue(next)
                    }
                    parallel = true
                }
                if let interruption { throw interruption }
            }
        } catch URLError.badServerResponse {
            clear(file)
            return false
        }
        try Task.checkCancellation()
        guard written == size else { throw CocoaError(.fileReadCorruptFile) }
        try handle.synchronize()
        try FileManager.default.moveItem(at: partial, to: destination)
        clear(file)
        return true
    }
}
