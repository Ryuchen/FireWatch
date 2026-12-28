import CryptoKit
import Foundation
import Yams

enum NativeSkills {
    case catalog, list, read(String), add(String, String?), enable(String, Bool), remove(String)
    static let invalid = APIError.http(status: 422, detail: "请检查 SKILL.md 的 YAML 头部、名称、描述与正文。")
    private static let missing = APIError.http(status: 404, detail: "技能不存在。")

    static func remote(_ source: String) async throws -> (String, String) {
        guard source.count <= 500, let url = URLComponents(string: source.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", let host = url.host, ["github.com", "raw.githubusercontent.com"].contains(host),
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else { throw invalid }
        var parts = url.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")).components(separatedBy: "/")
        guard parts.count >= 4, parts.last == "SKILL.md",
              parts.allSatisfy({ $0 != "." && $0 != ".." && $0.wholeMatch(of: /[a-zA-Z0-9_.-]+/) != nil }) else { throw invalid }
        if host == "github.com" {
            guard parts.count >= 5, parts[2] == "blob" else { throw invalid }
            parts.remove(at: 2)
        }
        let path = "https://raw.githubusercontent.com/" + parts.joined(separator: "/")
        guard let target = URL(string: path) else { throw invalid }
        var data = try await NativeHTTP.read(URLRequest(url: target, timeoutInterval: 6), limit: 65536)
        if data.starts(with: [0xef, 0xbb, 0xbf]) { data.removeFirst(3) }
        guard let text = String(data: data, encoding: .utf8) else { throw invalid }
        return (text, path)
    }

    private static func parse(_ raw: String) throws -> [String] {
        guard raw.utf8.count <= 65536, !raw.contains("\0") else { throw invalid }
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.wholeMatch(of: /---[ \t]*/) != nil,
              let end = lines.indices.dropFirst().first(where: { lines[$0].wholeMatch(of: /---[ \t]*/) != nil }) else { throw invalid }
        let header = lines[1..<end].joined(separator: "\n")
        let instructions = lines.dropFirst(end + 1).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard header.unicodeScalars.count <= 4000, !instructions.isEmpty,
              let parser = try? Yams.Parser(yaml: header) else { throw invalid }
        // Only inspect nodes. Never construct YAML objects or expand anchors from untrusted content.
        defer { withExtendedLifetime(parser) {} }
        guard let root = try? parser.singleRoot(), let fields = root.mapping else { throw invalid }
        var pending = [root]
        while let node = pending.popLast() {
            guard node.anchor == nil else { throw invalid }
            switch node {
            case .alias: throw invalid
            case .scalar: break
            case .mapping(let map):
                for (key, value) in map { pending.append(key); pending.append(value) }
            case .sequence(let items): pending.append(contentsOf: items)
            }
        }
        func field(_ key: String, _ limit: Int, optional: Bool = false) throws -> String {
            guard let value = fields[key] else {
                if optional { return "" }
                throw invalid
            }
            guard value.tag == Tag(.str), let string = value.scalar?.string else { throw invalid }
            let clean = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (optional || !clean.isEmpty), (optional ? string : clean).unicodeScalars.count <= limit else { throw invalid }
            return key == "name" ? string : clean
        }
        let name = try field("name", 64)
        guard name.wholeMatch(of: /[a-z0-9]+(?:-[a-z0-9]+)*/) != nil else { throw invalid }
        let version = SHA256.hash(data: Data(raw.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return try ["community-" + name, name, field("description", 1024), version, field("license", 256, optional: true),
                    field("compatibility", 500, optional: true), instructions]
    }

    func execute(_ db: WorkspaceDatabase, owner: String) throws -> JSONValue {
        func entry(_ row: [String: JSONValue], detail: Bool) throws -> JSONValue {
            guard let name = row["name"]?.stringValue, let id = row["id"]?.stringValue else { throw APIError.invalidResponse }
            var item = row
            if !detail { item.removeValue(forKey: "instructions") }
            item["kind"] = .text("community")
            item["command"] = .text("/" + id)
            item["enabled"] = .bool(row["enabled"]?.boolValue == true)
            item["requires_model"] = .bool(true)
            item["max_symbols"] = .number(6)
            item["prompt"] = .text("使用 \(name) 方法研究所选标的，列出证据、风险和下一步复核。")
            return .object(item)
        }
        let query = "SELECT id,name,summary,version,source,license,compatibility,instructions,enabled FROM scoped_community_skills WHERE owner=?"
        let id: String
        switch self {
        case .list, .catalog:
            let catalog = try NativeWorkspace.resource("ResearchCatalog")
            guard let builtin = catalog["skills"]?.arrayValue else { throw APIError.invalidResponse }
            let rows = try db.rows(query + " ORDER BY name", [owner])
            let installed = try rows.map { try entry($0, detail: false) }
            if case .catalog = self {
                guard var fields = catalog["research"]?.objectValue else { throw APIError.invalidResponse }
                let base = try builtin.map { item -> JSONValue in
                    guard var data = item.objectValue else { throw APIError.invalidResponse }
                    data.removeValue(forKey: "enabled")
                    data.removeValue(forKey: "kind")
                    return .object(data)
                }
                fields["skills"] = .array(base + installed.filter { $0["enabled"] == .bool(true) })
                return .object(fields)
            }
            return .object(["items": .array(builtin + installed)])
        case .read(let key): id = key
        case .add(let text, let source):
            let parsed = try Self.parse(text)
            guard let key = parsed.first else { throw Self.invalid }
            id = key
            let count = try db.rows("SELECT count(*) AS n FROM scoped_community_skills WHERE owner=?", [owner])
            guard let n = count.first?["n"]?.intValue, n < 50 else { throw APIError.http(status: 409, detail: "最多保存 50 个开源技能。") }
            try db.rows("""
                INSERT INTO scoped_community_skills(owner,id,name,summary,version,license,compatibility,instructions,source)
                VALUES (?,?,?,?,?,?,?,?,NULLIF(?,''))
                """, [owner] + parsed + [source ?? ""])
        case .enable(let key, let enabled):
            id = key
            try db.rows("UPDATE scoped_community_skills SET enabled=? WHERE owner=? AND id=?", [enabled ? "1" : "0", owner, key])
        case .remove(let key):
            try db.rows("DELETE FROM scoped_community_skills WHERE owner=? AND id=?", [owner, key])
            guard db.changes == 1 else { throw Self.missing }
            return .null
        }
        guard let row = try db.rows(query + " AND id=?", [owner, id]).first else { throw Self.missing }
        return try entry(row, detail: true)
    }
}
