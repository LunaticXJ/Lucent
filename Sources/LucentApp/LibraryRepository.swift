import Foundation
import SQLite3

final class LibraryRepository: @unchecked Sendable {
    private let queue = DispatchQueue(label: "lucent.library.database", qos: .utility)
    private struct Write: @unchecked Sendable { let snapshot: LibrarySnapshot }
    private let connection: OpaquePointer
    private var persistedItems: [UUID: MediaItem] = [:]
    private var persistedConfiguration: Data?
    var hasStoredConfiguration: Bool { persistedConfiguration != nil }
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(url.path, &pointer,
                              SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
                              nil) == SQLITE_OK, let pointer else {
            if let pointer { sqlite3_close(pointer) }
            throw DatabaseError.open
        }
        connection = pointer
        do {
            let versionStatement = try prepare("PRAGMA user_version")
            let version = sqlite3_step(versionStatement) == SQLITE_ROW ? sqlite3_column_int(versionStatement, 0) : 0
            sqlite3_finalize(versionStatement)
            guard version <= 3 else { throw DatabaseError.unsupportedVersion }
            try execute("PRAGMA journal_mode=WAL")
            try execute("CREATE TABLE IF NOT EXISTS media_items (id TEXT PRIMARY KEY, payload BLOB NOT NULL)")
            try execute("CREATE TABLE IF NOT EXISTS configuration (key TEXT PRIMARY KEY, payload BLOB NOT NULL)")
            try execute("CREATE TABLE IF NOT EXISTS playback_states (profile_id TEXT NOT NULL, item_id TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(profile_id,item_id))")
            try execute("CREATE TABLE IF NOT EXISTS media_people (person_id INTEGER NOT NULL, item_id TEXT NOT NULL, PRIMARY KEY(person_id,item_id)) WITHOUT ROWID")
            try execute("CREATE INDEX IF NOT EXISTS media_people_by_item ON media_people(item_id)")
            if version < 3 {
                // Backfill older libraries once, from their existing metadata.
                try execute("BEGIN IMMEDIATE TRANSACTION")
                do {
                    try execute("DELETE FROM media_people")
                    let rows = try prepare("SELECT payload FROM media_items")
                    defer { sqlite3_finalize(rows) }
                    let decoder = JSONDecoder()
                    while true {
                        let result = sqlite3_step(rows)
                        if result == SQLITE_DONE { break }
                        guard result == SQLITE_ROW, let data = columnData(rows, index: 0) else { throw DatabaseError.read }
                        try updatePeople(decoder.decode(MediaItem.self, from: data))
                    }
                    try execute("PRAGMA user_version=3")
                    try execute("COMMIT")
                } catch {
                    try? execute("ROLLBACK")
                    throw error
                }
            }
        } catch {
            sqlite3_close(pointer)
            throw error
        }
    }

    deinit { sqlite3_close(connection) }

    func load() throws -> LibrarySnapshot { try queue.sync { try loadIsolated() } }

    private func loadIsolated() throws -> LibrarySnapshot {
        var items: [MediaItem] = []
        let itemStatement = try prepare("SELECT payload FROM media_items")
        defer { sqlite3_finalize(itemStatement) }
        while sqlite3_step(itemStatement) == SQLITE_ROW {
            guard let data = columnData(itemStatement, index: 0) else { throw DatabaseError.read }
            let item = try JSONDecoder().decode(MediaItem.self, from: data)
            items.append(item)
            persistedItems[item.id] = item
        }
        let configStatement = try prepare("SELECT payload FROM configuration WHERE key='library'")
        defer { sqlite3_finalize(configStatement) }
        if sqlite3_step(configStatement) == SQLITE_ROW,
           let data = columnData(configStatement, index: 0) {
            persistedConfiguration = data
            var snapshot = try JSONDecoder().decode(LibrarySnapshot.self, from: data)
            snapshot.items = items
            let states = try prepare("SELECT profile_id,item_id,payload FROM playback_states")
            defer { sqlite3_finalize(states) }
            while sqlite3_step(states) == SQLITE_ROW {
                guard let profileText = sqlite3_column_text(states, 0), let itemText = sqlite3_column_text(states, 1),
                      let profileID = UUID(uuidString: String(cString: profileText)),
                      let itemID = UUID(uuidString: String(cString: itemText)),
                      let index = snapshot.viewerProfiles?.firstIndex(where: { $0.id == profileID }),
                      let data = columnData(states, index: 2) else { continue }
                snapshot.viewerProfiles?[index].playbackStates[itemID] = try JSONDecoder().decode(ProfilePlaybackState.self, from: data)
            }
            return snapshot
        }
        return LibrarySnapshot(items: items, folders: [], smbSources: [], webDAVSources: [],
                               jellyfinSources: [], embySources: [], plexSources: [],
                               cloudSources: [],
                               dlnaSources: [],
                               collections: [], smartPlaylists: [], libraryConfigUpdatedAt: nil,
                               viewerProfiles: [], activeProfileID: nil)
    }

    func save(_ snapshot: LibrarySnapshot) throws { try queue.sync { try saveIsolated(snapshot) } }
    func saveAsync(_ snapshot: LibrarySnapshot) async throws {
        let write = Write(snapshot: snapshot)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try self.saveIsolated(write.snapshot); continuation.resume() }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    func flush() async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }
    private static let fallbackQueue = DispatchQueue(label: "lucent.library.json-fallback", qos: .utility)
    static func saveJSON(_ snapshot: LibrarySnapshot, to url: URL, onError: @escaping @Sendable (String) -> Void) {
        let write = Write(snapshot: snapshot)
        fallbackQueue.async {
            do { try JSONEncoder().encode(write.snapshot).write(to: url, options: .atomic) }
            catch { onError(error.localizedDescription) }
        }
    }
    func enqueue(_ snapshot: LibrarySnapshot, onError: @escaping @Sendable (String) -> Void) {
        let write = Write(snapshot: snapshot)
        queue.async { do { try self.saveIsolated(write.snapshot) } catch { onError(error.localizedDescription) } }
    }
    func enqueueItem(_ item: MediaItem, profileID: UUID?, onError: @escaping @Sendable (String) -> Void) {
        queue.async {
            do {
                try self.execute("BEGIN IMMEDIATE TRANSACTION")
                let statement = try self.prepare("INSERT INTO media_items(id,payload) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload")
                defer { sqlite3_finalize(statement) }
                try self.bind(item.id.uuidString, to: statement, index: 1)
                try self.bind(JSONEncoder().encode(item), to: statement, index: 2)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw DatabaseError.write }
                try self.updatePeople(item)
                if let profileID {
                    let update = try self.prepare("INSERT INTO playback_states(profile_id,item_id,payload) VALUES(?,?,?) ON CONFLICT(profile_id,item_id) DO UPDATE SET payload=excluded.payload")
                    defer { sqlite3_finalize(update) }
                    try self.bind(profileID.uuidString, to: update, index: 1)
                    try self.bind(item.id.uuidString, to: update, index: 2)
                    try self.bind(JSONEncoder().encode(ProfilePlaybackState(item: item)), to: update, index: 3)
                    guard sqlite3_step(update) == SQLITE_DONE else { throw DatabaseError.write }
                }
                try self.execute("COMMIT")
                self.persistedItems[item.id] = item
            } catch {
                try? self.execute("ROLLBACK")
                onError(error.localizedDescription)
            }
        }
    }
    private func saveIsolated(_ snapshot: LibrarySnapshot) throws {
        let encoder = JSONEncoder()
        var configuration = snapshot
        configuration.items = []
        let configurationData = try encoder.encode(configuration)
        let currentIDs = Set(snapshot.items.map(\.id))
        try execute("BEGIN IMMEDIATE TRANSACTION")
        do {
            let upsert = try prepare("INSERT INTO media_items(id,payload) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload")
            defer { sqlite3_finalize(upsert) }
            for item in snapshot.items where persistedItems[item.id] != item {
                let data = try encoder.encode(item)
                sqlite3_reset(upsert)
                sqlite3_clear_bindings(upsert)
                try bind(item.id.uuidString, to: upsert, index: 1)
                try bind(data, to: upsert, index: 2)
                guard sqlite3_step(upsert) == SQLITE_DONE else { throw DatabaseError.write }
                try updatePeople(item)
            }
            let remove = try prepare("DELETE FROM media_items WHERE id=?")
            defer { sqlite3_finalize(remove) }
            for id in persistedItems.keys where !currentIDs.contains(id) {
                try removePeople(id)
                sqlite3_reset(remove)
                sqlite3_clear_bindings(remove)
                try bind(id.uuidString, to: remove, index: 1)
                guard sqlite3_step(remove) == SQLITE_DONE else { throw DatabaseError.write }
            }
            if persistedConfiguration != configurationData {
                let upsertConfig = try prepare("INSERT INTO configuration(key,payload) VALUES('library',?) ON CONFLICT(key) DO UPDATE SET payload=excluded.payload")
                defer { sqlite3_finalize(upsertConfig) }
                try bind(configurationData, to: upsertConfig, index: 1)
                guard sqlite3_step(upsertConfig) == SQLITE_DONE else { throw DatabaseError.write }
            }
            try execute("DELETE FROM playback_states")
            try execute("COMMIT")
            persistedItems = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.id, $0) })
            persistedConfiguration = configurationData
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func removePeople(_ id: UUID) throws {
        let statement = try prepare("DELETE FROM media_people WHERE item_id=?")
        defer { sqlite3_finalize(statement) }
        try bind(id.uuidString, to: statement, index: 1)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw DatabaseError.write }
    }

    // Called inside the same transaction as the media item. Progress-only
    // changes do not rewrite the credits for every episode.
    private func updatePeople(_ item: MediaItem) throws {
        let old = persistedItems[item.id]?.metadata?.cast
        let cast = item.metadata?.cast
        guard old != cast else { return }
        if old?.isEmpty == false { try removePeople(item.id) }
        guard let cast, !cast.isEmpty else { return }
        let statement = try prepare("INSERT INTO media_people(person_id,item_id) VALUES(?,?)")
        defer { sqlite3_finalize(statement) }
        for id in Set(cast.map(\.id)) where id > 0 {
            sqlite3_reset(statement)
            try bind(item.id.uuidString, to: statement, index: 2)
            guard sqlite3_bind_int64(statement, 1, Int64(id)) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_DONE else { throw DatabaseError.write }
        }
    }

    func works(personID: Int) async throws -> Set<UUID> {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let query = try self.prepare("SELECT item_id FROM media_people WHERE person_id=?")
                    defer { sqlite3_finalize(query) }
                    guard sqlite3_bind_int64(query, 1, Int64(personID)) == SQLITE_OK else { throw DatabaseError.read }
                    var ids = Set<UUID>()
                    while true {
                        let result = sqlite3_step(query)
                        if result == SQLITE_DONE { break }
                        guard result == SQLITE_ROW, let key = sqlite3_column_text(query, 0),
                              let id = UUID(uuidString: String(cString: key)) else { throw DatabaseError.read }
                        ids.insert(id)
                    }
                    continuation.resume(returning: ids)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else { throw DatabaseError.write }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw DatabaseError.write }
        return statement
    }

    private func bind(_ value: String, to statement: OpaquePointer, index: Int32) throws {
        guard sqlite3_bind_text(statement, index, value, -1, transient) == SQLITE_OK else {
            throw DatabaseError.write
        }
    }

    private func bind(_ value: Data, to statement: OpaquePointer, index: Int32) throws {
        let status = value.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(value.count), transient)
        }
        guard status == SQLITE_OK else { throw DatabaseError.write }
    }

    private func columnData(_ statement: OpaquePointer, index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(statement, index) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
    }
}

private enum DatabaseError: LocalizedError {
    case open, read, write, unsupportedVersion
    var errorDescription: String? {
        switch self {
        case .open: "无法打开媒体库数据库。"
        case .read: "媒体库数据库包含无法读取的数据。"
        case .write: "无法写入媒体库数据库。"
        case .unsupportedVersion: "媒体库由更新版本的 Lucent 创建，当前版本无法打开。"
        }
    }
}
