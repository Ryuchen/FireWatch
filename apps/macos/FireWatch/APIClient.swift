import Foundation

enum APIError: Error, Equatable {
    case offline
    case unauthorized
    case http(status: Int, detail: String?)
    case invalidResponse

    var message: String {
        switch self {
        case .offline: return "无法连接本地后端，请确认服务已启动。"
        case .unauthorized: return "登录已失效，请重新登录。"
        case .http(let status, let detail):
            if let detail, !detail.isEmpty { return detail }
            switch status {
            case 400: return "请求内容无效，请检查后重试。"
            case 403: return "当前账户没有执行此操作的权限。"
            case 404: return "没有找到对应的数据或记录。"
            case 409: return "当前数据已有更新，请刷新后重试。"
            case 422: return "提交内容未通过校验，请检查输入。"
            case 429: return "请求过于频繁，请稍后重试。"
            default: return "本地服务暂时不可用，请确认后端已启动后重试。"
            }
        case .invalidResponse: return "服务返回了无法识别的数据，请检查后端版本。"
        }
    }
}

actor APIClient {
    let baseURL: URL
    private(set) var clientID: String
    private let session: URLSession

    init(baseURL: URL = URL(string: "http://127.0.0.1:8765")!, clientID: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.clientID = clientID
        self.session = session
    }

    func updateClientID(_ value: String) {
        clientID = value
    }

    func request(_ path: String, method: String = "GET", body: JSONValue? = nil,
                 account: String? = nil, timeout: TimeInterval = 30) async throws -> JSONValue {
        let data = try await execute(path, method: method, body: body, account: account, timeout: timeout)
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw APIError.invalidResponse
        }
    }

    func requestCodable<T: Decodable>(_ path: String, method: String = "GET", body: JSONValue? = nil,
                                       account: String? = nil, timeout: TimeInterval = 30) async throws -> T {
        let data = try await execute(path, method: method, body: body, account: account, timeout: timeout)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.invalidResponse
        }
    }

    private func execute(_ path: String, method: String, body: JSONValue?,
                         account: String?, timeout: TimeInterval) async throws -> Data {
        guard let relative = URL(string: path, relativeTo: baseURL)?.absoluteURL,
              var components = URLComponents(url: relative, resolvingAgainstBaseURL: false) else {
            throw APIError.invalidResponse
        }
        if let account {
            components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "account", value: account)]
        }
        guard let url = components.url else { throw APIError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(clientID, forHTTPHeaderField: "X-FireWatch-Client")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            if http.statusCode == 401 { throw APIError.unauthorized }
            if !(200..<300).contains(http.statusCode) {
                let detail = (try? JSONDecoder().decode(JSONValue.self, from: data))?["detail"]?.errorMessage
                throw APIError.http(status: http.statusCode, detail: detail)
            }
            return data
        } catch let error as APIError {
            throw error
        } catch is DecodingError {
            throw APIError.invalidResponse
        } catch {
            throw APIError.offline
        }
    }

    func array(_ path: String, account: String? = nil) async throws -> [JSONValue] {
        try await request(path, account: account).arrayValue ?? []
    }

    nonisolated func webSocket(_ path: String) -> URLSessionWebSocketTask {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.scheme = baseURL.scheme == "https" ? "wss" : "ws"
        return session.webSocketTask(with: components.url!)
    }
}
