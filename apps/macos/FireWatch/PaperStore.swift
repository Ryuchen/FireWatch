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

    private let apiProvider: @MainActor () -> APIClient

    init(apiProvider: @escaping @MainActor () -> APIClient) {
        self.apiProvider = apiProvider
    }

    func loadChain(account: String) async {
        loading = true; error = nil
        do {
            chain = try await apiProvider().requestCodable("/api/paper/chain", account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func loadTransfers(currency: String, account: String) async {
        do {
            let payload: TransfersDTO = try await apiProvider().requestCodable("/api/paper/transfers?currency=\(currency)", account: account)
            transfers = payload.items
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func submitFund(amountCents: Int, currency: String, account: String) async {
        await submit(path: "/api/paper/fund", body: .object(["amount": .number(Double(amountCents)), "currency": .text(currency)]), account: account)
    }

    func submitTransfer(amountCents: Int, currency: String, route: String, account: String) async {
        await submit(path: "/api/paper/transfers", body: .object(["amount": .number(Double(amountCents)), "currency": .text(currency), "route": .text(route)]), account: account)
    }

    func submitWallet(amountCents: Int, currency: String, direction: String, account: String) async {
        await submit(path: "/api/paper/wallet", body: .object(["amount": .number(Double(amountCents)), "currency": .text(currency), "direction": .text(direction)]), account: account)
    }

    func submitFill(symbol: String, side: String, quantity: Int, priceCents: Int, account: String) async {
        await submit(path: "/api/paper/fills", body: .object([
            "symbol": .text(symbol), "side": .text(side), "quantity": .number(Double(quantity)), "price": .number(Double(priceCents)),
        ]), account: account)
    }

    private func submit(path: String, body: JSONValue, account: String) async {
        loading = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request(path, method: "POST", body: body, account: account)
            status = "操作已提交。"
            await loadChain(account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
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
        do {
            plans = try await apiProvider().requestCodable("/api/paper/strategies/\(strategyID)/plans", account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func loadPerformance(strategyID: String, account: String) async {
        do {
            performance = try await apiProvider().requestCodable("/api/paper/strategies/\(strategyID)/performance", account: account)
        } catch {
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
            let result = try await apiProvider().request("/api/paper/strategies/plans/\(planID)/\(action)", method: "POST",
                body: .object(["revision": .number(Double(revision)), "matching": .boolean(matching)]), account: account)
            if action == "preview" {
                preview = try JSONDecoder().decode(PlanPreviewDTO.self, from: try JSONEncoder().encode(result))
            } else if action == "execute" {
                let ack = try JSONDecoder().decode(ExecuteAckDTO.self, from: try JSONEncoder().encode(result))
                status = "执行完成，订单编号 \(ack.id ?? "—")。"
            } else {
                status = "计划已准备。"
            }
            await loadPlans(strategyID: strategyID, account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func updateControls(pausedBy: String?, account: String) async {
        do {
            _ = try await apiProvider().request("/api/paper/strategies/controls", method: "POST", body: .object(["paused_by": .text(pausedBy ?? "")]), account: account)
            await loadStrategies(account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}