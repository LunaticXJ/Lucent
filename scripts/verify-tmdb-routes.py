"""Run the production route selection with a local URLProtocol and no external traffic."""
from pathlib import Path
import tempfile, subprocess
root = Path(__file__).resolve().parents[1] / 'Sources/LucentApp'
routes = (root/'TMDBService.swift').read_text().split('// Keep the canonical URL')[1].split('\n',1)[1]
routes = routes.replace('configuration: .ephemeral','configuration: Stub.config')
source = (root/'ArtworkDiskStore.swift').read_text() + '\n' + routes + r'''
final class Stub: URLProtocol, @unchecked Sendable {
    static var config: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Stub.self]
        return c
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let proxy = url.host == "tmdb.398000.xyz"
        if url.path == "/3/configuration" {
            precondition(request.value(forHTTPHeaderField:"Authorization") == nil)
        } else if url.path == "/3/movie/1" {
            precondition(url.query == "language=zh-CN" && request.value(forHTTPHeaderField:"Authorization") == "Bearer fixture")
        }
        if url.host == "image.tmdb.org" || url.host == "api.themoviedb.org" || (url.host == "api.tmdb.org" && url.path == "/3/movie/1") {
            client!.urlProtocol(self,didFailWithError:URLError(.timedOut))
            return
        }
        if proxy { precondition(request.value(forHTTPHeaderField:"X-Lucent-Client") == "Lucent") }
        let status = url.path == "/3/configuration" ? 401 : url.path == "/3/movie/2" ? 429 : 200
        let type = url.path.hasPrefix("/t/p") ? "image/jpeg" : "application/json"
        client!.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:["Content-Type":type])!,cacheStoragePolicy:.notAllowed)
        client!.urlProtocol(self,didLoad:Data("{}".utf8))
        client!.urlProtocolDidFinishLoading(self)
    }
}
@main struct Test {
    static func main() async throws {
        let defaults = UserDefaults.standard
        // Upgrades must ignore both custom hosts and a previously disabled relay.
        defaults.setVolatileDomain(["tmdbRelayEnabled": false, "tmdbAPIBase": "https://old.example",
                                    "tmdbImageBase": "https://old.example"], forName: "LucentTest")
        var r = URLRequest(url:URL(string:"https://api.themoviedb.org/3/movie/1?language=zh-CN")!)
        r.setValue("Bearer fixture",forHTTPHeaderField:"Authorization")
        let (_, api) = try await TMDBRoutes.shared.data(for:r)
        precondition(api.url?.host == "tmdb.398000.xyz")
        let (_, pic) = try await TMDBRoutes.shared.data(for: URLRequest(url:URL(string:"https://image.tmdb.org/t/p/w342/test.jpg")!))
        precondition(pic.url?.host == "tmdb.398000.xyz")
        let (_, limited) = try await TMDBRoutes().data(for:URLRequest(url:URL(string:"https://api.themoviedb.org/3/movie/2")!))
        precondition((limited as? HTTPURLResponse)?.statusCode == 429 && limited.url?.host == "api.tmdb.org")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let disk = ArtworkDiskStore(root:dir, limit:8, trimInterval:0)
        let data = Data(repeating:1,count:4)
        await disk.store(data,key:"a")
        await disk.store(data,key:"b")
        try await Task.sleep(nanoseconds:50_000_000)
        _ = await disk.read("a")
        await disk.store(data,key:"c")
        let a = await disk.read("a"), b = await disk.read("b")
        precondition(a == data && b == nil)
        print("PASS: API/image fallback, query and authorization, rate limit, LRU")
    }
}
'''
with tempfile.TemporaryDirectory() as d:
    src = Path(d)/'test.swift'
    src.write_text(source)
    subprocess.run(['swiftc','-parse-as-library',str(src),'-o',d+'/check'],check=True)
    subprocess.run([d+'/check'],check=True)
