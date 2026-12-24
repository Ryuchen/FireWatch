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

    func loadOverview() async {
        loading = true; error = nil
        do {
            overview = try await apiProvider().requestCodable("/api/evolution/overview")
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func loadDetail(campaignID: String) async {
        do {
            detail = try await apiProvider().requestCodable("/api/evolution/campaigns/\(campaignID)")
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func selectCampaign(id: String) async {
        selectedCampaignID = id
        traceDetail = nil
        await loadDetail(campaignID: id)
    }

    func startPolling(campaignID: String) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                await self.loadDetail(campaignID: campaignID)
                await self.loadOverview()
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func saveRole(roleID: String, useModel: Bool, reasoningEffort: String) async {
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/evolution/roles/\(roleID)", method: "PUT",
                body: .object(["use_model": .boolean(useModel), "reasoning_effort": .text(reasoningEffort)]))
            status = "角色配置已保存。"
            await loadOverview()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func submitCampaign(goal: String, symbols: [String], config: JSONValue, autoStart: Bool, start: String?, end: String?) async {
        busy = true; error = nil; status = nil
        do {
            var body: [String: JSONValue] = ["goal": .text(goal), "symbols": .array(symbols.map(JSONValue.text)), "config": config, "auto_start": .boolean(autoStart)]
            if let start, !start.isEmpty { body["start"] = .text(start) }
            if let end, !end.isEmpty { body["end"] = .text(end) }
            _ = try await apiProvider().request("/api/evolution/campaigns", method: "POST", body: .object(body))
            status = "进化实验已提交。"
            await loadOverview()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func startCampaign(campaignID: String, wait: Bool) async {
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/evolution/campaigns/\(campaignID)/start", method: "POST", body: .object(["wait": .boolean(wait)]))
            status = "实验已启动。"
            await loadDetail(campaignID: campaignID)
            await loadOverview()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func pauseCampaign(campaignID: String) async {
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/evolution/campaigns/\(campaignID)/pause", method: "POST", body: .object([:]))
            status = "实验已暂停。"
            await loadDetail(campaignID: campaignID)
            await loadOverview()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func promote(hypothesisID: String, campaignID: String) async {
        busy = true; error = nil; status = nil
        do {
            let result: PromotionDTO = try await apiProvider().requestCodable("/api/evolution/campaigns/\(campaignID)/promote", method: "POST", body: .object(["hypothesis_id": .text(hypothesisID)]))
            status = "冠军假设已晋升：\(result.id ?? "—")。"
            await loadDetail(campaignID: campaignID)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func deleteCampaign(campaignID: String) async {
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/evolution/campaigns/\(campaignID)", method: "DELETE", body: .object([:]))
            status = "实验已删除。"
            selectedCampaignID = nil
            detail = nil
            await loadOverview()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func syncPaper(campaignID: String) async {
        busy = true; error = nil; status = nil
        do {
            let result: SyncPaperDTO = try await apiProvider().requestCodable("/api/evolution/campaigns/\(campaignID)/sync-paper", method: "POST", body: .object([:]))
            status = "已同步 \(result.memoriesAdded ?? 0) 条记忆到模拟盘。"
            await loadDetail(campaignID: campaignID)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func loadTrace(campaignID: String, traceID: String) async {
        do {
            traceDetail = try await apiProvider().requestCodable("/api/evolution/campaigns/\(campaignID)/traces/\(traceID)")
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}