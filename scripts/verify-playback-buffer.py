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
        return .init(data: data.subdata(in: Int(offset)..<min(data.count, Int(offset)+count)),
                     totalSize: UInt64(data.count))
    }
}
@main struct Check {
    static func main() async throws {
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
        async let a: Void = fetch(100, block-1)
        async let b: Void = fetch(100, block-1)
        _ = try await (a,b)
        let calls = await source.calls
        precondition(calls == 2, "Expected shared size + data reads; got \(calls)")
        try await fetch(12345, data.count-17)
        let peak = await source.peak
        precondition((2...3).contains(peak))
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
        let before = await source.calls
        for _ in 0..<2 {
            let range = try await cache.readRange(key: "disk", offset: UInt64(block-1), length: 3, fetch: source.read)
            precondition(range.data == Data([0, 1, 1]))
        }
        let after = await source.calls
        precondition(after - before == 2, "Expected second read to reuse both disk blocks")
        print("PASS: disk reuse, ordered bytes, merged requests, cellular guard, seek cancellation; peak=\(peak)")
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
