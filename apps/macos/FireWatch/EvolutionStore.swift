import Foundation

@MainActor
final class EvolutionStore: ObservableObject {
    @Published var overview: EvolutionOverviewDTO?
    @Published var detail: CampaignDetailDTO?
    @Published var traceDetail: TraceDetailDTO?
    @Published var selectedCampaignID: String?
    @Published var loading = false
    @Published var busy = false
    @Published var error: String?
    @Published var status: String?

    private let apiProvider: @MainActor () -> APIClient
    private var pollTask: Task<Void, Never>?

    init(apiProvider: @escaping @MainActor () -> APIClient) {
        self.apiProvider = apiProvider
    }

    private var account = "default"
    private var generation = 0

    func activate(_ id: String) async {
        stopPolling()
        generation += 1
        let current = generation
        account = id
        overview = nil
        detail = nil
        selectedCampaignID = nil
        traceDetail = nil
        status = nil
        busy = false
        await loadOverview()
        guard generation == current, !Task.isCancelled else { return }
        if let first = overview?.campaigns.first { await selectCampaign(id: first.id) }
        guard generation == current, !Task.isCancelled else { return }
        startPolling()
    }

    func loadOverview() async {
        let current = generation
        loading = true; error = nil
        do {
            let response: EvolutionOverviewDTO = try await apiProvider().requestCodable("/api/evolution/overview", account: account)
            guard current == generation else { return }
            overview = response
        } catch {
            guard current == generation else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func loadDetail(campaignID: String) async {
        let current = generation
        do {
            let response: CampaignDetailDTO = try await apiProvider().requestCodable("/api/evolution/campaigns/\(campaignID)", account: account)
            guard current == generation, selectedCampaignID == campaignID else { return }
            detail = response
        } catch {
            guard current == generation else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func selectCampaign(id: String) async {
        if selectedCampaignID != id { detail = nil }
        selectedCampaignID = id
        traceDetail = nil
        await loadDetail(campaignID: id)
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                await self.loadOverview()
                if let id = self.selectedCampaignID, !Task.isCancelled { await self.loadDetail(campaignID: id) }
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func saveRole(roleID: String, useModel: Bool, reasoningEffort: String) async {
        let current = generation
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/evolution/roles/\(roleID)", method: "PUT",
                body: .object(["use_model": .boolean(useModel), "reasoning_effort": .text(reasoningEffort)]), account: account)
            guard current == generation else { return }
            status = "角色配置已保存。"
            await loadOverview()
        } catch {
            guard current == generation else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func submitCampaign(goal: String, symbols: [String], config: JSONValue, autoStart: Bool, start: String?, end: String?) async {
        let current = generation
        busy = true; error = nil; status = nil
        do {
            var body: [String: JSONValue] = ["goal": .text(goal), "symbols": .array(symbols.map(JSONValue.text)), "config": config, "auto_start": .boolean(autoStart)]
            if let start, !start.isEmpty { body["start"] = .text(start) }
            if let end, !end.isEmpty { body["end"] = .text(end) }
            _ = try await apiProvider().request("/api/evolution/campaigns", method: "POST", body: .object(body), account: account)
            guard current == generation else { return }
            status = autoStart ? "进化实验已提交。" : "进化计划已保存。"
            await loadOverview()
        } catch {
            guard current == generation else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func startCampaign(campaignID: String, wait: Bool) async {
        let current = generation
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/evolution/campaigns/\(campaignID)/start", method: "POST", body: .object(["wait": .boolean(wait)]), account: account)
            guard current == generation else { return }
            status = "实验已启动。"
            await loadDetail(campaignID: campaignID)
            await loadOverview()
        } catch {
            guard current == generation else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func pauseCampaign(campaignID: String) async {
        let current = generation
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/evolution/campaigns/\(campaignID)/pause", method: "POST", body: .object([:]), account: account)
            guard current == generation else { return }
            status = "实验已暂停。"
            await loadDetail(campaignID: campaignID)
            await loadOverview()
        } catch {
            guard current == generation else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func promote(hypothesisID: String, campaignID: String) async {
        let current = generation
        busy = true; error = nil; status = nil
        do {
            let result: PromotionDTO = try await apiProvider().requestCodable("/api/evolution/campaigns/\(campaignID)/promote", method: "POST", body: .object(["hypothesis_id": .text(hypothesisID)]), account: account)
            guard current == generation else { return }
            status = "冠军假设已晋升：\(result.id ?? "—")。"
            await loadDetail(campaignID: campaignID)
        } catch {
            guard current == generation else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func deleteCampaign(campaignID: String) async {
        let current = generation
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/evolution/campaigns/\(campaignID)", method: "DELETE", body: .object([:]), account: account)
            guard current == generation else { return }
            status = "实验已删除。"
            selectedCampaignID = nil
            detail = nil
            await loadOverview()
        } catch {
            guard current == generation else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func syncPaper(campaignID: String) async {
        let current = generation
        busy = true; error = nil; status = nil
        do {
            let result: SyncPaperDTO = try await apiProvider().requestCodable("/api/evolution/campaigns/\(campaignID)/sync-paper", method: "POST", body: .object([:]), account: account)
            guard current == generation else { return }
            status = "已同步 \(result.memoriesAdded ?? 0) 条记忆到模拟盘。"
            await loadDetail(campaignID: campaignID)
        } catch {
            guard current == generation else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func loadTrace(campaignID: String, traceID: String) async -> TraceDetailDTO? {
        traceDetail = nil
        let current = generation
        do {
            let response: TraceDetailDTO = try await apiProvider().requestCodable("/api/evolution/campaigns/\(campaignID)/traces/\(traceID)", account: account)
            guard current == generation, selectedCampaignID == campaignID else { return nil }
            traceDetail = response
            return response
        } catch {
            guard current == generation else { return nil }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
            return nil
        }
    }
}
