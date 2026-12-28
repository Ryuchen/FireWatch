import Foundation

@MainActor
final class PaperStore: ObservableObject {
    @Published var chain: PaperChainDTO?
    @Published var transfers: [TransferItemDTO] = []
    @Published var strategies: [PaperStrategyDTO] = []
    @Published var controls: PaperControlsDTO?
    @Published var plans: [PaperPlanDTO] = []
    @Published var preview: PlanPreviewDTO?
    @Published var performance: StrategyPerformanceDTO?
    @Published var deployOptions: [BacktestOptionDTO] = []
    @Published var loading = false
    @Published var error: String?
    @Published var status: String?

    private var chainAccount: String?
    private var planRequest = UUID()
    private var performanceRequest = UUID()
    private var currentStrategy: String?
    private let apiProvider: @MainActor () -> APIClient

    init(apiProvider: @escaping @MainActor () -> APIClient) {
        self.apiProvider = apiProvider
    }

    func loadChain(account: String, transferCurrency: String?) async {
        if chainAccount != account {
            chainAccount = account
            chain = nil
            status = nil
        }
        transfers = []
        loading = true
        error = nil
        defer { if chainAccount == account { loading = false } }
        do {
            let snapshot: PaperChainDTO = try await apiProvider().requestCodable("/api/paper/chain", account: account)
            guard chainAccount == account, !Task.isCancelled else { return }
            chain = snapshot
            if let transferCurrency {
                let page: TransfersDTO = try await apiProvider().requestCodable("/api/paper/transfers?currency=\(transferCurrency)", account: account)
                guard chainAccount == account, !Task.isCancelled else { return }
                transfers = page.items
            }
        } catch {
            guard chainAccount == account, !Task.isCancelled else { return }
            self.error = error.fireWatchMessage
        }
    }

    func submitFund(amountCents: Int, currency: String, account: String) async throws {
        try await submit(path: "/api/paper/fund", fields: [
            "initial": .text(Money.decimalString(amountCents)), "currency": .text(currency)
        ], account: account)
    }

    func submitTransfer(amountCents: Int, currency: String, direction: String, route: String,
                        account: String, requestID: UUID) async throws {
        try await submit(path: "/api/paper/transfers", fields: [
            "amount": .text(Money.decimalString(amountCents)), "currency": .text(currency),
            "direction": .text(direction), "route": .text(route),
            "request_id": .text(requestID.uuidString.lowercased())
        ], account: account)
    }

    func submitWallet(amountCents: Int, currency: String, direction: String,
                      account: String, requestID: UUID) async throws {
        try await submit(path: "/api/paper/wallet", fields: [
            "amount": .text(Money.decimalString(amountCents)), "currency": .text(currency),
            "direction": .text(direction), "request_id": .text(requestID.uuidString.lowercased())
        ], account: account)
    }

    func submitFill(symbol: String, side: String, quantity: Int, price: String, feeCents: Int,
                    note: String, account: String, requestID: UUID, decision: DecisionRef? = nil) async throws {
        var fields: [String:JSONValue] = [
            "symbol": .text(symbol), "side": .text(side), "quantity": .number(Double(quantity)),
            "price": .text(price), "fee": .text(Money.decimalString(feeCents)), "note": .text(note),
            "request_id": .text(requestID.uuidString.lowercased())
        ]
        if let decision { fields["decision"] = try .encoding(decision) }
        try await submit(path: "/api/paper/fills", fields: fields, account: account)
    }

    private func submit(path: String, fields: [String: JSONValue], account: String) async throws {
        status = nil
        _ = try await apiProvider().request(path, method: "POST", body: .object(fields), account: account)
    }

    func loadStrategies(account: String) async {
        loading = true; error = nil
        do {
            async let strategiesTask: [PaperStrategyDTO] = apiProvider().requestCodable("/api/paper/strategies", account: account)
            async let controlsTask: PaperControlsDTO = apiProvider().requestCodable("/api/paper/strategies/controls", account: account)
            strategies = try await strategiesTask
            controls = try await controlsTask
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func loadPlans(strategyID: String, account: String) async {
        let request = UUID()
        planRequest = request
        if currentStrategy != strategyID {
            currentStrategy = strategyID
            performanceRequest = UUID()
            plans = []
            performance = nil
            preview = nil
        }
        do {
            let rows: [PaperPlanDTO] = try await apiProvider().requestCodable("/api/paper/strategies/\(strategyID)/plans", account: account)
            guard planRequest == request, !Task.isCancelled else { return }
            plans = rows
        } catch {
            guard planRequest == request, !Task.isCancelled else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func loadPerformance(strategyID: String, account: String) async {
        let request = UUID()
        performanceRequest = request
        do {
            let report: StrategyPerformanceDTO = try await apiProvider().requestCodable("/api/paper/strategies/\(strategyID)/performance", account: account)
            guard performanceRequest == request, !Task.isCancelled else { return }
            performance = report
        } catch {
            guard performanceRequest == request, !Task.isCancelled else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func loadDeployOptions(account: String) async {
        do {
            deployOptions = try await apiProvider().requestCodable("/api/research/portfolio-backtests", account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func deploy(runID: String, variant: String, account: String) async {
        loading = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/paper/strategies", method: "POST", body: .object(["run": .text(runID), "variant": .text(variant)]), account: account)
            status = "策略已部署到模拟盘。"
            await loadStrategies(account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func planAction(planID: String, strategyID: String, action: String, revision: Int, matching: Bool, account: String) async {
        loading = true; error = nil; status = nil
        do {
            let base = "/api/paper/strategies/\(strategyID)/plans"
            guard !strategyID.isEmpty, action == "prepare" || (["preview","execute"].contains(action) && !planID.isEmpty) else {
                throw APIError.invalidResponse
            }
            let path = action == "prepare" ? base : base + "/" + planID + "/" + action
            let request: JSONValue = action == "prepare" ? .object([:]) :
                .object(["revision": .number(Double(revision)), "matching": .text(matching ? "book_ioc" : "open")])
            let result = try await apiProvider().request(path, method: "POST", body: request, account: account)
            if action == "preview" {
                preview = try JSONDecoder().decode(PlanPreviewDTO.self, from: try JSONEncoder().encode(result))
            } else if action == "execute" {
                let ack = try JSONDecoder().decode(ExecuteAckDTO.self, from: try JSONEncoder().encode(result))
                status = "执行完成，订单编号 \(ack.id ?? "—")。"
            } else {
                status = result["pending_data"]?.stringValue ?? result["message"]?.stringValue ?? (result["id"] != nil ? "计划已准备。" : "计划生成中，请稍后刷新。")
            }
            await loadPlans(strategyID: strategyID, account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func updateControls(action: String, reason: String, account: String) async {
        error = nil
        guard let controls, let revision = controls.revision?.int else { error = "请先刷新账户风控状态"; return }
        var body: [String: JSONValue] = ["request_id": .text(UUID().uuidString.lowercased()), "action": .text(action),
                                         "reason": .text(reason), "revision": .number(Double(revision))]
        if action == "cancel_pending" { body["pending_key"] = controls.pendingKey.map(JSONValue.text) }
        do {
            _ = try await apiProvider().request("/api/paper/strategies/controls", method: "POST", body: .object(body), account: account)
            preview = nil
            await loadStrategies(account: account)
        } catch {
            self.error = error.fireWatchMessage
        }
    }
}
