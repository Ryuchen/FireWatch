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
    @State private var symbols = "sh510300 sh510500 sh511010 sh518880"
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
    @State private var result: JSONValue?

    private var client: APIClient { model.api }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                PageHeader(title: "组合优化", subtitle: "资产配置模型、风险指标、调仓清单与压力测试")

                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        SectionHeader(title: "优化模型与参数")
                        Text("快捷填入资产类别").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                        FlowLayout(spacing: FWSpacing.sm) {
                            ForEach(poPresets, id: \.name) { preset in
                                Button(preset.name) { symbols = preset.symbols }
                                    .buttonStyle(FWSecondaryButtonStyle())
                                    .controlSize(.small)
                            }
                        }

                        HStack(alignment: .top, spacing: FWSpacing.lg) {
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                Text("标的代码（2–40 个）").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                                TextField("sh510300 sh510500", text: $symbols)
                                    .textFieldStyle(GlassTextFieldStyle())
                            }
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                Text("优化方法").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                                Picker("优化方法", selection: $method) {
                                    ForEach(poMethods, id: \.key) { item in
                                        Text(item.label).tag(item.key)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                Text("回看交易日数").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                                TextField("", value: $lookbackDays, format: .number)
                                    .textFieldStyle(GlassTextFieldStyle())
                            }
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                Text("无风险利率（%）").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                                TextField("", value: $riskFreeRate, format: .number)
                                    .textFieldStyle(GlassTextFieldStyle())
                            }
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                Text("组合总市值").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                                TextField("", value: $portfolioValue, format: .number)
                                    .textFieldStyle(GlassTextFieldStyle())
                            }
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                Text("佣金（万分之）").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                                TextField("", value: $commissionBps, format: .number)
                                    .textFieldStyle(GlassTextFieldStyle())
                            }
                        }

                        DisclosureGroup("调仓输入（当前权重与现价 JSON，可选）") {
                            HStack(alignment: .top, spacing: FWSpacing.lg) {
                                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                    Text("当前权重").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                    TextEditor(text: $currentWeightsText)
                                        .font(.system(size: 12, design: .monospaced))
                                        .frame(height: 70)
                                        .padding(4)
                                        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                                }
                                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                    Text("现价").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                    TextEditor(text: $pricesText)
                                        .font(.system(size: 12, design: .monospaced))
                                        .frame(height: 70)
                                        .padding(4)
                                        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                                }
                            }
                        }
                        .font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)

                        DisclosureGroup("压力测试情景 JSON（可选）") {
                            TextEditor(text: $scenariosText)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(height: 70)
                                .padding(4)
                                .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                        }
                        .font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)

                        HStack {
                            Button("运行组合优化", action: run)
                                .buttonStyle(FWPrimaryButtonStyle())
                                .disabled(loading)
                            if loading { ProgressView().scaleEffect(0.7) }
                            Spacer()
                            Text(status).font(FWTypography.caption).foregroundStyle(FWColors.muted)
                        }
                    }
                }

                if let result {
                    resultsContent(result)
                }
            }
            .padding(.bottom, FWSpacing.xxl)
        }
    }

    @ViewBuilder
    private func resultsContent(_ result: JSONValue) -> some View {
        let metrics = result["metrics"]
        let weights = result["weights"]
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "组合指标")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 4), spacing: FWSpacing.md) {
                    MetricCard(label: "预期年化收益", value: percentText(metrics?["expected_return"]))
                    MetricCard(label: "年化波动率", value: percentText(metrics?["volatility"]))
                    MetricCard(label: "夏普比率", value: doubleText(metrics?["sharpe"]))
                    MetricCard(label: "最大单资产权重", value: percentText(metrics?["max_weight"]))
                    MetricCard(label: "分散化比率", value: doubleText(metrics?["diversification_ratio"]))
                    MetricCard(label: "有效押注数", value: doubleText(metrics?["effective_bets"], digits: 1))
                }
                if let vc = metrics?["var_cvar"] {
                    Text("95% VaR（日/年化）：\(percentText(vc["var_daily"])) / \(percentText(vc["var_annualized"]))    CVaR：\(percentText(vc["cvar_daily"])) / \(percentText(vc["cvar_annualized"]))")
                        .font(FWTypography.caption).foregroundStyle(FWColors.muted)
                }
            }
        }

        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "配置权重")
                ForEach(sortedWeights(weights), id: \.symbol) { item in
                    HStack(spacing: FWSpacing.md) {
                        Text(item.symbol).frame(width: 90, alignment: .leading).font(FWTypography.body.monospacedDigit())
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: FWRadius.pill).fill(FWColors.track.opacity(0.5))
                                RoundedRectangle(cornerRadius: FWRadius.pill).fill(FWColors.accent)
                                    .frame(width: max(geo.size.width * CGFloat(item.value / (sortedWeights(weights).first?.value ?? 1)), 2))
                            }
                        }
                        .frame(height: 10)
                        Text(percentText(.number(item.value))).frame(width: 60, alignment: .trailing).font(FWTypography.body.monospacedDigit())
                    }
                }
            }
        }

        if let rebalance = result["rebalance"], rebalance != .null {
            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "调仓清单", subtitle: rebalanceSubtitle(rebalance))
                    let orders = rebalance["orders"]?.arrayValue ?? []
                    if orders.isEmpty {
                        Text("当前配置与目标权重接近，无需调仓").font(FWTypography.body).foregroundStyle(FWColors.muted)
                    } else {
                        ForEach(orders.indices, id: \.self) { idx in
                            let row = orders[idx]
                            HStack(spacing: FWSpacing.lg) {
                                Text(row["symbol"]?.stringValue ?? "").frame(width: 80, alignment: .leading)
                                Text(percentText(row["current_weight"])) .frame(width: 60, alignment: .trailing)
                                Text(percentText(row["target_weight"])) .frame(width: 60, alignment: .trailing)
                                Text(directionLabel(row["direction"]?.stringValue ?? ""))
                                    .frame(width: 40, alignment: .leading)
                                    .foregroundStyle(row["direction"]?.stringValue == "buy" ? FWColors.down : FWColors.up)
                                Spacer()
                                Text(moneyText(row["trade_value"])) .frame(width: 100, alignment: .trailing)
                                Text("费 \(moneyText(row["estimated_fee"]))") .font(FWTypography.caption).foregroundStyle(FWColors.muted)
                            }
                            Divider().opacity(0.4)
                        }
                    }
                }
            }
        }

        if let stress = result["stress"]?.arrayValue, !stress.isEmpty {
            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "压力测试")
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 3), spacing: FWSpacing.md) {
                        ForEach(stress.indices, id: \.self) { idx in
                            let item = stress[idx]
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                Text(item["name"]?.stringValue ?? "情景").font(FWTypography.bodySemibold)
                                Text(percentText(item["portfolio_return"]))
                                    .font(FWTypography.metricValue)
                                    .foregroundStyle((item["portfolio_return"]?.doubleValue ?? 0) >= 0 ? FWColors.down : FWColors.up)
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
                let symList = symbols.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "，" || $0 == "、" }).map(String.init)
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
                let response = try await client.request("/api/research/portfolio-optimization/optimize", method: "POST", body: .object(body), timeout: 120)
                result = response
                status = "样本 \(response["sample_start"]?.stringValue ?? "—") 至 \(response["sample_end"]?.stringValue ?? "—") · 共 \(response["sample_sessions"]?.intValue ?? 0) 个交易日"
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

    private func sortedWeights(_ weights: JSONValue?) -> [(symbol: String, value: Double)] {
        guard let obj = weights?.objectValue else { return [] }
        return obj.map { ($0.key, $0.value.doubleValue ?? 0) }.sorted { $0.1 > $1.1 }
    }

    private func rebalanceSubtitle(_ rb: JSONValue) -> String {
        "组合市值 \(moneyText(rb["portfolio_value"])) · 换手金额 \(moneyText(rb["total_trade_value"])) · 估算佣金 \(moneyText(rb["estimated_total_fee"]))"
    }

    private func directionLabel(_ raw: String) -> String {
        switch raw {
        case "buy": "买入"
        case "sell": "卖出"
        default: "持有"
        }
    }

    private func percentText(_ value: JSONValue?) -> String {
        guard let d = value?.doubleValue else { return "—" }
        return String(format: "%.2f%%", d * 100)
    }

    private func doubleText(_ value: JSONValue?, digits: Int = 2) -> String {
        guard let d = value?.doubleValue else { return "—" }
        return String(format: "%.\(digits)f", d)
    }

    private func moneyText(_ value: JSONValue?) -> String {
        guard let d = value?.doubleValue else { return "—" }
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

private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = FlowResult(in: proposal.replacingUnspecifiedDimensions().width, subviews: subviews, spacing: spacing)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = FlowResult(in: bounds.width, subviews: subviews, spacing: spacing)
        for (index, item) in result.positions.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + item.y), proposal: .unspecified)
        }
    }

    private struct FlowResult {
        var positions: [CGPoint] = []
        var size: CGSize = .zero

        init(in width: CGFloat, subviews: Subviews, spacing: CGFloat) {
            var x: CGFloat = 0
            var y: CGFloat = 0
            var rowHeight: CGFloat = 0
            for subview in subviews {
                let size = subview.sizeThatFits(.unspecified)
                if x + size.width > width, x > 0 {
                    x = 0
                    y += rowHeight + spacing
                    rowHeight = 0
                }
                positions.append(CGPoint(x: x, y: y))
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            size = CGSize(width: width, height: y + rowHeight)
        }
    }
}
