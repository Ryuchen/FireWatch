import Foundation

@MainActor
final class SettingsStore: ObservableObject {
    @Published var modelSettings: ModelSettingsDTO?
    @Published var agentPrompt: AgentPromptDTO?
    @Published var brokerInfo: BrokerInfoDTO?
    @Published var loading = false
    @Published var busy = false
    @Published var error: String?
    @Published var status: String?

    private let apiProvider: @MainActor () -> APIClient

    init(apiProvider: @escaping @MainActor () -> APIClient) {
        self.apiProvider = apiProvider
    }

    func loadModelSettings() async {
        loading = true; error = nil
        do {
            modelSettings = try await apiProvider().requestCodable("/api/model-settings")
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func saveModel(provider: String, baseURL: String, model: String, apiKey: String?, clearKey: Bool, label: String?) async {
        busy = true; error = nil; status = nil
        do {
            var body: [String: JSONValue] = ["provider": .text(provider), "base_url": .text(baseURL), "model": .text(model)]
            if let apiKey, !apiKey.isEmpty { body["api_key"] = .text(apiKey) }
            if clearKey { body["clear_key"] = .boolean(true) }
            if let label, !label.isEmpty { body["label"] = .text(label) }
            _ = try await apiProvider().request("/api/model-settings/models", method: "POST", body: .object(body))
            status = "模型已保存。"
            await loadModelSettings()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func discoverModels(provider: String, baseURL: String, model: String, apiKey: String?, clearKey: Bool, label: String?) async -> [String] {
        busy = true; error = nil; status = nil
        do {
            var body: [String: JSONValue] = ["provider": .text(provider), "base_url": .text(baseURL), "model": .text(model)]
            if let apiKey, !apiKey.isEmpty { body["api_key"] = .text(apiKey) }
            if clearKey { body["clear_key"] = .boolean(true) }
            if let label, !label.isEmpty { body["label"] = .text(label) }
            let value = try await apiProvider().request("/api/model-settings/models", method: "POST", body: .object(body))
            return value["models"]?.arrayValue?.compactMap(\.stringValue) ?? []
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
            return []
        }
    }

    func loadAgentPrompt() async {
        loading = true; error = nil
        do {
            agentPrompt = try await apiProvider().requestCodable("/api/agent/prompt")
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func saveAgentPrompt(revision: Int, name: String, prompt: [String: [String: String]]) async {
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/agent/prompt", method: "PUT",
                body: .object(["revision": .number(Double(revision)), "name": .text(name), "prompt": .object(prompt.mapValues { group in .object(group.mapValues { .text($0) }) })]))
            status = "提示词已保存。"
            await loadAgentPrompt()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func importAgentPrompt(document: String) async {
        busy = true; error = nil; status = nil
        do {
            let imported: AgentImportDTO = try await apiProvider().requestCodable("/api/agent/prompt/import", method: "POST", body: .object(["document": .text(document)]))
            status = "提示词已导入：\(imported.name ?? "未命名")。"
            await loadAgentPrompt()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func loadBroker(accountID: String) async {
        do {
            let chain: PaperChainDTO = try await apiProvider().requestCodable("/api/paper/chain", account: accountID)
            brokerInfo = chain.broker
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func saveFees(accountID: String, buyBps: Double, sellBps: Double, minimumCents: Int) async {
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/paper/accounts/\(accountID)/fees", method: "PUT",
                body: .object(["buy_bps": .number(buyBps), "sell_bps": .number(sellBps), "minimum": .number(Double(minimumCents))]))
            status = "费率已保存。"
            await loadBroker(accountID: accountID)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func saveAccount(accountID: String, name: String, broker: String) async {
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/paper/accounts/\(accountID)", method: "PUT", body: .object(["name": .text(name), "broker": .text(broker)]))
            status = "账户信息已保存。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }
}