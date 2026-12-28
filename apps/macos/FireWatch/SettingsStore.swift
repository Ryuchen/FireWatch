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
            modelSettings = try await apiProvider().requestCodable("/api/model-settings", method: "PUT", body: .object(body))
            status = "模型已保存。"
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
            guard let current = agentPrompt else { throw APIError.invalidResponse }
            agentPrompt = AgentPromptDTO(revision: current.revision, name: imported.name, blocks: current.blocks,
                                         prompt: imported.prompt, defaultPrompt: current.defaultPrompt)
            status = "已载入提示词，点击保存后生效。"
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

    @discardableResult
    func saveFees(accountID: String, buyBps: Double, sellBps: Double, minimumCents: Int) async throws -> BrokerInfoDTO {
        busy = true; error = nil; status = nil
        defer { busy = false }
        let body = JSONValue.object(["buy_bps": .number(buyBps), "sell_bps": .number(sellBps), "minimum": .number(Double(minimumCents))])
        let updated: BrokerInfoDTO = try await apiProvider().requestCodable("/api/identity/accounts/\(accountID)/fees", method: "PUT", body: body)
        brokerInfo = updated
        status = "费率已保存。"
        return updated
    }

    @discardableResult
    func saveAccount(accountID: String, name: String, broker: String) async throws -> BrokerInfoDTO {
        busy = true; error = nil; status = nil
        defer { busy = false }
        let body = JSONValue.object(["name": .text(name), "broker": .text(broker)])
        let updated: BrokerInfoDTO = try await apiProvider().requestCodable("/api/identity/accounts/\(accountID)", method: "PUT", body: body)
        brokerInfo = updated
        status = "账户信息已保存。"
        return updated
    }

    @discardableResult
    func createAccount(name: String, broker: String, buyBps: Double, sellBps: Double, minimumCents: Int) async throws -> BrokerInfoDTO {
        busy = true; error = nil; status = nil
        defer { busy = false }
        let body = JSONValue.object(["name": .text(name), "broker": .text(broker)])
        let api = apiProvider()
        let fees: [String: JSONValue] = ["buy_bps": .number(buyBps), "sell_bps": .number(sellBps), "minimum": .number(Double(minimumCents))]
        let updated: BrokerInfoDTO
        if await api.workspace != nil {
            var fields = fees
            fields["name"] = .text(name)
            fields["broker"] = .text(broker)
            updated = try await api.requestCodable("/api/identity/accounts", method: "POST", body: .object(fields))
        } else {
            let created: BrokerInfoDTO = try await api.requestCodable("/api/identity/accounts", method: "POST", body: body)
            updated = try await api.requestCodable("/api/identity/accounts/\(created.id)/fees", method: "PUT", body: .object(fees))
        }
        brokerInfo = updated
        status = "券商账户已创建。"
        return updated
    }
}

struct AccountFeeInput: Equatable {
    let buyBps: Double
    let sellBps: Double
    let minimumCents: Int

    static func rate(_ raw: String) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^[0-9]{1,5}(?:\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
              let value = Double(text), value <= 10_000 else { return nil }
        return value
    }

    static func parse(buy: String, sell: String, minimumYuan: String) -> AccountFeeInput? {
        guard let buyBps = rate(buy), let sellBps = rate(sell),
              let minimumCents = Money.cents(from: minimumYuan) else { return nil }
        return AccountFeeInput(buyBps: buyBps, sellBps: sellBps, minimumCents: minimumCents)
    }
}
