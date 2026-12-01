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

    static let group = "group.com.lucent.app.tvos"
    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("TopShelf", isDirectory: true)
    }
    static func read(from directory: URL) -> Self? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("recent.json")) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func write(to directory: URL) throws {
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent("recent.json"), options: .atomic)
    }
}
