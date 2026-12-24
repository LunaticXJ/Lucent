"""Build the actual loopback proxy against deterministic range data (macOS)."""
import pathlib, subprocess, tempfile

src = pathlib.Path(__file__).resolve().parents[1] / "Sources/LucentApp"
harness = r"""
import Foundation

struct SMBSource { let id: UUID }
enum SMBScanner {
    struct RangeResult: Sendable { let data: Data; let totalSize: UInt64 }
    static func readRange(source: SMBSource, password: String?, path: String,
                          offset: UInt64, length: Int) throws -> RangeResult { fatalError() }
}
struct NetworkUsagePolicy: Sendable {
    enum Route { case wired, wifi, cellular, offline }
    static let shared = Self()
    let route = Route.wifi
}
actor ArtworkDiskStore {
    static let shared = ArtworkDiskStore()
    func read(_ key: String) -> Data? { nil }
    func store(_ data: Data, key: String) {}
}
actor ArtworkWorkGate {
    static let downloads = ArtworkWorkGate()
    func acquire() throws {}
    func release() {}
}
actor Source {
    var delivered = 0
    var active = 0, peak = 0, calls = 0, cancelled = 0
    let data: Data
    init(_ data: Data) { self.data = data }
    func read(_ offset: UInt64, _ count: Int) async throws -> SMBScanner.RangeResult {
        calls += 1
        active += 1
        defer { active -= 1 }
        peak = max(peak, active)
        do { try await Task.sleep(for: .milliseconds(50)) }
        catch { cancelled += 1; throw error }
        delivered += min(data.count - Int(offset), count)
        return .init(data: data.subdata(in: Int(offset)..<min(data.count, Int(offset)+count)),
                     totalSize: UInt64(data.count))
    }
}
@main struct Check {
    static func main() async throws {
        let auto = PlaybackBufferPolicy.automatic
        let base = auto.buffer(cellular: false, limit: 1024)
        let high = auto.buffer(cellular: false, limit: 1024, bytesPerSecond: 10_000_000)
        precondition(base.seconds == 90 && high.mib > base.mib)
        precondition(auto.buffer(cellular: false, limit: 1024, slow: true).seconds == 120)
        for policy in PlaybackBufferPolicy.allCases {
            let mobile = policy.buffer(cellular: true, limit: 512)
            precondition(mobile.seconds == 12 && mobile.mib == 32)
            let low = policy.buffer(cellular: false, limit: 48, bytesPerSecond: .infinity)
            precondition(low.mib <= 48 && low.back <= 10)
            precondition(low.options.contains("cache-pause-initial=no"))
        }
        let block = 1_048_576
        let data = (0..<9).reduce(into: Data()) { $0.append(Data(repeating: UInt8($1), count: block)) }
        UserDefaults.standard.register(defaults: [LocalMediaCache.videoLimitKey: 0])
        let source = Source(data)
        let server = RangeHTTPServer(fileExtension: "mp4", cacheKey: "test", asyncReadRange: source.read)
        defer { server.stop() }
        let url = try await server.start()
        func fetch(_ start: Int, _ end: Int) async throws {
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
            req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            let (received, response) = try await URLSession.shared.data(for: req)
            precondition((response as? HTTPURLResponse)?.statusCode == 206)
            precondition(received == data.subdata(in: start..<(end+1)))
        }
        let policy = PlaybackBufferPolicy.automatic
        precondition(policy.lookahead(route: .cellular, throughput: 1) == 0)
        precondition(policy.lookahead(route: .wifi, throughput: 1) == 2)
        precondition(policy.lookahead(route: .wifi, throughput: 0) == 3)
        precondition(policy.lookahead(route: .wired, throughput: 20_000_000) == 3)
        precondition(policy.lookahead(route: .offline, throughput: 0) == 0)
        precondition(policy.vodSegments(route: .wifi) == 45)
        precondition(policy.vodSegments(route: .wired) == 60)
        precondition(auto.buffer(cellular: false, limit: 512, route: .wifi).seconds == 180)
        precondition(auto.buffer(cellular: false, limit: 512, route: .wired).seconds == 240)
        precondition(auto.buffer(cellular: true, limit: 512, route: .cellular).seconds == 12)
        precondition(policy.vodSegments(route: .cellular) == nil)
        precondition(policy.vodSegments(route: .offline) == nil)
        precondition(PlaybackBufferPolicy.fast.vodSegments(route: .wifi) == 4)
        async let a: Void = fetch(100, block-1)
        async let b: Void = fetch(100, block-1)
        _ = try await (a,b)
        let calls = await source.calls
        let delivered = await source.delivered
        precondition(delivered > 0 && server.networkBytes == Int64(delivered), "Shared reads counted twice")
        precondition(calls == 2, "Expected shared size + data reads; got \(calls)")
        try await fetch(12345, data.count-17)
        let peak = await source.peak
        precondition(peak == 4, "Expected a demand read and three parallel blocks")
        async let stream: Void = fetch(0, data.count-1)
        for _ in 0..<300 {
            if await source.active > 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        server.cancelPreload()
        try await fetch(7*block+42, data.count-1)
        try await stream
        let cancelled = await source.cancelled
        precondition(cancelled > 0)
        UserDefaults.standard.register(defaults: [LocalMediaCache.videoLimitKey: 1])
        let cache = LocalMediaCache.shared
        // Exercise the same synchronous range bridge as Emby, including a CDN
        // rejecting larger reads and a second pass from the existing disk layout.
        for limited in [false, true] {
            let wide = RangeHTTPServer(fileExtension: "mp4", cacheKey: "wide-\(limited)",
                                       blockLength: RangeHTTPServer.embyBlockLength, readRange: { offset, length in
                if limited && length > block { throw HTTPRangeError.httpStatus(416) }
                if !limited && offset == block { precondition(length == 4 * block) }
                let start = Int(offset)
                return .init(data: data.subdata(in: start..<min(data.count, start + length)),
                             totalSize: UInt64(data.count))
            })
            let endpoint = try await wide.start()
            for _ in 0..<2 {
                var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
                request.setValue("bytes=128-", forHTTPHeaderField: "Range")
                let (body, _) = try await URLSession.shared.data(for: request)
                precondition(body == data.dropFirst(128))
                precondition(wide.networkBytes == Int64(data.count))
            }
            wide.stop()
        }
        let before = await source.calls
        for _ in 0..<2 {
            let range = try await cache.readRange(key: "disk", offset: UInt64(block-1), length: 3, fetch: source.read)
            precondition(range.data == Data([0, 1, 1]))
        }
        let after = await source.calls
        precondition(after - before == 2, "Expected second read to reuse both disk blocks")
        // A new listener and port must be able to serve a checkpoint
        // from disk even when the origin is completely unavailable.
        let resumed = RangeHTTPServer(fileExtension: "mp4", cacheKey: "disk", asyncReadRange: { _, _ in
            throw URLError(.notConnectedToInternet)
        })
        let resumedURL = try await resumed.start()
        var resumeRequest = URLRequest(url: resumedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        resumeRequest.setValue("bytes=1048575-1048577", forHTTPHeaderField: "Range")
        let (cachedBytes, response) = try await URLSession.shared.data(for: resumeRequest)
        precondition((response as? HTTPURLResponse)?.statusCode == 206 && cachedBytes == Data([0, 1, 1]))
        precondition(resumed.networkBytes == 0, "Disk hits must not register as network transfers")
        resumed.stop()
        let still = Data([1,2,3])
        cache.saveResumeFrame(still, key: "profile|a", position: 65)
        precondition(cache.resumeFrame(key: "profile|a", position: 66) == still)
        precondition(cache.resumeFrame(key: "other|a", position: 65) == nil)
        precondition(cache.resumeFrame(key: "profile|a", position: 68) == nil)
        precondition(cache.resumeFrame(key: "profile|a", position: 0) == nil)
        cache.clearVideo()
        precondition(cache.resumeFrame(key: "profile|a", position: 65) == nil)
        print("PASS: resume frame, disk reuse, ordered bytes, merged requests, cellular guard, seek cancellation; peak=\(peak)")
    }
}
"""
with tempfile.TemporaryDirectory() as folder:
    root = pathlib.Path(folder)
    (root / "Check.swift").write_text(harness)
    cache = (src / "LocalMediaCache.swift").read_text().replace(
        "FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]",
        'URL(fileURLWithPath: "' + folder + '")')
    assert "FileManager.default.urls(for: .cachesDirectory" not in cache
    (root / "LocalMediaCache.swift").write_text(cache)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library",
                    root/"Check.swift", root/"LocalMediaCache.swift", src/"RangeHTTPServer.swift",
                    src/"HTTPRangeReader.swift", "-o", root/"check"], check=True)
    subprocess.run([root/"check"], check=True, timeout=20)
