import CryptoKit
import Foundation
import OSLog

/// Public report metadata only. No account sessions, report files or model credentials.
actor NativeReports {
    private let bundle: URL
    private let cache: URL
    private let refresh: @Sendable () async throws -> Data
    private var records = [String: JSONValue]()
    private var source = "bundled"
    private var retryAfter = Date.distantPast
    private var refreshTask: Task<Void, Never>?
    private let log = Logger(subsystem: "FireWatch", category: "research-index")

    init(bundle: URL, cache: URL, refresh: @escaping @Sendable () async throws -> Data = NativeReports.download) {
        self.bundle = bundle
        self.cache = cache
        self.refresh = refresh
    }

    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func download() async throws -> Data {
        guard let url = URL(string: "https://raw.githubusercontent.com/Ryuchen/FireWatch/main/research-index/reports.json") else {
            throw APIError.invalidResponse
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: 5), delegate: NoRedirect())
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.offline }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 16_000_000 else { throw APIError.invalidResponse }
            data.append(byte)
        }
        return data
    }

    private static func identifier(_ address:String) -> String {
        SHA256.hash(data: Data(address.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func decode(_ data: Data) throws -> [String: JSONValue] {
        let doc = try JSONDecoder().decode(JSONValue.self, from: data)
        guard data.count <= 16_000_000, doc["version"] == .number(1),
              let items = doc["items"]?.arrayValue, !items.isEmpty else { throw APIError.invalidResponse }
        var result = [String: JSONValue]()
        for item in items {
            guard let address = item["url"]?.stringValue, let url = URLComponents(string: address),
                  let host = url.host, !host.isEmpty, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
                  let listing = item["listing"]?.stringValue, host.lowercased() == URLComponents(string: listing)?.host?.lowercased(),
                  item["published"] == .null || item["published"]?.stringValue != nil,
                  ["title", "institution", "region", "first_seen"].allSatisfy({ item[$0]?.stringValue?.isEmpty == false })
            else { throw APIError.invalidResponse }
            let id = identifier(address)
            guard item["id"] == .text(id) else { throw APIError.invalidResponse }
            result[id] = item
        }
        return result
    }

    private func update() async throws {
        if records.isEmpty {
            records = try Self.decode(Data(contentsOf: bundle))
            if FileManager.default.fileExists(atPath: cache.path) {
                do {
                    records.merge(try Self.decode(Data(contentsOf: cache))) { _, new in new }
                    source = "cached"
                } catch {
                    log.warning("研报缓存无效，保留随应用提供的索引。")
                }
            }
        }
        if let refreshTask { return await refreshTask.value }
        guard Date() >= retryAfter else { return }
        let pending = Task { await fetchLatest() }
        refreshTask = pending
        await pending.value
        refreshTask = nil
    }

    private func fetchLatest() async {
        do {
            let data = try await refresh()
            let latest = try Self.decode(data)
            records.merge(latest) { _, new in new }
            source = "github"
            retryAfter = Date().addingTimeInterval(1800)
            do { try data.write(to: cache, options: .atomic) }
            catch { log.error("研报索引无法写入本机缓存。") }
        } catch {
            retryAfter = Date().addingTimeInterval(90)
            log.warning("研报索引更新失败，继续使用已验证的本机记录。")
        }
    }

    static func citations(_ documents: [JSONValue]) -> [JSONValue] {
        documents.map { doc in
            var item = doc.objectValue?.filter { ["id","title","institution","url","published"].contains($0.key) } ?? [:]
            item["channel"] = .text("report")
            item["provider"] = .text("research-index")
            item["status"] = .text("available")
            return .object(item)
        }
    }

    func answer(_ message: String) async throws -> (text:String, citations:[JSONValue])? {
        let parts = message.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let command = parts.first, ["/reports", "$reports", "/研报", "$研报"].contains(command.lowercased()) else { return nil }
        let query = parts.dropFirst().first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let rows = try await references(query, searchIfEmpty: true)
        let text = rows.isEmpty ? "没有匹配的研报。" : try Self.bibliography(rows)
        return (text,Self.citations(rows))
    }

    func resolve(_ input:JSONValue?) async throws -> JSONValue {
        let invalid = APIError.http(status:422,detail:"请提供至多 64 个研报编号或网址。")
        guard let keys = input?.arrayValue, keys.count <= 64 else { throw invalid }
        var seen = Set<String>()
        let ids = try keys.compactMap { value -> String? in
            guard let key = value.stringValue, key.unicodeScalars.count <= 4096 else { throw invalid }
            let id = key.hasPrefix("https://") ? Self.identifier(key) : key
            return seen.insert(id).inserted ? id:nil
        }
        if ids.contains(where:{ records[$0] == nil }) { try await update() }
        return .array(ids.compactMap { id in
            guard let row = records[id]?.objectValue else { return nil }
            return .object(row.filter { ["id","institution","title","url"].contains($0.key) })
        })
    }

    func references(_ query: String, searchIfEmpty: Bool = false) async throws -> [JSONValue] {
        let ids = query.matches(of: /\[\[report:([a-f0-9]{24})\]\]/).map { String($0.1) }
        let rows: [JSONValue]
        if ids.isEmpty {
            guard !query.contains("[[report:") else { throw APIError.http(status: 422, detail: "研报编号无效。") }
            guard searchIfEmpty else { return [] }
            let filter = query == "列出近期收录的机构研报" ? "" : String(query.unicodeScalars.prefix(200))
            let result = try await search(query: filter, institution: "", limit: 12, offset: 0)
            guard let items = result["items"]?.arrayValue else { throw APIError.invalidResponse }
            rows = items
        } else {
            try await update()
            var seen = Set<String>()
            rows = try ids.filter { seen.insert($0).inserted }.map {
                guard seen.count <= 8, let row = records[$0] else {
                    throw APIError.http(status: 422, detail: "研报索引不存在或超过 8 篇。")
                }
                return row
            }
        }
        return rows
    }

    static func bibliography(_ rows: [JSONValue]) throws -> String {
        guard !rows.isEmpty else { return "" }
        let links = try rows.map { row in
            guard let title = row["title"]?.stringValue, let url = row["url"]?.stringValue,
                  let institution = row["institution"]?.stringValue else { throw APIError.invalidResponse }
            let escaped = title.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            return "- [\(escaped)](<\(url)>) · \(institution)"
        }
        return "\n\n### 机构研报索引引用\n\n" + links.joined(separator: "\n")
    }

    func search(query: String, institution: String, limit: Int, offset: Int) async throws -> JSONValue {
        guard (1...50).contains(limit), offset >= 0, query.unicodeScalars.count <= 200, institution.unicodeScalars.count <= 120 else {
            throw APIError.http(status: 422, detail: "研报筛选条件或分页超出范围")
        }
        try await update()
        let terms = query.split(whereSeparator: \.isWhitespace)
        let institutions = Set(records.values.compactMap { $0["institution"]?.stringValue }).sorted()
        let matches = records.filter { _, row in
            if !institution.isEmpty && row["institution"] != .text(institution) { return false }
            let content = ["title", "institution", "region"].compactMap { row[$0]?.stringValue }.joined(separator: " ")
            return terms.allSatisfy { content.range(of: String($0), options: .caseInsensitive) != nil }
        }.sorted { left, right in
            func date(_ row: JSONValue) -> String { row["published"]?.stringValue ?? row["first_seen"]?.stringValue ?? "" }
            return (date(left.value), left.key) > (date(right.value), right.key)
        }
        return .object(["total": .number(Double(matches.count)), "source": .text(source),
                        "institutions": .array(institutions.map(JSONValue.text)),
                        "items": .array(matches.dropFirst(offset).prefix(limit).map(\.value))])
    }
}
