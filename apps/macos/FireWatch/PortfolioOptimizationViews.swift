import SwiftUI

private let poMethods: [(key: String, label: String)] = [
    ("min_variance", "最小方差"),
    ("max_sharpe", "最大夏普"),
    ("risk_parity", "风险平价"),
    ("black_litterman", "Black-Litterman"),
    ("kelly", "Kelly 长期增长"),
]

private struct POCategoryPreset {
    let name: String
    let symbols: String
}

private let poPresets = [
    POCategoryPreset(name: "沪深300ETF", symbols: "sh510300"),
    POCategoryPreset(name: "中证500ETF", symbols: "sh510500"),
    POCategoryPreset(name: "国债ETF", symbols: "sh511010"),
    POCategoryPreset(name: "黄金ETF", symbols: "sh518880"),
    POCategoryPreset(name: "标普500ETF", symbols: "sh513500"),
    POCategoryPreset(name: "纳指ETF", symbols: "sh513100"),
]

struct PortfolioOptimizationView: View {
    @ObservedObject var model: AppModel
    @State private var selectedStocks: [StockCapsuleItem] = [
        StockCapsuleItem(symbol: "sh510300", name: "沪深300ETF"), StockCapsuleItem(symbol: "sh510500", name: "中证500ETF"),
        StockCapsuleItem(symbol: "sh511010", name: "国债ETF"), StockCapsuleItem(symbol: "sh518880", name: "黄金ETF"),
    ]
    @State private var method = "max_sharpe"
    @State private var lookbackDays = 252
    @State private var riskFreeRate = 2.0
    @State private var portfolioValue = 1_000_000.0
    @State private var commissionBps = 3.0
    @State private var currentWeightsText = ""
    @State private var pricesText = ""
    @State private var scenariosText = ""
    @State private var loading = false
    @State private var status = ""
    @State private var result: OptimizationDTO?

    private var client: APIClient { model.api }

    var body: some View {
        FWPage(
            title: "组合优化",
            subtitle: "资产配置模型、风险指标、调仓清单与压力测试",
            content: {
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        SectionHeader(title: "优化模型与参数")
                        Text("快捷填入资产类别").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                        FWFlowLayout(spacing: FWSpacing.sm) {
                            ForEach(poPresets, id: \.name) { preset in
                                Button(preset.name) {
                                    selectedStocks = mergeCapsuleItems(existing: selectedStocks, incoming: [StockCapsuleItem(symbol: preset.symbols, name: preset.name)])
                                }
                                    .buttonStyle(FWSecondaryButtonStyle())
                                    .controlSize(.small)
                            }
                        }

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 3), spacing: FWSpacing.md) {
                            FWField("标的名称（2–40 个，可多选）") {
                                StockCapsulePicker(items: $selectedStocks, apiProvider: { model.api }, placeholder: "输入名称搜索加入资产胶囊")
                            }
                            FWField("优化方法") {
                                FWDropdown(
                                    selection: $method,
                                    options: poMethods.map { FWDropdownOption(value: $0.key, label: $0.label) },
                                    minWidth: 160
                                )
                            }
                            FWField("回看交易日数") {
                                TextField("", value: $lookbackDays, format: .number).textFieldStyle(GlassTextFieldStyle())
                            }
                            FWField("无风险利率（%）") {
                                TextField("", value: $riskFreeRate, format: .number).textFieldStyle(GlassTextFieldStyle())
                            }
                            FWField("组合总市值") {
                                TextField("", value: $portfolioValue, format: .number).textFieldStyle(GlassTextFieldStyle())
                            }
                            FWField("佣金（万分之）") {
                                TextField("", value: $commissionBps, format: .number).textFieldStyle(GlassTextFieldStyle())
                            }
                        }

                        DisclosureGroup("调仓输入（当前权重与现价 JSON，可选）") {
                            HStack(alignment: .top, spacing: FWSpacing.lg) {
                                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                    Text("当前权重").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                    TextEditor(text: $currentWeightsText)
                                        .font(.system(size: 12, design: .monospaced))
                                        .scrollContentBackground(.hidden)
                                        .frame(height: 70)
                                        .padding(4)
                                        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                                        .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.lighterBorder, lineWidth: 1))
                                }
                                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                    Text("现价").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                    TextEditor(text: $pricesText)
                                        .font(.system(size: 12, design: .monospaced))
                                        .scrollContentBackground(.hidden)
                                        .frame(height: 70)
                                        .padding(4)
                                        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                                        .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.lighterBorder, lineWidth: 1))
                                }
                            }
                            .padding(.top, FWSpacing.sm)
                        }
                        .font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)

                        DisclosureGroup("压力测试情景 JSON（可选）") {
                            TextEditor(text: $scenariosText)
                                .font(.system(size: 12, design: .monospaced))
                                .scrollContentBackground(.hidden)
                                .frame(height: 70)
                                .padding(4)
                                .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                                .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.lighterBorder, lineWidth: 1))
                                .padding(.top, FWSpacing.sm)
                        }
                        .font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)

                        HStack {
                            Button("运行组合优化", action: run)
                                .buttonStyle(FWPrimaryButtonStyle())
                                .disabled(loading)
                            if loading { ProgressView().scaleEffect(0.7) }
                            Spacer()
                            if !status.isEmpty { Text(status).font(FWTypography.caption).foregroundStyle(FWColors.muted) }
                        }
                    }
                }

                if let result {
                    resultsContent(result)
                }
            }
        )
    }

    @ViewBuilder
    private func resultsContent(_ result: OptimizationDTO) -> some View {
        let metrics = result.metrics
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "组合指标")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 4), spacing: FWSpacing.md) {
                    MetricCard(label: "预期年化收益", value: percentText(metrics?.expectedReturn?.double))
                    MetricCard(label: "年化波动率", value: percentText(metrics?.volatility?.double))
                    MetricCard(label: "夏普比率", value: doubleText(metrics?.sharpe?.double))
                    MetricCard(label: "最大单资产权重", value: percentText(metrics?.maxWeight?.double))
                    MetricCard(label: "分散化比率", value: doubleText(metrics?.diversificationRatio?.double))
                    MetricCard(label: "有效押注数", value: doubleText(metrics?.effectiveBets?.double, digits: 1))
                }
                if let vc = metrics?.varCvar {
                    Text("95% VaR（日/年化）：\(percentText(vc.varDaily?.double)) / \(percentText(vc.varAnnualized?.double))    CVaR：\(percentText(vc.cvarDaily?.double)) / \(percentText(vc.cvarAnnualized?.double))")
                        .font(FWTypography.caption).foregroundStyle(FWColors.muted)
                }
            }
        }

        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "配置权重")
                FWDataTable<WeightRow>(
                    columns: weightColumns(result),
                    rows: weightRows(result),
                    emptyText: "暂无权重数据"
                )
            }
        }

        if let rebalance = result.rebalance {
            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "调仓清单", subtitle: rebalanceSubtitle(rebalance))
                    FWDataTable<RebalanceOrderDTO>(
                        columns: rebalanceColumns,
                        rows: rebalance.orders,
                        emptyText: "当前配置与目标权重接近，无需调仓"
                    )
                }
            }
        }

        if !result.stress.isEmpty {
            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "压力测试")
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 3), spacing: FWSpacing.md) {
                        ForEach(result.stress) { item in
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                Text(item.name).font(FWTypography.bodySemibold)
                                Text(percentText(item.portfolioReturn?.value))
                                    .font(FWTypography.metricValue)
                                    .foregroundStyle((item.portfolioReturn?.value ?? 0) >= 0 ? FWColors.down : FWColors.up)
                            }
                            .padding(FWSpacing.md)
                            .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                        }
                    }
                }
            }
        }
    }

    private func run() {
        loading = true
        status = "正在计算组合权重与风险指标…"
        result = nil
        Task {
            do {
                let symList = selectedStocks.map(\.symbol)
                var body: [String: JSONValue] = [
                    "symbols": .array(symList.map { .string($0) }),
                    "method": .string(method),
                    "lookback_days": .number(Double(lookbackDays)),
                    "risk_free_rate": .number(riskFreeRate / 100),
                    "portfolio_value": .number(portfolioValue),
                    "commission_rate": .number(commissionBps / 10000),
                ]
                if let cw = try parseJSONObject(currentWeightsText), let p = try parseJSONObject(pricesText) {
                    body["current_weights"] = cw
                    body["prices"] = p
                }
                if let sc = try parseJSONArray(scenariosText) {
                    body["scenarios"] = sc
                }
                let response: OptimizationDTO = try await client.requestCodable("/api/research/portfolio-optimization/optimize", method: "POST", body: .object(body), timeout: 120)
                result = response
                status = "样本 \(response.sampleStart ?? "—") 至 \(response.sampleEnd ?? "—") · 共 \(response.sampleSessions?.int ?? 0) 个交易日"
            } catch {
                status = "计算失败：\(error.localizedDescription)"
            }
            loading = false
        }
    }

    private func parseJSONObject(_ text: String) throws -> JSONValue? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let data = Data(t.utf8)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    private func parseJSONArray(_ text: String) throws -> JSONValue? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let data = Data(t.utf8)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    private func sortedWeights(_ weights: [String: Double]) -> [(symbol: String, value: Double)] {
        weights.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
    }

    private struct WeightRow: Identifiable {
        let id: String
        let symbol: String
        let name: String
        let target: Double
        let current: Double?
        let delta: Double?
    }

    private func weightRows(_ result: OptimizationDTO) -> [WeightRow] {
        let currentPairs: [(String, Double)] = (result.rebalance?.orders ?? []).compactMap { order in
            guard let current = order.currentWeight?.value else { return nil }
            return (order.symbol, current)
        }
        let currentBySymbol = Dictionary(uniqueKeysWithValues: currentPairs)
        return sortedWeights(result.weights).map { item in
            let current = currentBySymbol[item.symbol]
            return WeightRow(id: item.symbol, symbol: item.symbol, name: result.names[item.symbol] ?? item.symbol,
                             target: item.value, current: current, delta: current.map { $0 - item.value })
        }
    }

    private func weightColumns(_ result: OptimizationDTO) -> [FWTableColumn<WeightRow>] {
        var columns: [FWTableColumn<WeightRow>] = []
        columns.append(FWTableColumn(id: "name", title: "标的", width: .flex(min: 140), alignment: .leading) { row in
            AnyView(VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                Text(row.name).font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink).lineLimit(1)
                Text(row.symbol).font(.system(size: 11)).foregroundStyle(FWColors.muted).lineLimit(1)
            })
        })
        columns.append(FWTableColumn.number("target", "目标权重", width: .flex(min: 90)) { percentText($0.target) })
        columns.append(FWTableColumn.number("current", "当前权重", width: .flex(min: 90)) { percentText($0.current) })
        columns.append(FWTableColumn.signed("delta", "差额", width: .flex(min: 90)) { percentText($0.delta) } sign: { $0.delta })
        return columns
    }

    private var rebalanceColumns: [FWTableColumn<RebalanceOrderDTO>] {
        [
            FWTableColumn.text("symbol", "标的", width: .flex(min: 100)) { $0.symbol },
            FWTableColumn(id: "direction", title: "方向", width: .flex(min: 80), alignment: .leading) { row in
                AnyView(Text(directionLabel(row.direction ?? ""))
                    .font(FWTypography.body)
                    .foregroundStyle(row.direction == "buy" ? FWColors.down : FWColors.up))
            },
            FWTableColumn.number("currentWeight", "当前权重", width: .flex(min: 90)) { percentText($0.currentWeight?.value) },
            FWTableColumn.number("targetWeight", "目标权重", width: .flex(min: 90)) { percentText($0.targetWeight?.value) },
            FWTableColumn.number("tradeValue", "交易金额", width: .flex(min: 110)) { moneyText($0.tradeValue?.value.map { Double($0) }) },
            FWTableColumn.number("estimatedFee", "预估费用", width: .flex(min: 110)) { "费 \(moneyText($0.estimatedFee?.value.map { Double($0) }))" }
        ]
    }

    private func rebalanceSubtitle(_ rb: RebalanceDTO) -> String {
        "组合市值 \(moneyText(rb.portfolioValue?.value.map { Double($0) })) · 换手金额 \(moneyText(rb.totalTradeValue?.value.map { Double($0) })) · 估算佣金 \(moneyText(rb.estimatedTotalFee?.value.map { Double($0) }))"
    }

    private func directionLabel(_ raw: String) -> String {
        switch raw {
        case "buy": "买入"
        case "sell": "卖出"
        default: "持有"
        }
    }

    private func percentText(_ value: Double?) -> String {
        guard let d = value else { return "—" }
        return String(format: "%.2f%%", d * 100)
    }

    private func doubleText(_ value: Double?, digits: Int = 2) -> String {
        guard let d = value else { return "—" }
        return String(format: "%.\(digits)f", d)
    }

    private func moneyText(_ value: Double?) -> String {
        guard let d = value else { return "—" }
        return "¥\(String(format: "%.2f", d))"
    }
}

private struct MetricCard: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xs) {
            Text(label).font(FWTypography.caption).foregroundStyle(FWColors.muted)
            Text(value).font(FWTypography.metricValue).foregroundStyle(FWColors.ink)
        }
        .padding(FWSpacing.md)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
    }
}