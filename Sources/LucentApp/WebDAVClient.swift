import Foundation

enum WebDAVClient {
    static func contents(source: WebDAVSource, password: String?, path: String) async throws -> [SourceDirectoryEntry] {
        if source.isFTP {
            return try await Task.detached(priority: .userInitiated) {
                try FTPTransfer(source: source, password: password, directory: path).list(path)
            }.value
        }
        guard let base = URL(string: source.baseAddress),
              !path.split(separator: "/").contains("..") else { throw WebDAVError.invalidAddress }
        var directory = path.split(separator: "/").reduce(base) { $0.appendingPathComponent(String($1), isDirectory: true) }
        if !directory.hasDirectoryPath { directory.appendPathComponent("") }
        var request = authenticatedRequest(url: directory, source: source, password: password)
        request.httpMethod = "PROPFIND"
        request.timeoutInterval = 25
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("<?xml version=\"1.0\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/><d:getlastmodified/><d:getcontentlength/></d:prop></d:propfind>".utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw WebDAVError.requestFailed }
        guard response.statusCode == 207 else { throw WebDAVError.directoryStatus(response.statusCode) }
        var seen = Set<String>()
        return try DAVResponseParser(data: data).parse().compactMap { entry in
            // Some DAV servers mix raw Unicode with existing percent escapes.
            // Foundation's automatic repair double-escapes %20 in that case.
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
            guard let href = entry.href.trimmingCharacters(in: .whitespacesAndNewlines).addingPercentEncoding(withAllowedCharacters: allowed),
                  let url = URL(string: href, relativeTo: directory)?.absoluteURL,
                  url.scheme?.lowercased() == base.scheme?.lowercased(),
                  url.host?.lowercased() == base.host?.lowercased(),
                  effectivePort(url) == effectivePort(base),
                  url.user == nil, url.password == nil,
                  let relative = relativePath(url: url, base: base), !relative.isEmpty,
                  !relative.split(separator: "/").contains(".."), relative != path,
                  (relative as NSString).deletingLastPathComponent == path,
                  seen.insert(relative).inserted,
                  entry.isDirectory || SourceDirectoryEntry.videoExtensions.contains(url.pathExtension.lowercased()) else { return nil }
            return SourceDirectoryEntry(name: url.lastPathComponent, path: relative, isDirectory: entry.isDirectory,
                                        modifiedAt: entry.modifiedAt, sizeBytes: entry.sizeBytes)
        }
    }

    static func scan(source: WebDAVSource, password: String?) async throws -> [String] {
        if source.isFTP {
            var directories = [""]
            var paths: [String] = []
            while let path = directories.popLast() {
                try Task.checkCancellation()
                for entry in try await contents(source: source, password: password, path: path) {
                    if entry.isDirectory { directories.append(entry.path) } else { paths.append(entry.path) }
                    guard paths.count + directories.count <= 50000 else { throw WebDAVError.tooManyFiles }
                }
            }
            return paths
        }
        guard let base = URL(string: source.baseAddress) else { throw WebDAVError.invalidAddress }
        var pending = [base]
        var visited = Set<String>()
        var files: [String] = []
        let allowed: Set<String> = ["mp4", "m4v", "mov", "mkv", "avi", "ts", "webm",
                                    "m2ts", "mts", "wmv", "flv", "vob", "mpg", "mpeg", "ogv", "iso"]
        while let directory = pending.popLast() {
            guard visited.insert(directory.absoluteString).inserted else { continue }
            var request = authenticatedRequest(url: directory, source: source, password: password)
            request.httpMethod = "PROPFIND"
            request.setValue("1", forHTTPHeaderField: "Depth")
            request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("<?xml version=\"1.0\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/><d:getlastmodified/><d:getcontentlength/></d:prop></d:propfind>".utf8)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 207 else { throw WebDAVError.requestFailed }
            let parser = DAVResponseParser(data: data)
            let entries = try parser.parse()
            for entry in entries {
                guard let url = URL(string: entry.href, relativeTo: directory)?.absoluteURL,
                      url.scheme == base.scheme, url.host == base.host,
                      let relative = relativePath(url: url, base: base), !relative.isEmpty else { continue }
                if entry.isDirectory {
                    pending.append(url)
                } else if allowed.contains(url.pathExtension.lowercased()) {
                    files.append(relative)
                }
                if files.count > 50_000 || visited.count > 50_000 { throw WebDAVError.tooManyFiles }
            }
        }
        return files
    }

    static func readRange(source: WebDAVSource, password: String?, path: String,
                          offset: UInt64, length: Int) throws -> SMBScanner.RangeResult {
        guard let url = fileURL(source: source, path: path) else { throw WebDAVError.invalidAddress }
        if source.isFTP {
            let parts = path.split(separator: "/")
            guard let file = parts.last, !parts.contains("..") else { throw WebDAVError.invalidAddress }
            let transfer = try FTPTransfer(source: source, password: password, directory: parts.dropLast().joined(separator: "/"))
            return try transfer.range(String(file), offset: offset, length: length)
        }
        let headers: [String: String]
        if source.username.isEmpty {
            headers = [:]
        } else {
            let credential = "\(source.username):\(password ?? "")"
            headers = ["Authorization": "Basic \(Data(credential.utf8).base64EncodedString())"]
        }
        return try HTTPRangeReader.read(url: url, headers: headers, offset: offset, length: length)
    }

    static func downloadRequest(source: WebDAVSource, password: String?, path: String) -> URLRequest? {
        guard let url = fileURL(source: source, path: path) else { return nil }
        return authenticatedRequest(url: url, source: source, password: password)
    }

    private static func authenticatedRequest(url: URL, source: WebDAVSource, password: String?) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        if !source.username.isEmpty {
            let credential = "\(source.username):\(password ?? "")"
            request.setValue("Basic \(Data(credential.utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private static func fileURL(source: WebDAVSource, path: String) -> URL? {
        guard !path.isEmpty, !path.split(separator: "/").contains(".."),
              let base = URL(string: source.baseAddress) else { return nil }
        return path.split(separator: "/").reduce(base) { $0.appendingPathComponent(String($1)) }
    }

    private static func effectivePort(_ url: URL) -> Int {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }

    private static func relativePath(url: URL, base: URL) -> String? {
        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard url.path.hasPrefix(basePath) else { return nil }
        return String(url.path.dropFirst(basePath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

private final class DAVResponseParser: NSObject, XMLParserDelegate {
    struct Entry {
        let href: String
        let isDirectory: Bool
        var modifiedAt: Date?
        var sizeBytes: Int64?
    }
    private let parser: XMLParser
    private var entries: [Entry] = []
    private var href = ""
    private var isDirectory = false
    private var capturingHref = false
    private var capturingLastModified = false
    private var capturingContentLength = false
    private var lastModifiedText = ""
    private var contentLengthText = ""
    private var modifiedAt: Date?
    private var sizeBytes: Int64?

    init(data: Data) {
        parser = XMLParser(data: data)
        super.init()
        parser.delegate = self
    }

    func parse() throws -> [Entry] {
        guard parser.parse() else { throw parser.parserError ?? WebDAVError.requestFailed }
        return entries
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = elementName.split(separator: ":").last?.lowercased() ?? ""
        if name == "response" {
            href = ""; isDirectory = false
            lastModifiedText = ""; contentLengthText = ""
            modifiedAt = nil; sizeBytes = nil
        }
        if name == "href" { capturingHref = true }
        if name == "collection" { isDirectory = true }
        if name == "getlastmodified" { capturingLastModified = true; lastModifiedText = "" }
        if name == "getcontentlength" { capturingContentLength = true; contentLengthText = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturingHref { href += string }
        if capturingLastModified { lastModifiedText += string }
        if capturingContentLength { contentLengthText += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.split(separator: ":").last?.lowercased() ?? ""
        if name == "href" { capturingHref = false }
        if name == "getlastmodified" {
            capturingLastModified = false
            let text = lastModifiedText.trimmingCharacters(in: .whitespacesAndNewlines)
            modifiedAt = Self.parseWebDAVDate(text)
        }
        if name == "getcontentlength" {
            capturingContentLength = false
            sizeBytes = Int64(contentLengthText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if name == "response", !href.isEmpty {
            entries.append(Entry(href: href, isDirectory: isDirectory, modifiedAt: modifiedAt, sizeBytes: sizeBytes))
        }
    }

    /// WebDAV 常见两种时间格式：RFC 1123 与 ISO 8601。
    private static func parseWebDAVDate(_ text: String) -> Date? {
        let rfc1123 = DateFormatter()
        rfc1123.locale = Locale(identifier: "en_US_POSIX")
        rfc1123.timeZone = TimeZone(identifier: "GMT")
        rfc1123.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = rfc1123.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }
}

private enum WebDAVError: LocalizedError {
    case invalidAddress, requestFailed, tooManyFiles
    case directoryStatus(Int)
    var errorDescription: String? {
        switch self {
        case .invalidAddress: "WebDAV 地址无效。"
        case .requestFailed: "无法读取 WebDAV 目录。"
        case .directoryStatus(let code): "无法读取 WebDAV 目录（HTTP \(code)）。"
        case .tooManyFiles: "片源过大，请选择较小的目录。"
        }
    }
}

import Darwin

// FTP shares the persisted network directory record and keychain with WebDAV.
// Passive data connections always use the control peer, never a PASV-provided host.
private final class FTPChannel {
    let fd: Int32

    init(host: String, port: Int) throws {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0, let first = list else {
            throw URLError(.cannotFindHost)
        }
        defer { freeaddrinfo(first) }
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let current = node {
            let address = current.pointee
            node = address.ai_next
            let socketFD = socket(address.ai_family, SOCK_STREAM, 0)
            guard socketFD >= 0 else { continue }
            var timeout = timeval(tv_sec: 20, tv_usec: 0)
            var enabled: Int32 = 1
            setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &enabled, 4)
            setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(socketFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            if connect(socketFD, address.ai_addr, address.ai_addrlen) == 0 {
                fd = socketFD
                return
            }
            Darwin.close(socketFD)
        }
        throw URLError(.cannotConnectToHost)
    }

    deinit { Darwin.close(fd) }

    func read(_ limit: Int) throws -> Data {
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 65536)
        while data.count < limit {
            try Task.checkCancellation()
            let count = recv(fd, &bytes, min(65536, limit - data.count), 0)
            guard count >= 0 else { throw URLError(.networkConnectionLost) }
            if count == 0 { break }
            data.append(contentsOf: bytes.prefix(count))
        }
        return data
    }

    func reply(_ command: String? = nil) throws -> String {
        if let command {
            guard !command.utf8.contains(where: { $0 < 32 }) else { throw URLError(.badURL) }
            let bytes = Array((command + "\r\n").utf8)
            try bytes.withUnsafeBytes { buffer in
                var sent = 0
                while sent < buffer.count {
                    let n = send(fd, buffer.baseAddress!.advanced(by: sent), buffer.count - sent, 0)
                    guard n > 0 else { throw URLError(.networkConnectionLost) }
                    sent += n
                }
            }
        }
        var prefix: String?
        for _ in 0..<128 {
            var line = [UInt8]()
            while line.count < 8192 {
                var byte: UInt8 = 0
                guard recv(fd, &byte, 1, 0) == 1 else { throw URLError(.networkConnectionLost) }
                if byte == 10 { break }
                if byte != 13 { line.append(byte) }
            }
            let result = String(decoding: line, as: UTF8.self)
            if prefix == nil { prefix = String(result.prefix(3)) + " " }
            if let prefix, result.hasPrefix(prefix) { return result }
        }
        throw URLError(.badServerResponse)
    }
}

private struct FTPTransfer {
    let control: FTPChannel
    let host: String

    init(source: WebDAVSource, password: String?, directory: String) throws {
        guard let url = URLComponents(string: source.baseAddress), let server = url.host,
              !directory.split(separator: "/").contains("..") else { throw URLError(.badURL) }
        host = server
        control = try FTPChannel(host: server, port: url.port ?? 21)
        guard try control.reply().hasPrefix("220") else { throw URLError(.badServerResponse) }
        let user = source.username.isEmpty ? "anonymous" : source.username
        var login = try control.reply("USER " + user)
        if login.hasPrefix("331") { login = try control.reply("PASS " + (password ?? "")) }
        guard login.hasPrefix("230") else { throw URLError(.userAuthenticationRequired) }
        _ = try control.reply("OPTS UTF8 ON")
        guard try control.reply("TYPE I").hasPrefix("2") else { throw URLError(.badServerResponse) }
        let path = (url.path + "/" + directory).split(separator: "/").joined(separator: "/")
        guard try control.reply("CWD /" + path).hasPrefix("250") else { throw URLError(.fileDoesNotExist) }
    }

    func passive() throws -> FTPChannel {
        let response = try control.reply("EPSV")
        let port: Int
        if response.hasPrefix("229"), let part = response.split(separator: "(").last?.split(separator: ")").first,
           let separator = part.first, let number = part.split(separator: separator).last.flatMap({ Int($0) }) {
            port = number
        } else {
            let reply = try control.reply("PASV")
            let fields = reply.split(separator: "(").last?.split(separator: ")").first?.split(separator: ",").compactMap { UInt8($0) } ?? []
            guard reply.hasPrefix("227"), fields.count == 6 else { throw URLError(.badServerResponse) }
            port = Int(fields[4]) * 256 + Int(fields[5])
        }
        guard port > 0 && port <= 65535 else { throw URLError(.badServerResponse) }
        return try FTPChannel(host: host, port: port)
    }

    func list(_ path: String) throws -> [SourceDirectoryEntry] {
        var channel = try passive()
        var response = try control.reply("MLSD")
        let machine = response.hasPrefix("1")
        if !machine {
            channel = try passive()
            response = try control.reply("LIST")
        }
        guard response.hasPrefix("1") else { throw URLError(.cannotParseResponse) }
        let limit = 32 * 1024 * 1024
        let data = try channel.read(limit)
        guard data.count < limit, try control.reply().hasPrefix("2") else { throw URLError(.badServerResponse) }
        return String(decoding: data, as: UTF8.self).split(whereSeparator: { $0.isNewline }).compactMap { row in
            let name: String
            let folder: Bool
            let size: Int64?
            if machine {
                let parts = row.split(separator: " ", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                let facts = parts[0].lowercased().split(separator: ";")
                folder = facts.contains("type=dir")
                guard folder || facts.contains("type=file") else { return nil }
                size = facts.first { $0.hasPrefix("size=") }.flatMap { Int64($0.dropFirst(5)) }
                name = String(parts[1])
            } else {
                let parts = row.split(maxSplits: 8, whereSeparator: { $0.isWhitespace })
                guard parts.count == 9, row.first == "d" || row.first == "-" else { return nil }
                folder = row.first == "d"
                size = Int64(parts[4])
                name = String(parts[8])
            }
            guard name != ".", name != "..", !name.contains("/"),
                  folder || SourceDirectoryEntry.videoExtensions.contains((name as NSString).pathExtension.lowercased()) else { return nil }
            let relative = path.isEmpty ? name : path + "/" + name
            return SourceDirectoryEntry(name: name, path: relative, isDirectory: folder, sizeBytes: size)
        }
    }

    func range(_ name: String, offset: UInt64, length: Int) throws -> SMBScanner.RangeResult {
        let reply = try control.reply("SIZE " + name)
        guard reply.hasPrefix("213 "), let total = UInt64(reply.dropFirst(4)), length > 0 else { throw URLError(.badServerResponse) }
        guard offset < total else { return .init(data: Data(), totalSize: total) }
        let channel = try passive()
        if offset > 0 {
            guard try control.reply("REST " + String(offset)).hasPrefix("350") else { throw URLError(.unsupportedURL) }
        }
        guard try control.reply("RETR " + name).hasPrefix("1") else { throw URLError(.cannotOpenFile) }
        let count = Int(min(total - offset, UInt64(length)))
        let data = try channel.read(count)
        guard data.count == count else { throw URLError(.networkConnectionLost) }
        return .init(data: data, totalSize: total)
    }
}
