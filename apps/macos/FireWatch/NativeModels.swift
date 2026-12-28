import Foundation

/// Requests made by the native client never share the workspace cookie jar.
enum NativeHTTP {
    @TaskLocal static var testProtocol: URLProtocol.Type?
    static func session(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        if let testProtocol { configuration.protocolClasses = [testProtocol] }
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = timeout
        return URLSession(configuration: configuration)
    }

    static func read(_ request: URLRequest, limit: Int) async throws -> Data {
        let session = session(timeout: request.timeoutInterval)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request, delegate: NativeReports.NoRedirect())
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              response.expectedContentLength <= limit else { throw APIError.invalidResponse }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw APIError.invalidResponse }
            data.append(byte)
        }
        return data
    }
}

struct NativeModels {
    struct Profile: Codable {
        var provider, base_url, model, key: String
        var label: String?
    }

    private struct File: Codable {
        var active: String?
        var profiles: [String: Profile] = [:]
    }

    private let file: URL
    private let presets: [JSONValue]
    private var settings: File
    private static let invalid = APIError.http(status: 422, detail: "请检查模型、连接名称、密钥和接口根地址。")

    init(directory: URL, owner: String?) throws {
        var root = directory
        if let owner {
            guard UUID(uuidString: owner) != nil else { throw APIError.unauthorized }
            root = root.appendingPathComponent("users").appendingPathComponent(owner)
        }
        file = root.appendingPathComponent("model-settings.json")
        guard let providers = try NativeWorkspace.resource("ResearchCatalog")["providers"]?.arrayValue else {
            throw APIError.invalidResponse
        }
        presets = providers
        if FileManager.default.fileExists(atPath: file.path) {
            let data = try Data(contentsOf: file)
            guard let loaded = try? JSONDecoder().decode(File.self, from: data) else {
                throw APIError.http(status: 409, detail: "已有模型配置损坏，未覆盖原文件。")
            }
            settings = loaded
            for (id, profile) in settings.profiles {
                guard id == profile.provider, preset(id) != nil, try Self.endpoint(profile.base_url) == profile.base_url,
                      Self.validKey(profile.key) else { throw Self.invalid }
            }
        } else { settings = File() }
    }

    private func preset(_ id: String) -> JSONValue? {
        let key = id.wholeMatch(of: /custom-[0-9a-f]{32}/) == nil ? id : "custom"
        return presets.first { $0["id"]?.stringValue == key }
    }

    static func endpoint(_ raw: String) throws -> String {
        guard (1...500).contains(raw.unicodeScalars.count), !raw.contains(where: \.isWhitespace),
              raw.range(of: #"[\x00-\x1f\x7f\\?#]"#, options: .regularExpression) == nil,
              var url = URLComponents(string: raw), let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.port.map({ (1...65535).contains($0) }) ?? true else { throw invalid }
        url.scheme = scheme
        url.host = host.lowercased()
        if url.port == (scheme == "http" ? 80 : 443) { url.port = nil }
        while url.percentEncodedPath.hasSuffix("/") { url.percentEncodedPath.removeLast() }
        let paths = ["/models", "/chat/completions", "/responses", "/api/tags", "/api/chat"]
        guard !paths.contains(where: url.path.hasSuffix), let result = url.url?.absoluteString else { throw invalid }
        return result
    }

    private static func validKey(_ value: String) -> Bool {
        value.utf8.count <= 500 && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private func draft(_ body: JSONValue?, saving: Bool) throws -> Profile {
        func field(_ name: String, limit: Int, fallback: String = "") throws -> String {
            guard let text = (body?[name] ?? .text(fallback)).stringValue, text.unicodeScalars.count <= limit,
                  text.range(of: #"[\x00-\x1f\x7f]"#, options: .regularExpression) == nil else { throw Self.invalid }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard try JSONEncoder().encode(body).count <= 4096,
              let id = body?["provider"]?.stringValue, let kind = preset(id),
              let raw = body?["base_url"]?.stringValue else { throw Self.invalid }
        let base = try Self.endpoint(raw)
        let prior = settings.profiles[id]
        var key = try field("api_key", limit: 500)
        if key.isEmpty, body?["clear_key"] != .bool(true), prior?.base_url == base { key = prior?.key ?? "" }
        let name = try kind["id"] == .text("custom") ? field("label", limit: 80, fallback: prior?.label ?? "") : ""
        let model = try field("model", limit: 200)
        guard Self.validKey(key), !key.isEmpty || kind["requires_key"] == .bool(false),
              !saving || (!model.isEmpty && (!id.hasPrefix("custom-") || !name.isEmpty)) else { throw Self.invalid }
        return Profile(provider: id, base_url: base, model: model, key: key, label: name)
    }

    private var active: String {
        guard let name = settings.active, settings.profiles[name] != nil else { return "openai" }
        return name
    }

    var current: Profile? { settings.profiles[active] }

    func summary() throws -> JSONValue {
        var ids = presets.compactMap { $0["id"]?.stringValue }
        ids += settings.profiles.keys.filter { $0.hasPrefix("custom-") }.sorted()
        let entries: [JSONValue] = try ids.map { id in
            guard var item = preset(id)?.objectValue else { throw APIError.invalidResponse }
            let profile = settings.profiles[id]
            let label = profile?.label ?? ""
            if !label.isEmpty { item["name"] = .text(label) }
            item["id"] = .text(id)
            item["label"] = .text(label)
            item["model"] = .text(profile?.model ?? "")
            item["saved_url"] = profile.map { .text($0.base_url) } ?? item["base_url"]
            item["has_key"] = .bool(profile?.key.isEmpty == false)
            return .object(item)
        }
        return .object(["active": .text(active), "providers": .array(entries)])
    }

    mutating func save(_ body: JSONValue?, activate: String?) throws -> JSONValue {
        if let activate {
            guard let saved = settings.profiles[activate], !saved.model.isEmpty else {
                throw APIError.http(status: preset(activate) == nil ? 404 : 422, detail: "请先保存该模型连接。")
            }
            settings.active = activate
        } else {
            let config = try draft(body, saving: true)
            settings.active = config.provider
            settings.profiles[config.provider] = config
        }
        let folder = file.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = folder.appendingPathComponent(".model-\(UUID().uuidString)")
        let data = try JSONEncoder().encode(settings)
        guard manager.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw APIError.http(status: 500, detail: "无法保存模型配置。")
        }
        defer { try? manager.removeItem(at: tmp) }
        let handle = try FileHandle(forWritingTo: tmp)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard rename(tmp.path, file.path) == 0 else { throw APIError.http(status: 500, detail: "无法保存模型配置。") }
        return try summary()
    }

    func discover(_ body: JSONValue?) async throws -> JSONValue {
        let profile = try draft(body, saving: false)
        let ollama = profile.provider == "ollama"
        guard let url = URL(string: profile.base_url + (ollama ? "/api/tags" : "/models")) else { throw Self.invalid }
        var request = URLRequest(url: url, timeoutInterval: 10)
        if !profile.key.isEmpty { request.setValue("Bearer " + profile.key, forHTTPHeaderField: "Authorization") }
        do {
            let data = try await NativeHTTP.read(request, limit: 1_048_576)
            let response = try JSONDecoder().decode(JSONValue.self, from: data)
            guard let rows = response[ollama ? "models" : "data"]?.arrayValue else { throw APIError.invalidResponse }
            let models = rows.compactMap { $0[ollama ? "name" : "id"]?.stringValue }.filter {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.unicodeScalars.count <= 200 &&
                $0.range(of: #"[\x00-\x1f\x7f]"#, options: .regularExpression) == nil
            }
            return .object(["models": .array(Set(models).sorted().map(JSONValue.text))])
        } catch {
            try Task.checkCancellation()
            throw APIError.http(status: 502, detail: "无法读取模型列表，请检查模型服务、凭据和接口地址。")
        }
    }
}

extension NativeModels.Profile {
    func route(revision: JSONValue) -> JSONValue {
        .object(["provider": .text(provider), "model": .text(model), "base_url": .text(base_url), "agent_revision": revision])
    }

    func stream(_ frame: JSONValue, effort: String?, timeout: TimeInterval = 90, jsonObject: Bool = false,
                receive: @MainActor @Sendable (String) -> Void) async throws {
        let open = provider == "openai", local = provider == "ollama"
        let path = open ? "/responses" : (local ? "/api/chat" : "/chat/completions")
        guard let url = URL(string: base_url + path), !model.isEmpty,
              let instructions = frame["instructions"], instructions.stringValue != nil,
              let content = frame["content"], content.stringValue != nil else { throw APIError.invalidResponse }
        var payload: [String: JSONValue] = ["model": .text(model), "stream": .bool(true)]
        if open {
            payload["store"] = .bool(false)
            payload["instructions"] = instructions
            payload["input"] = content
            payload["max_output_tokens"] = .number(2200)
        } else {
            payload["messages"] = .array([.object(["role": .text("system"), "content": instructions]),
                                          .object(["role": .text("user"), "content": content])])
            if local { payload["options"] = .object(["num_predict": .number(2200)]) }
            if jsonObject, provider.hasPrefix("custom") { payload["response_format"] = .object(["type":.text("json_object")]) }
            if frame["ranked"] == .bool(true), provider.hasPrefix("custom") { payload["max_tokens"] = .number(1200) }
        }
        if let effort, !effort.isEmpty {
            guard ["low", "medium", "high"].contains(effort) else { throw APIError.invalidResponse }
            if open { payload["reasoning"] = .object(["effort": .text(effort)]) }
            else { payload[local ? "think" : "reasoning_effort"] = .text(effort) }
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(payload)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        let session = NativeHTTP.session(timeout: 300)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request, delegate: NativeReports.NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(status:http.statusCode,detail:"模型服务返回 HTTP \(http.statusCode)，请检查连接和模型配置。")
        }
        var emitted = false
        var size = 0
        var line = Data()
        let decoder = JSONDecoder()
        for try await byte in bytes {
            size += 1
            guard size <= 8_388_608 else { throw APIError.invalidResponse }
            if byte != 10 && byte != 13 { line.append(byte); continue }
            guard !line.isEmpty else { continue }
            defer { line.removeAll(keepingCapacity: true) }
            try Task.checkCancellation()
            if !local {
                guard line.starts(with: "data:".utf8) else { continue }
                line.removeFirst(5)
                if String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces) == "[DONE]", !open, emitted { return }
            }
            let event = try decoder.decode(JSONValue.self, from: line)
            guard event.objectValue != nil, (event["error"] ?? .null) == .null else { throw APIError.invalidResponse }
            // [DONE] can also follow a token limit or content filter.
            let choice = event["choices"]?.arrayValue?.first
            let finish = local ? event["done_reason"] : choice?["finish_reason"]
            if let finish, finish != .null, finish != .text("stop") { throw APIError.invalidResponse }
            let text: String?
            if open {
                switch event["type"]?.stringValue {
                case "response.completed" where emitted: return
                case "response.failed", "response.incomplete", "error": throw APIError.invalidResponse
                case "response.output_text.delta": text = event["delta"]?.stringValue
                default: continue
                }
            } else if local {
                text = event["message"]?["content"]?.stringValue
            } else {
                text = choice?["delta"]?["content"]?.stringValue
            }
            if let text, !text.isEmpty { emitted = true; await receive(text) }
            if local, emitted, event["done"] == .bool(true) { return }
        }
        throw APIError.invalidResponse
    }
}
