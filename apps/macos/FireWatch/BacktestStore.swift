import Foundation

@MainActor
final class BacktestStore: ObservableObject {
    @Published var history: [BacktestListItemDTO] = []
    @Published var versions: [StrategyDefinition] = []
    @Published var defaults: JSONValue?
    @Published var templates: [String: JSONValue] = [:]
    @Published var factors: [FactorCatalogItemDTO] = []
    @Published var run: BacktestRunDTO?
    @Published var sensitivity: SensitivityDTO?
    @Published var robustness: RobustnessDTO?
    @Published var riskResult: RiskMetricsDTO?
    @Published var forecastResult: ForecastDTO?
    @Published var optimization: OptimizationDTO?
    @Published var loading = false
    @Published var busy = false
    @Published var error: String?
    @Published var status: String?

    private let apiProvider: @MainActor () -> APIClient

    init(apiProvider: @escaping @MainActor () -> APIClient) {
        self.apiProvider = apiProvider
    }

    func loadLibrary(account: String) async {
        loading = true; error = nil
        do {
            async let runsTask: [BacktestListItemDTO] = apiProvider().requestCodable("/api/research/portfolio-backtests", account: account)
            async let definitionsTask: BacktestDefinitionsDTO = apiProvider().requestCodable("/api/research/portfolio-backtests/definitions", account: account)
            history = try await runsTask
            let library = try await definitionsTask
            versions = library.versions.compactMap { StrategyDefinition(value: $0) }
            defaults = library.defaults
            templates = library.templates
            factors = library.factorCatalog
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func saveDefinition(id: String, baseRevision: Int, name: String, spec: JSONValue, account: String) async {
        busy = true; error = nil; status = nil
        do {
            let saved: SaveDefinitionDTO = try await apiProvider().requestCodable("/api/research/portfolio-backtests/definitions", method: "POST",
                body: .object(["id": .text(id), "base_revision": .number(Double(baseRevision)), "name": .text(name), "spec": spec]), account: account)
            status = "策略版本已保存。"
            await loadLibrary(account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func createRun(body: JSONValue, account: String) async {
        busy = true; error = nil; status = nil
        do {
            run = try await apiProvider().requestCodable("/api/research/portfolio-backtests", method: "POST", body: body, account: account, timeout: 150)
            status = "回测已保存，可用冻结快照复跑核验。"
            history = try await apiProvider().requestCodable("/api/research/portfolio-backtests", account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func openRun(id: String, account: String) async {
        guard !id.isEmpty else { run = nil; return }
        error = nil
        do {
            run = try await apiProvider().requestCodable("/api/research/portfolio-backtests/\(id)", account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func verifyRun(account: String) async {
        guard let id = run?.id else { return }
        busy = true; error = nil; status = nil
        do {
            let result: VerifyAckDTO = try await apiProvider().requestCodable("/api/research/portfolio-backtests/\(id)/verify", method: "POST", body: .object([:]), account: account, timeout: 120)
            status = result.verified == true ? "复跑一致，行情快照与计算结果已核验。" : "复跑结果与保存的记录存在差异。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func compareVersion(definition: StrategyDefinition, account: String) async {
        guard let id = run?.id else { return }
        error = nil; status = nil
        do {
            let result: CompareAckDTO = try await apiProvider().requestCodable("/api/research/portfolio-backtests/\(id)/compare-version", method: "POST",
                body: .object(["definition": definition.reference, "baseline_variant": .text("top")]), account: account, timeout: 120)
            status = "版本对比已保存为新回测记录：\(result.id ?? "已完成")。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func runSensitivity(holding: [Double], position: [Double], slippage: [Double], account: String) async {
        guard let id = run?.id else { return }
        busy = true; error = nil; status = nil
        do {
            sensitivity = try await apiProvider().requestCodable("/api/research/portfolio-backtests/\(id)/sensitivity", method: "POST",
                body: .object(["variant": .text("top"), "period": .text("full"), "compare_coverage": .boolean(false),
                    "levels": .object(["hold_sessions": .array(holding.map(JSONValue.number)), "position_pct": .array(position.map(JSONValue.number)), "slippage_bps": .array(slippage.map(JSONValue.number))])]),
                account: account, timeout: 150)
            status = "敏感性检验已保存。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func verifySensitivity(account: String) async {
        guard let runID = run?.id, let studyID = sensitivity?.id else { return }
        busy = true; error = nil; status = nil
        do {
            let result: VerifyAckDTO = try await apiProvider().requestCodable("/api/research/portfolio-backtests/\(runID)/sensitivity/\(studyID)/verify", method: "POST", body: .object([:]), account: account, timeout: 150)
            status = result.verified == true ? "检验复跑结果一致。" : "检验复跑结果与归档存在差异。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func runRobustness(grid: [String: [Double]], training: Int, testing: Int, objective: String, minTrades: Int, tail: Double?, account: String) async {
        guard let id = run?.id else { return }
        busy = true; error = nil; status = nil
        do {
            var body: [String: JSONValue] = [
                "grid": .object(grid.mapValues { .array($0.map(JSONValue.number)) }),
                "training_sessions": .number(Double(training)),
                "test_sessions": .number(Double(testing)),
                "objective": .text(objective),
                "min_trades": .number(Double(minTrades)),
            ]
            if let tail, tail > 0 { body["truncated_tail_sessions"] = .number(tail) }
            robustness = try await apiProvider().requestCodable("/api/research/portfolio-backtests/\(id)/robustness", method: "POST", body: .object(body), account: account, timeout: 180)
            status = "稳健性实验完成。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func analyzeRisk(returns: [Double], account: String) async {
        busy = true; error = nil; status = nil
        do {
            riskResult = try await apiProvider().requestCodable("/api/research/quant/qtmath-risk", method: "POST",
                body: .object(["returns": .array(returns.map(JSONValue.number)), "periods_per_year": .number(252)]), account: account, timeout: 30)
            status = "风险分析完成。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func forecastKronos(bars: [JSONValue], steps: Int, account: String) async {
        busy = true; error = nil; status = nil
        do {
            forecastResult = try await apiProvider().requestCodable("/api/research/quant/kronos-forecast", method: "POST",
                body: .object(["bars": .array(bars), "pred_len": .number(Double(steps))]), account: account, timeout: 300)
            status = "Kronos 预测完成。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func optimize(symbols: [String], method: String, lookbackDays: Int, riskFreeRate: Double, portfolioValue: Int, commissionRate: Double,
                  currentWeights: [String: Double]?, prices: [String: Double]?, scenarios: [String]?, account: String) async {
        busy = true; error = nil; status = nil
        do {
            var body: [String: JSONValue] = [
                "symbols": .array(symbols.map(JSONValue.text)),
                "method": .text(method),
                "lookback_days": .number(Double(lookbackDays)),
                "risk_free_rate": .number(riskFreeRate),
                "portfolio_value": .number(Double(portfolioValue)),
                "commission_rate": .number(commissionRate),
            ]
            if let currentWeights, !currentWeights.isEmpty {
                body["current_weights"] = .object(currentWeights.mapValues { .number($0) })
            }
            if let prices, !prices.isEmpty {
                body["prices"] = .object(prices.mapValues { .number($0) })
            }
            if let scenarios, !scenarios.isEmpty {
                body["scenarios"] = .array(scenarios.map(JSONValue.text))
            }
            optimization = try await apiProvider().requestCodable("/api/research/portfolio-optimization/optimize", method: "POST", body: .object(body), account: account, timeout: 120)
            status = "组合优化完成。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }
}

struct SaveDefinitionDTO: Codable {
    let id: String
    let revision: Int
}