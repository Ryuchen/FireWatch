import Foundation

enum NativeAgent {
    case read, save, export, preview

    init?(path: String, method: String) {
        switch (method, path) {
        case ("GET", "/api/agent/prompt"): self = .read
        case ("PUT", "/api/agent/prompt"): self = .save
        case ("GET", "/api/agent/Agent.json"): self = .export
        case ("POST", "/api/agent/prompt/import"): self = .preview
        default: return nil
        }
    }

    private static let invalid = APIError.http(status: 422, detail: "请检查 Agent 名称、区块和字段格式。")
    private static let structure = #"(?m)^ *(?:#{1,6}(?:\s|$)|\x60{3}|~~~|>(?:\s|$)|[-+*]\s|\d{1,9}[.)]\s|[-*_]{3,}\s*$|[=-]+\s*$|</?[a-zA-Z])"#

    private func text(_ raw: JSONValue?, name: Bool = false) throws -> String {
        guard let value = raw?.stringValue?.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines),
              (1...(name ? 60 : 520)).contains(value.unicodeScalars.count),
              value.range(of: #"[\x00-\x08\x0b-\x1f\x7f]"#, options: .regularExpression) == nil else { throw Self.invalid }
        if name {
            guard !value.contains("\n"), !value.contains("\t") else { throw Self.invalid }
        } else if value.range(of: Self.structure, options: .regularExpression) != nil { throw Self.invalid }
        return value
    }

    private func validated(_ raw: JSONValue?, blocks: [JSONValue]) throws -> JSONValue {
        guard var prompt = raw?.objectValue, prompt.count == blocks.count else { throw Self.invalid }
        for block in blocks {
            guard let id = block["id"]?.stringValue, let fields = block["fields"]?.arrayValue,
                  var group = prompt[id]?.objectValue, group.count == fields.count else { throw Self.invalid }
            for field in fields {
                guard let key = field["id"]?.stringValue else { throw APIError.invalidResponse }
                group[key] = .text(try text(group[key]))
            }
            prompt[id] = .object(group)
        }
        return .object(prompt)
    }

    private func preview(_ body: JSONValue?, blocks: [JSONValue]) throws -> JSONValue {
        guard body?.objectValue?.count == 1, var document = body?["document"]?.stringValue,
              document.unicodeScalars.count <= 24000, try JSONEncoder().encode(body).count <= 64000 else { throw Self.invalid }
        if document.hasPrefix("\u{feff}") { document.removeFirst() }
        document = document.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String, prompt: JSONValue
        if document.hasPrefix("# ") {
            var lines = document.components(separatedBy: "\n")[...]
            func heading() throws -> String {
                while let line = lines.popFirst() {
                    if !line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
                }
                throw Self.invalid
            }
            name = try text(.text(String(try heading().dropFirst(2))), name: true)
            var groups = [String: JSONValue]()
            for block in blocks {
                guard let key = block["id"]?.stringValue, let letter = block["letter"]?.stringValue,
                      let title = block["title"]?.stringValue, let fields = block["fields"]?.arrayValue,
                      try heading() == "## \(letter) — \(title)" else { throw Self.invalid }
                var group = [String: JSONValue]()
                for field in fields {
                    guard let id = field["id"]?.stringValue, let label = field["label"]?.stringValue,
                          try heading() == "### \(label)" else { throw Self.invalid }
                    let content = lines.prefix { !$0.hasPrefix("## ") && !$0.hasPrefix("### ") }
                    group[id] = .text(content.joined(separator: "\n"))
                    lines = lines.dropFirst(content.count)
                }
                groups[key] = .object(group)
            }
            guard lines.isEmpty else { throw Self.invalid }
            prompt = try validated(.object(groups), blocks: blocks)
        } else {
            let bytes = Data(document.utf8)
            guard let data = try? JSONDecoder().decode([String: JSONValue].self, from: bytes),
                  data.count == 4, data["format"] == .text("firewatch-agent"), data["version"] == .number(1),
                  let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let version = json["version"] as? NSNumber, !["d", "f"].contains(String(cString: version.objCType))
            else { throw Self.invalid }
            name = try text(data["name"], name: true)
            prompt = try validated(data["prompt"], blocks: blocks)
        }
        return .object(["name": .text(name), "prompt": prompt])
    }

    func execute(db: WorkspaceDatabase, owner: String?, body: JSONValue?) throws -> JSONValue {
        var result = try NativeWorkspace.resource("AgentTemplate")
        guard let blocks = result["blocks"]?.arrayValue else { throw APIError.invalidResponse }
        if self == .preview { return try preview(body, blocks: blocks) }
        let table = owner == nil ? "agent_settings" : "user_agent_settings"
        let key = owner == nil ? "singleton" : "owner"
        let id = owner ?? "1"
        let row = try db.rows("SELECT revision,prompt,name FROM \(table) WHERE \(key)=?", [id]).first
        result["name"] = row?["name"] ?? result["default_name"]
        result["revision"] = row?["revision"] ?? .number(0)
        result["prompt"] = try row.map { try NativeWorkspace.decode($0["prompt"]) } ?? result["default"]
        if self == .export {
            return .object(["format": .text("firewatch-agent"), "version": .number(1),
                            "name": result["name"] ?? .null, "prompt": result["prompt"] ?? .null])
        }
        if self == .save {
            guard let values = body?.objectValue, Set(values.keys).isSubset(of: ["name", "revision", "prompt"]),
                  let revision = values["revision"]?.intValue, (0..<9_007_199_254_740_991).contains(revision)
            else { throw Self.invalid }
            let name = try text(values["name"] ?? result["name"], name: true)
            let prompt = try validated(values["prompt"], blocks: blocks)
            guard result["revision"] == values["revision"] else {
                throw APIError.http(status: 409, detail: "配置已在其他窗口更新，请重新打开设置。")
            }
            let encoded = String(decoding: try JSONEncoder().encode(prompt), as: UTF8.self)
            try db.rows("""
                INSERT INTO \(table)(\(key),revision,prompt,name) VALUES(?,?,?,?)
                ON CONFLICT(\(key)) DO UPDATE SET revision=excluded.revision,prompt=excluded.prompt,name=excluded.name
                """, [id, String(revision + 1), encoded, name])
            result["revision"] = .number(Double(revision + 1))
            result["prompt"] = prompt
            result["name"] = .text(name)
        }
        return .object(result)
    }
}
