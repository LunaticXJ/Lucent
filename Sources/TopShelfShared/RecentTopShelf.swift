import Foundation

struct RecentTopShelf: Codable, Equatable {
    struct Poster: Codable, Equatable {
        let id: String
        let title: String
        let filename: String

        var detailURL: URL? {
            var components = URLComponents()
            components.scheme = "lucent-tv"
            components.host = "recent"
            components.queryItems = [.init(name: "id", value: id)]
            return components.url
        }
    }

    let catalogID: String
    let profileID: UUID?
    let posters: [Poster]

    static let group = Bundle.main.object(forInfoDictionaryKey: "LucentTVGroup") as? String
        ?? "group.com.lucent.app.tvos"
    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Caches", isDirectory: true)
            .appendingPathComponent("TopShelf", isDirectory: true)
    }
    static let homeURL = URL(string: "lucent-tv://home")

    static func emptyArtworkDirectory(in directory: URL) -> URL {
        directory.appendingPathComponent("EmptyArtwork", isDirectory: true)
    }

    static func emptyArtworkSelection(in directory: URL) -> URL {
        emptyArtworkDirectory(in: directory).appendingPathComponent("selected.txt")
    }

    // Use a fresh cache key for the enlarged, gradient-backed artwork.
    static let originalArtworkName = "AppIconTVOriginal-v3"

    static func emptyArtwork(in directory: URL) -> URL? {
        guard let name = try? String(contentsOf: emptyArtworkSelection(in: directory), encoding: .utf8),
              ["AppIconTVGraphiteRose", "AppIconTVMintFold", originalArtworkName].contains(name) else { return nil }
        let image = emptyArtworkDirectory(in: directory).appendingPathComponent(name + ".jpg")
        return FileManager.default.fileExists(atPath: image.path) ? image : nil
    }

    static func read(from directory: URL) -> Self? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("recent.json")) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func write(to directory: URL) throws {
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent("recent.json"), options: .atomic)
    }
}
