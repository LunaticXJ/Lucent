import Foundation
import CryptoKit

/// Evictable artwork and byte-range data. Keys are logical media identities,
/// never signed URLs or authorization headers.
final class LocalMediaCache: @unchecked Sendable {
    static let shared = LocalMediaCache()
    static let videoLimitKey = "lucent.cache.videoLimitGB"
    private let lock = NSLock()
    private let root: URL
    private let blockSize = 1_048_576
    private let metadataLock = NSLock()
    private let maintenance = DispatchQueue(label: "com.lucent.video-cache.trim", qos: .utility)
    private var trimScheduled = false
    private var bytesSinceTrim = 0
    private var activeKeys: [String: Int] = [:]

    private init() {
        root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LucentMediaCache", isDirectory: true)
    }

    var videoLimitGB: Int {
        let saved = UserDefaults.standard.object(forKey: Self.videoLimitKey) as? Int
        #if os(tvOS)
        return max(0, min(5, saved ?? 1))
        #elseif os(macOS)
        return max(0, min(100, saved ?? 20))
        #else
        return max(0, min(50, saved ?? 5))
        #endif
    }

    func setVideoLimitGB(_ value: Int) {
        UserDefaults.standard.set(max(0, value), forKey: Self.videoLimitKey)
        trimVideo()
    }

    func beginUse(_ key: String) {
        lock.withLock { activeKeys[digest(key), default: 0] += 1 }
    }
    func endUse(_ key: String) {
        lock.withLock {
            let id = digest(key)
            let count = activeKeys[id] ?? 0
            if count <= 1 { activeKeys[id] = nil }
            else { activeKeys[id] = count - 1 }
        }
        trimVideo()
    }

    @MainActor private static var imageRequests: [String: Task<Data, Error>] = [:]
    @MainActor func imageData(key: String, fetch: @escaping @MainActor () async throws -> Data) async throws -> Data {
        if let task = Self.imageRequests[key] {
            let data = try await task.value
            try Task.checkCancellation()
            return data
        }
        let task = Task { @MainActor in
            if let cached = await ArtworkDiskStore.shared.read(key) { return cached }
            try await ArtworkWorkGate.downloads.acquire()
            do {
                try Task.checkCancellation()
                let data = try await fetch()
                await ArtworkWorkGate.downloads.release()
                if !data.isEmpty { await ArtworkDiskStore.shared.store(data, key: key) }
                return data
            } catch {
                await ArtworkWorkGate.downloads.release()
                throw error
            }
        }
        Self.imageRequests[key] = task
        defer { Self.imageRequests[key] = nil }
        let data = try await task.value
        try Task.checkCancellation()
        return data
    }

    func readRange(key: String, offset: UInt64, length: Int, coalesce: Bool = false,
                   fetch: (UInt64, Int) throws -> SMBScanner.RangeResult) throws -> SMBScanner.RangeResult {
        if videoLimitGB == 0 { return try fetch(offset, length) }
        // Keep the existing 1 MiB disk layout. Only merge aligned, entirely cold
        // ranges, so partial cache hits continue to fetch exactly the missing blocks.
        if coalesce, length > blockSize, length <= 4 * blockSize,
           offset.isMultiple(of: UInt64(blockSize)), offset <= UInt64.max - UInt64(length) {
            let id = digest(key)
            let starts = stride(from: 0, to: length, by: blockSize)
            if !starts.contains(where: { cachedBlock(id: id, start: offset + UInt64($0)) != nil }) {
                let result = try fetch(offset, length)
                guard result.data.count == length else { throw CacheError.incompleteBlock }
                for start in starts {
                    let chunk = result.data.subdata(in: start..<min(start + blockSize, length))
                    saveBlock(.init(data: chunk, totalSize: result.totalSize), id: id,
                              start: offset + UInt64(start))
                }
                return result
            }
        }
        do {
            return try assemble(key: key, offset: offset, length: length) { start in
                try fetch(start, blockSize)
            }
        } catch CacheError.incompleteBlock {
            return try fetch(offset, length)
        }
    }

    func readRange(key: String, offset: UInt64, length: Int,
                   fetch: (UInt64, Int) async throws -> SMBScanner.RangeResult) async throws -> SMBScanner.RangeResult {
        if videoLimitGB == 0 { return try await fetch(offset, length) }
        guard length > 0, offset <= UInt64.max - UInt64(length) else { throw CacheError.invalidRange }
        let id = digest(key)
        var result = Data()
        var total: UInt64 = 0
        var cursor = offset
        let end = offset + UInt64(length)
        while cursor < end {
            let start = cursor / UInt64(blockSize) * UInt64(blockSize)
            let chunk: SMBScanner.RangeResult
            do { chunk = try await block(id: id, start: start) { try await fetch(start, blockSize) } }
            catch CacheError.incompleteBlock { return try await fetch(offset, length) }
            total = chunk.totalSize
            guard cursor < total else { break }
            let within = Int(cursor - start)
            let count = min(chunk.data.count - within, Int(min(end - cursor, total - cursor)))
            guard count > 0 else { throw CacheError.invalidRange }
            result.append(chunk.data[within..<(within + count)])
            cursor += UInt64(count)
        }
        guard !result.isEmpty else { throw CacheError.invalidRange }
        return SMBScanner.RangeResult(data: result, totalSize: total)
    }

    private func assemble(key: String, offset: UInt64, length: Int,
                          fetch: (UInt64) throws -> SMBScanner.RangeResult) throws -> SMBScanner.RangeResult {
        guard length > 0, offset <= UInt64.max - UInt64(length) else { throw CacheError.invalidRange }
        let id = digest(key)
        var result = Data()
        var total: UInt64 = 0
        var cursor = offset
        let end = offset + UInt64(length)
        while cursor < end {
            let start = cursor / UInt64(blockSize) * UInt64(blockSize)
            let chunk = try block(id: id, start: start) { try fetch(start) }
            total = chunk.totalSize
            guard cursor < total else { break }
            let within = Int(cursor - start)
            let count = min(chunk.data.count - within, Int(min(end - cursor, total - cursor)))
            guard count > 0 else { throw CacheError.invalidRange }
            result.append(chunk.data[within..<(within + count)])
            cursor += UInt64(count)
        }
        guard !result.isEmpty else { throw CacheError.invalidRange }
        return SMBScanner.RangeResult(data: result, totalSize: total)
    }

    private func block(id: String, start: UInt64,
                       fetch: () throws -> SMBScanner.RangeResult) throws -> SMBScanner.RangeResult {
        if let cached = cachedBlock(id: id, start: start) { return cached }
        let received = try fetch()
        guard received.data.count == Int(min(UInt64(blockSize), received.totalSize - min(start, received.totalSize)))
        else { throw CacheError.incompleteBlock }
        saveBlock(received, id: id, start: start)
        return received
    }

    private func block(id: String, start: UInt64,
                       fetch: () async throws -> SMBScanner.RangeResult) async throws -> SMBScanner.RangeResult {
        if let cached = cachedBlock(id: id, start: start) { return cached }
        let received = try await fetch()
        guard received.data.count == Int(min(UInt64(blockSize), received.totalSize - min(start, received.totalSize)))
        else { throw CacheError.incompleteBlock }
        saveBlock(received, id: id, start: start)
        return received
    }

    private func cachedBlock(id: String, start: UInt64) -> SMBScanner.RangeResult? {
        let sizeURL = videoDirectory.appendingPathComponent(id + ".size")
        let blockURL = videoDirectory.appendingPathComponent("\(id)-\(start).bin")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: sizeURL.path),
              let date = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(date) < 7 * 24 * 3600,
              let sizeText = try? String(contentsOf: sizeURL, encoding: .utf8),
              let total = UInt64(sizeText), start < total,
              let data = try? Data(contentsOf: blockURL),
              data.count == Int(min(UInt64(blockSize), total - start)) else { return nil }
        touch(blockURL)
        return SMBScanner.RangeResult(data: data, totalSize: total)
    }

    private func saveBlock(_ result: SMBScanner.RangeResult, id: String, start: UInt64) {
        guard start < result.totalSize,
              result.data.count == Int(min(UInt64(blockSize), result.totalSize - start)) else { return }
        guard hasSpace(for: result.data.count) else { return }
        try? FileManager.default.createDirectory(at: videoDirectory, withIntermediateDirectories: true)
        let sizeURL = videoDirectory.appendingPathComponent(id + ".size")
        // Publish metadata once per version. Refreshing a stale timestamp
        // without dropping the old blocks would revive stale media bytes.
        let valid = metadataLock.withLock {
            let previous = (try? String(contentsOf: sizeURL, encoding: .utf8)).flatMap(UInt64.init)
            let date = try? sizeURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if previous == result.totalSize, let date, Date().timeIntervalSince(date) < 7 * 24 * 3600 {
                return true
            }
            if previous != nil { removeBlocks(id: id) }
            do {
                try String(result.totalSize).write(to: sizeURL, atomically: true, encoding: .utf8)
                return true
            } catch { return false }
        }
        guard valid else { return }
        let blockURL = videoDirectory.appendingPathComponent("\(id)-\(start).bin")
        guard (try? result.data.write(to: blockURL, options: .atomic)) != nil else { return }
        trimVideo(written: result.data.count)
    }

    // Keep the checkpoint and compressed frame in one atomic, evictable entry.
    private struct ResumeFrame: Codable {
        let position: Double
        let jpeg: Data
    }

    func saveResumeFrame(_ jpeg: Data, key: String, position: Double) {
        guard videoLimitGB > 0, position.isFinite, position > 0, !jpeg.isEmpty,
              jpeg.count <= 2_097_152, hasSpace(for: jpeg.count) else { return }
        let url = videoDirectory.appendingPathComponent(digest("frame|" + key) + ".frame")
        let frame = ResumeFrame(position: position, jpeg: jpeg)
        do {
            try FileManager.default.createDirectory(at: videoDirectory, withIntermediateDirectories: true)
            try PropertyListEncoder().encode(frame).write(to: url, options: .atomic)
            trimVideo(written: jpeg.count)
        } catch { return }
    }

    func resumeFrame(key: String, position: Double) -> Data? {
        let url = videoDirectory.appendingPathComponent(digest("frame|" + key) + ".frame")
        guard videoLimitGB > 0, position.isFinite, position > 0,
              let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              Date().timeIntervalSince(date) < 7 * 24 * 3600,
              let bytes = try? Data(contentsOf: url),
              let frame = try? PropertyListDecoder().decode(ResumeFrame.self, from: bytes),
              abs(frame.position - position) <= 2 else { return nil }
        return frame.jpeg
    }

    func sizes() -> (images: UInt64, video: UInt64) {
        (directorySize(imageDirectory), directorySize(videoDirectory))
    }

    func clearImages() { clear(imageDirectory, protected: []) }
    func clearVideo() { clear(videoDirectory, protected: lock.withLock { Set(activeKeys.keys) }) }

    private var imageDirectory: URL { root.appendingPathComponent("Artwork", isDirectory: true) }
    private var videoDirectory: URL { root.appendingPathComponent("Video", isDirectory: true) }
    private func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func hasSpace(for bytes: Int) -> Bool {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: root.deletingLastPathComponent().path)
        let free = (attributes?[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
        return free > 2 * 1_073_741_824 + UInt64(bytes)
    }
    private func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }
    private func files(_ directory: URL) -> [(url: URL, size: UInt64, date: Date)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (url, UInt64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
    }
    private func directorySize(_ directory: URL) -> UInt64 { files(directory).reduce(0) { $0 + $1.size } }
    private func removeBlocks(id: String) {
        for file in files(videoDirectory) where file.url.lastPathComponent.hasPrefix(id + "-") {
            try? FileManager.default.removeItem(at: file.url)
        }
    }
    // Coalesce writes; never enumerate the cache on a range-read or UI thread.
    private func trimVideo(written: Int = 0) {
        let schedule = lock.withLock {
            bytesSinceTrim += written
            guard !trimScheduled, written == 0 || bytesSinceTrim >= 32 * blockSize else { return false }
            trimScheduled = true
            return true
        }
        guard schedule else { return }
        maintenance.async { [self] in
            let active = lock.withLock {
                bytesSinceTrim = 0
                trimScheduled = false
                return Set(activeKeys.keys)
            }
            let limit = UInt64(videoLimitGB) * 1_073_741_824
            let entries = files(videoDirectory).filter { ["bin", "frame"].contains($0.url.pathExtension) }
            var total = entries.reduce(UInt64(0)) { $0 + $1.size }
            guard total > limit else { return }
            // Evict inactive media first, then old blocks of long-running streams.
            let ordered = entries.sorted { lhs, rhs in
                let a = active.contains(String(lhs.url.lastPathComponent.prefix(64)))
                let b = active.contains(String(rhs.url.lastPathComponent.prefix(64)))
                return a != b ? !a : lhs.date < rhs.date
            }
            for entry in ordered {
                guard total > limit else { break }
                guard let date = try? entry.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      date == entry.date else { continue }
                do {
                    try FileManager.default.removeItem(at: entry.url)
                    total -= entry.size
                } catch { continue }
            }
        }
    }
    private func clear(_ directory: URL, protected: Set<String>) {
        lock.withLock {
            for entry in files(directory) {
                if protected.contains(where: { entry.url.lastPathComponent.hasPrefix($0 + "-") ||
                    entry.url.lastPathComponent == $0 + ".size" }) { continue }
                try? FileManager.default.removeItem(at: entry.url)
            }
        }
    }
    private enum CacheError: Error { case invalidRange, incompleteBlock }
}
