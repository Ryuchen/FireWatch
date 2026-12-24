import Foundation

typealias WorkspaceRequest = @MainActor (String, String, JSONValue?, String?) async throws -> JSONValue

@MainActor
final class WorkspaceSyncCoordinator {
    static let watchlistDocKey = "watchlist"
    static let researchDocKey = "native-research-history"
    static let mindNotesDocKey = "native-mind-notes"

    static func annotationDocKey(account: String, symbol: String, period: String, adjustment: String) -> String {
        let raw = "\(account)|\(symbol)|\(period)|\(adjustment)"
        let hex = Array(raw.utf8).map { String(format: "%02x", $0) }.joined()
        return "native-annot-\(hex)"
    }

    private let request: WorkspaceRequest
    private let defaults: UserDefaults
    private(set) var pendingUploads: Set<String> = []
    private var uploadTasks: [String: Task<Void, Never>] = [:]
    private var uploadTokens: [String: UUID] = [:]

    var onRemoteApplied: ((String, JSONValue) -> Void)?

    init(request: @escaping WorkspaceRequest, defaults: UserDefaults = .standard) {
        self.request = request
        self.defaults = defaults
    }

    private func compositeKey(_ key: String, _ account: String) -> String { "\(account)|\(key)" }

    func isPending(_ key: String, account: String) -> Bool {
        pendingUploads.contains(compositeKey(key, account))
    }

    func pullAndMigrate(account: String) async {
        await pullDoc(key: Self.researchDocKey, account: account)
        await pullDoc(key: Self.mindNotesDocKey, account: account)
        if account == "default" {
            await pullDoc(key: Self.watchlistDocKey, account: account)
        }
    }

    private func pullDoc(key: String, account: String) async {
        guard !isPending(key, account: account) else { return }
        do {
            let response = try await request("/api/workspace-docs/\(key)", "GET", nil, account)
            let revision = response["revision"]?.intValue ?? 0
            let value = response["value"] ?? .null
            if revision > 0, value != .null {
                writeCache(key: key, value: value, account: account)
                onRemoteApplied?(key, value)
            } else if let local = localValue(key: key, account: account), !isEmpty(local) {
                await scheduleUpload(key: key, value: local, account: account)
            }
        } catch {
            // 离线或后端未就绪：静默跳过，本地缓存继续可用
        }
    }

    private func localValue(key: String, account: String) -> JSONValue? {
        switch key {
        case Self.researchDocKey, Self.mindNotesDocKey:
            guard let data = defaults.dictionary(forKey: cacheKey(for: key))?[account] as? Data else { return nil }
            return try? JSONDecoder().decode(JSONValue.self, from: data)
        case Self.watchlistDocKey:
            guard let data = defaults.data(forKey: "native-local-watchlist") else { return nil }
            return try? JSONDecoder().decode(JSONValue.self, from: data)
        default:
            return nil
        }
    }

    private func isEmpty(_ value: JSONValue) -> Bool {
        if case .array(let items) = value { return items.isEmpty }
        return value == .null
    }

    private func writeCache(key: String, value: JSONValue, account: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        switch key {
        case Self.researchDocKey, Self.mindNotesDocKey:
            var all = defaults.dictionary(forKey: cacheKey(for: key)) ?? [:]
            all[account] = data
            defaults.set(all, forKey: cacheKey(for: key))
        case Self.watchlistDocKey:
            defaults.set(data, forKey: "native-local-watchlist")
        default:
            break
        }
    }

    private func cacheKey(for key: String) -> String { key }

    func scheduleUpload(key: String, value: JSONValue, account: String) async {
        let ck = compositeKey(key, account)
        let token = UUID()
        pendingUploads.insert(ck)
        uploadTokens[ck] = token
        uploadTasks[ck]?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, self.uploadTokens[ck] == token else { return }
            await self.performUpload(key: key, value: value, account: account, attempt: 1, token: token)
        }
        uploadTasks[ck] = task
    }

    func performUpload(key: String, value: JSONValue, account: String, attempt: Int, token: UUID) async {
        let ck = compositeKey(key, account)
        do {
            let body = JSONValue.object(["value": value])
            _ = try await request("/api/workspace-docs/\(key)", "PUT", body, account)
            guard uploadTokens[ck] == token else { return }
            pendingUploads.remove(ck)
            uploadTokens.removeValue(forKey: ck)
        } catch {
            if attempt == 1 {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, uploadTokens[ck] == token else { return }
                await performUpload(key: key, value: value, account: account, attempt: 2, token: token)
            } else if uploadTokens[ck] == token {
                pendingUploads.remove(ck)
                uploadTokens.removeValue(forKey: ck)
            }
        }
    }

    func pullAnnotation(account: String, symbol: String, period: String, adjustment: String) async throws -> [ChartAnnotation]? {
        let key = Self.annotationDocKey(account: account, symbol: symbol, period: period, adjustment: adjustment)
        let response = try await request("/api/workspace-docs/\(key)", "GET", nil, account)
        let revision = response["revision"]?.intValue ?? 0
        let value = response["value"] ?? .null
        if revision > 0, value != .null {
            let data = try JSONEncoder().encode(value)
            return (try? JSONDecoder().decode([ChartAnnotation].self, from: data)) ?? []
        }
        let cached = AnnotationStore.shared.annotations(account: account, symbol: symbol, period: period, adjustment: adjustment)
        if !cached.isEmpty, !isPending(key, account: account),
           let data = try? JSONEncoder().encode(cached), let localValue = try? JSONDecoder().decode(JSONValue.self, from: data) {
            await scheduleUpload(key: key, value: localValue, account: account)
        }
        return nil
    }

    func scheduleAnnotationUpload(account: String, symbol: String, period: String, adjustment: String, annotations: [ChartAnnotation]) async {
        guard let data = try? JSONEncoder().encode(annotations),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        await scheduleUpload(key: Self.annotationDocKey(account: account, symbol: symbol, period: period, adjustment: adjustment), value: value, account: account)
    }
}