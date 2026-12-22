import SwiftUI
import Charts
import AppKit

// MARK: - Strategy editor models

private struct StrategyField {
    let key: String
    let label: String
    let options: [String: String]?
    let min: Double?
    let max: Double?
    let step: Double?
    let optional: Bool
    let integer: Bool
    let cents: Bool

    init(key: String, label: String, options: [String: String]? = nil,
         min: Double? = nil, max: Double? = nil, step: Double? = nil,
         optional: Bool = false, integer: Bool = false, cents: Bool = false) {
        self.key = key
        self.label = label
        self.options = options
        self.min = min
        self.max = max
        self.step = step
        self.optional = optional
        self.integer = integer
        self.cents = cents
    }

    var isNumeric: Bool { options == nil }
}

private struct StrategyFormState {
    var name: String = ""
    var template: StrategyTemplate = .breakout
    var variant: String = "top"
    var entryDay: String = "daily"
    var requireCompleteRanking: Bool = false
    var planDepth: String = "standard"
    var breakout: String = "confirmed"
    var minRvol: String = ""
    var minExcess5: String = ""
    var minBullish: String = ""
    var parameters: [String: String] = [:]
    var positionPct: String = ""
    var positions: String = ""
    var reservePct: String = ""
    var holdSessions: String = ""
    var openProtectionPct: String = ""
    var stockExposurePct: String = ""
    var groupExposurePct: String = ""
    var grossExposurePct: String = ""
    var buyBps: String = ""
    var sellBps: String = ""
    var minimumCommission: String = ""
    var transferBps: String = ""
    var sellTaxBps: String = ""
    var slippageBps: String = ""

    mutating func reset() {
        self = StrategyFormState()
    }

    mutating func load(definition: StrategyDefinition, defaults: JSONValue?, templates: [String: JSONValue]) {
        name = definition.name
        template = definition.template
        variant = definition.variant
        entryDay = definition.entryDay
        requireCompleteRanking = definition.requireCompleteRanking
        let plan = definition.plan.objectValue ?? [:]
        planDepth = plan["depth"]?.stringValue ?? "standard"
        let criteria = plan["criteria"]?.objectValue ?? [:]
        breakout = criteria["breakout"]?.stringValue ?? "confirmed"
        minRvol = string(criteria["min_rvol"])
        minExcess5 = string(criteria["min_excess_5"])
        minBullish = string(criteria["min_bullish"])
        applyTemplateDefaults(templates: templates, preserving: definition.parameters)
        let rules = definition.rules.objectValue ?? [:]
        positionPct = string(rules["position_pct"])
        positions = string(rules["positions"])
        reservePct = string(rules["reserve_pct"])
        holdSessions = string(rules["hold_sessions"])
        openProtectionPct = string(rules["open_protection_pct"])
        stockExposurePct = string(rules["stock_exposure_pct"])
        groupExposurePct = string(rules["group_exposure_pct"])
        grossExposurePct = string(rules["gross_exposure_pct"])
        buyBps = string(rules["buy_bps"])
        sellBps = string(rules["sell_bps"])
        minimumCommission = string(rules["minimum_commission"], cents: true)
        transferBps = string(rules["transfer_bps"])
        sellTaxBps = string(rules["sell_tax_bps"])
        slippageBps = string(rules["slippage_bps"])
    }

    mutating func load(defaults: JSONValue?, templates: [String: JSONValue]) {
        reset()
        guard let defaults else { return }
        let spec = defaults.objectValue ?? [:]
        if let strategy = spec["strategy"]?.objectValue,
           let templateRaw = strategy["template"]?.stringValue,
           let value = StrategyTemplate(rawValue: templateRaw) {
            template = value
        }
        variant = spec["variant"]?.stringValue ?? "top"
        entryDay = spec["entry_day"]?.stringValue ?? "daily"
        requireCompleteRanking = spec["require_complete_ranking"]?.boolValue ?? false
        let plan = spec["plan"]?.objectValue ?? [:]
        planDepth = plan["depth"]?.stringValue ?? "standard"
        let criteria = plan["criteria"]?.objectValue ?? [:]
        breakout = criteria["breakout"]?.stringValue ?? "confirmed"
        minRvol = string(criteria["min_rvol"])
        minExcess5 = string(criteria["min_excess_5"])
        minBullish = string(criteria["min_bullish"])
        applyTemplateDefaults(templates: templates, preserving: [:])
        let rules = spec["rules"]?.objectValue ?? [:]
        positionPct = string(rules["position_pct"])
        positions = string(rules["positions"])
        reservePct = string(rules["reserve_pct"])
        holdSessions = string(rules["hold_sessions"])
        openProtectionPct = string(rules["open_protection_pct"])
        stockExposurePct = string(rules["stock_exposure_pct"])
        groupExposurePct = string(rules["group_exposure_pct"])
        grossExposurePct = string(rules["gross_exposure_pct"])
        buyBps = string(rules["buy_bps"])
        sellBps = string(rules["sell_bps"])
        minimumCommission = string(rules["minimum_commission"], cents: true)
        transferBps = string(rules["transfer_bps"])
        sellTaxBps = string(rules["sell_tax_bps"])
        slippageBps = string(rules["slippage_bps"])
    }

    mutating func applyTemplateDefaults(templates: [String: JSONValue], preserving: [String: Double]) {
        let schema = templates[template.rawValue]?["parameters"]?.objectValue ?? [:]
        var next: [String: String] = [:]
        for (key, rule) in schema {
            if let text = parameters[key], !text.isEmpty {
                next[key] = text
            } else if let preserved = preserving[key] {
                next[key] = rule["integer"]?.boolValue == true ? String(Int(preserved)) : String(preserved)
            } else if let `default` = rule["default"]?.doubleValue {
                next[key] = rule["integer"]?.boolValue == true ? String(Int(`default`)) : String(`default`)
            } else {
                next[key] = ""
            }
        }
        parameters = next
    }

    func string(_ value: JSONValue?, cents: Bool = false) -> String {
        guard let value else { return "" }
        if let number = value.doubleValue {
            if cents { return String(format: "%.2f", number / 100) }
            if number.truncatingRemainder(dividingBy: 1) == 0 { return String(Int(number)) }
            return String(number)
        }
        return value.displayText
    }

    func number(_ text: String, integer: Bool = false, cents: Bool = false) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let value = Double(trimmed), value.isFinite else { return nil }
        if integer { return floor(value) }
        if cents { return value * 100 }
        return value
    }

    var spec: JSONValue {
        var criteria: [String: JSONValue] = [:]
        if !breakout.isEmpty { criteria["breakout"] = .text(breakout) }
        if let value = number(minRvol) { criteria["min_rvol"] = .number(value) }
        if let value = number(minExcess5) { criteria["min_excess_5"] = .number(value) }
        if planDepth != "light", let value = number(minBullish, integer: true) { criteria["min_bullish"] = .number(value) }
        let plan: [String: JSONValue] = ["depth": .text(planDepth), "criteria": .object(criteria)]
        var rules: [String: JSONValue] = [
            "position_pct": .number(number(positionPct, integer: true) ?? 10),
            "positions": .number(number(positions, integer: true) ?? 4),
            "reserve_pct": .number(number(reservePct, integer: true) ?? 60),
            "hold_sessions": .number(number(holdSessions, integer: true) ?? 3),
            "open_protection_pct": .number(number(openProtectionPct, integer: true) ?? 10),
            "buy_bps": .number(number(buyBps) ?? 2.5),
            "sell_bps": .number(number(sellBps) ?? 2.5),
            "minimum_commission": .number(number(minimumCommission, cents: true) ?? 500),
            "transfer_bps": .number(number(transferBps) ?? 0.1),
            "sell_tax_bps": .number(number(sellTaxBps) ?? 5),
            "slippage_bps": .number(number(slippageBps) ?? 5),
        ]
        if let value = number(stockExposurePct) { rules["stock_exposure_pct"] = .number(value) }
        if let value = number(groupExposurePct) { rules["group_exposure_pct"] = .number(value) }
        if let value = number(grossExposurePct) { rules["gross_exposure_pct"] = .number(value) }
        var strategyParameters: [String: JSONValue] = [:]
        for (key, text) in parameters {
            if let value = number(text) { strategyParameters[key] = .number(value) }
        }
        return .object([
            "strategy": .object(["template": .text(template.rawValue), "parameters": .object(strategyParameters)]),
            "variant": .text(variant),
            "require_complete_ranking": .boolean(requireCompleteRanking && variant == "top"),
            "entry_day": .text(entryDay),
            "plan": .object(plan),
            "rules": .object(rules)
        ])
    }
}

// MARK: - Strategy rule summary helpers

private let strategyEntryFields: [StrategyField] = [
    StrategyField(key: "strategy.template", label: "策略模板", options: ["breakout": "放量突破", "ma_cross": "EMA 趋势交叉", "rsi_reversion": "RSI 均值回归", "boll_reversion": "BOLL 均值回归"]),
    StrategyField(key: "variant", label: "同日信号", options: ["top": "各板块只买第一名", "all": "买入全部入选标的"]),
    StrategyField(key: "require_complete_ranking", label: "排名行情", options: ["false": "按可评标的", "true": "等待全部成分齐备"]),
    StrategyField(key: "plan.criteria.breakout", label: "突破条件", options: ["confirmed": "收盘突破且量比 ≥ 1.5", "close": "收盘突破"]),
    StrategyField(key: "entry_day", label: "入场检查日", options: ["daily": "每个交易日", "mon": "周一", "tue": "周二", "wed": "周三", "thu": "周四", "fri": "周五"]),
    StrategyField(key: "plan.depth", label: "研究深度", options: ["light": "轻量（日线）", "standard": "标准", "deep": "深度"]),
    StrategyField(key: "plan.criteria.min_rvol", label: "最低量比（倍）", optional: true),
    StrategyField(key: "plan.criteria.min_excess_5", label: "近 5 日最低超额（百分点）", optional: true),
    StrategyField(key: "plan.criteria.min_bullish", label: "最少多头周期", optional: true),
]
private let strategyParameterFields: [StrategyField] = [
    StrategyField(key: "strategy.parameters.fast", label: "快速 EMA", optional: true),
    StrategyField(key: "strategy.parameters.slow", label: "慢速 EMA", optional: true),
    StrategyField(key: "strategy.parameters.period", label: "指标周期", optional: true),
    StrategyField(key: "strategy.parameters.oversold", label: "超卖阈值", optional: true),
    StrategyField(key: "strategy.parameters.exit_rsi", label: "回归阈值", optional: true),
    StrategyField(key: "strategy.parameters.multiple", label: "标准差倍数", optional: true),
]
private let strategyRiskFields: [StrategyField] = [
    StrategyField(key: "rules.position_pct", label: "单股预算上限（%）"),
    StrategyField(key: "rules.positions", label: "最多持仓（只）"),
    StrategyField(key: "rules.reserve_pct", label: "现金预留（%）"),
    StrategyField(key: "rules.hold_sessions", label: "最长持有（交易日）"),
    StrategyField(key: "rules.open_protection_pct", label: "开盘保护幅度（±%）"),
]
private let strategyExposureFields: [StrategyField] = [
    StrategyField(key: "rules.stock_exposure_pct", label: "单股敞口（%）", optional: true),
    StrategyField(key: "rules.group_exposure_pct", label: "单板块敞口（%）", optional: true),
    StrategyField(key: "rules.gross_exposure_pct", label: "总持仓敞口（%）", optional: true),
]
private let strategyCostFields: [StrategyField] = [
    StrategyField(key: "rules.buy_bps", label: "买入佣金（基点）"),
    StrategyField(key: "rules.sell_bps", label: "卖出佣金（基点）"),
    StrategyField(key: "rules.minimum_commission", label: "每笔最低佣金（元）", cents: true),
    StrategyField(key: "rules.transfer_bps", label: "过户费（基点）"),
    StrategyField(key: "rules.sell_tax_bps", label: "卖出税费（基点）"),
    StrategyField(key: "rules.slippage_bps", label: "双边滑点（基点）"),
]
private let strategyAllFields = strategyEntryFields + strategyParameterFields + strategyRiskFields + strategyExposureFields + strategyCostFields

private func valueFor(spec: JSONValue, field: StrategyField) -> String {
    let parts = field.key.split(separator: ".").map(String.init)
    var current: JSONValue? = spec
    for part in parts {
        current = current?.objectValue?[part]
    }
    guard let value = current else { return "" }
    if let text = value.stringValue, let option = field.options?[text] { return option }
    if let bool = value.boolValue, let option = field.options?[String(bool)] { return option }
    if let number = value.doubleValue {
        if field.cents { return String(format: "%.2f", number / 100) }
        if number.truncatingRemainder(dividingBy: 1) == 0 { return String(Int(number)) }
        return String(number)
    }
    if let text = value.stringValue { return text }
    return value.displayText
}

private func readable(field: StrategyField, value: String) -> String {
    if value.isEmpty { return "不限" }
    return value
}

private func ruleChanges(before: JSONValue, after: JSONValue) -> [(label: String, before: String, after: String)] {
    strategyAllFields.flatMap { field in
        let a = valueFor(spec: before, field: field)
        let b = valueFor(spec: after, field: field)
        return a == b ? [] : [(field.label, readable(field: field, value: a), readable(field: field, value: b))]
    }
}

// MARK: - Backtest view

struct BacktestView: View {
    @ObservedObject var model: AppModel
    @State private var history: [JSONValue] = []
    @State private var versions: [StrategyDefinition] = []
    @State private var defaults: JSONValue?
    @State private var templates: [String: JSONValue] = [:]
    @State private var factors: [JSONValue] = []
    @State private var selectedVersion = ""
    @State private var start = ""
    @State private var end = ""
    @State private var capital = "200000"
    @State private var label = ""
    @State private var selectedStocks: [StockCapsuleItem] = []
    @State private var groupName = ""
    @State private var selectedGroupStocks: [StockCapsuleItem] = []
    @State private var walk = false
    @State private var training = "20"
    @State private var testing = "5"
    @State private var dataset: JSONValue?
    @State private var datasetName = ""
    @State private var run: JSONValue?
    @State private var loading = true
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?
    @State private var editor = false
    @State private var form = StrategyFormState()

    var definition: StrategyDefinition? { versions.first { $0.selectionID == selectedVersion } }
    var priorDefinition: StrategyDefinition? {
        guard let definition else { return nil }
        return versions.first { $0.id == definition.id && $0.revision == definition.revision - 1 }
    }
    var ruleSummaryItems: [(label: String, value: String)] {
        guard let definition else { return [] }
        return strategyAllFields.compactMap { field in
            let value = valueFor(spec: definition.spec, field: field)
            return value.isEmpty ? nil : (field.label, readable(field: field, value: value))
        }
    }
    var ruleChangeItems: [(label: String, before: String, after: String)] {
        guard let definition, let prior = priorDefinition else { return [] }
        return ruleChanges(before: prior.spec, after: definition.spec)
    }
    var editorTitle: String {
        if let definition { return "创建新版本 · 基于 V\(definition.revision) · \(definition.name)" }
        return "新建策略"
    }
    var templateDescription: String {
        templates[form.template.rawValue]?["description"]?.stringValue ?? "收盘评估，下个交易日开盘先卖后买。"
    }
    var strictDisabled: Bool { form.variant != "top" }

    let entryDayOptions = [
        ("daily", "每个交易日"), ("mon", "周一"), ("tue", "周二"), ("wed", "周三"), ("thu", "周四"), ("fri", "周五")
    ]
    let planDepthOptions = [("light", "轻量（日线）"), ("standard", "标准"), ("deep", "深度")]
    let breakoutOptions = [("confirmed", "收盘突破且量比 ≥ 1.5"), ("close", "收盘突破")]
    let variantOptions = [("top", "各板块只买第一名"), ("all", "买入全部入选标的")]
    let rankingOptions = [(false, "按可评标的"), (true, "等待全部成分齐备")]

    var body: some View {
        FWPage(
            title: "策略回测",
            subtitle: "A 股 · 冻结行情快照 · 两种入场规则",
            trailing: {
                HStack(spacing: FWSpacing.sm) {
                    Button("导入行情 JSON", action: importDataset).buttonStyle(FWSecondaryButtonStyle())
                    if dataset != nil { Button("移除 \(datasetName)") { dataset = nil; datasetName = "" }.buttonStyle(FWSecondaryButtonStyle()) }
                }
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        HStack(alignment: .firstTextBaseline) {
                            SectionHeader(title: "策略与样本")
                            Spacer()
                            Button("编辑并保存新版本") { editVersion() }.buttonStyle(FWSecondaryButtonStyle()).disabled(defaults == nil)
                        }
                        FWFormRow(label: "策略版本") {
                            FWDropdown(
                                selection: $selectedVersion,
                                options: [FWDropdownOption(value: "", label: "内置放量突破 · 首次使用")] + versions.map {
                                    FWDropdownOption(value: $0.selectionID, label: "\($0.name) · V\($0.revision) · \($0.template.title)")
                                },
                                minWidth: 420
                            )
                            .onChange(of: selectedVersion) { _, _ in applyVersion() }
                        }
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: FWSpacing.lg) {
                            FWField("开始日期") { TextField("YYYY-MM-DD", text: $start).textFieldStyle(GlassTextFieldStyle()) }
                            FWField("结束日期") { TextField("YYYY-MM-DD", text: $end).textFieldStyle(GlassTextFieldStyle()) }
                            FWField("初始资金") { TextField("200000", text: $capital).textFieldStyle(GlassTextFieldStyle()) }
                        }
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            FWFormRow(label: "回测名称") { TextField("例如：自选放量突破", text: $label).textFieldStyle(GlassTextFieldStyle()) }
                            FWFormRow(label: "证券名称（可多选）") { StockCapsulePicker(items: $selectedStocks, client: model.api, account: model.activeAccountID, placeholder: "输入股票名称搜索加入；留空用自选") }
                        }
                        DisclosureGroup("概念板块与滚动验证") {
                            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                                Text("指定板块后会替代上方的自由证券名称。当前为固定成分分组。").font(.caption).foregroundStyle(.secondary)
                                TextField("板块名称", text: $groupName).textFieldStyle(GlassTextFieldStyle())
                                StockCapsulePicker(items: $selectedGroupStocks, client: model.api, account: model.activeAccountID, placeholder: "成分股名称搜索加入胶囊")
                                Toggle("启用滚动样本外验证", isOn: $walk)
                                if walk {
                                    HStack(spacing: FWSpacing.lg) {
                                        FWField("训练交易日") { TextField("20", text: $training).textFieldStyle(GlassTextFieldStyle()) }.frame(maxWidth: 180)
                                        FWField("测试交易日") { TextField("5", text: $testing).textFieldStyle(GlassTextFieldStyle()) }.frame(maxWidth: 180)
                                    }
                                }
                            }.padding(.top, FWSpacing.md)
                        }
                        HStack {
                            Button(walk ? "运行回测与滚动验证" : "运行两版回测") { Task { await createRun() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(busy || (!selectedVersion.isEmpty && definition == nil))
                            if busy { ProgressView("读取行情并计算…").controlSize(.small) }
                            Spacer(); Text(datasetName.isEmpty ? "行情来自后端仓库" : "使用 \(datasetName)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if loading && versions.isEmpty { BacktestSkeletonView() }
                if !ruleSummaryItems.isEmpty {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            HStack {
                                SectionHeader(title: "策略规则摘要", subtitle: "\(definition?.name ?? "") · V\(definition?.revision ?? 0)")
                                Spacer()
                                if !ruleChangeItems.isEmpty {
                                    Text("相对 V\((definition?.revision ?? 0) - 1) 有 \(ruleChangeItems.count) 处变化")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if !ruleChangeItems.isEmpty {
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    ForEach(Array(ruleChangeItems.enumerated()), id: \.offset) { _, item in
                                        Text("\(item.label) \(item.before) → \(item.after)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                                ForEach(Array(ruleSummaryItems.enumerated()), id: \.offset) { _, item in
                                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                        Text(item.label).font(FWTypography.caption).foregroundStyle(.secondary)
                                        Text(item.value).font(FWTypography.bodySemibold)
                                    }.glassInset()
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !factors.isEmpty {
                    DisclosureGroup("指标与因子字典（\(factors.count) 项）") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                            ForEach(Array(factors.enumerated()), id: \.offset) { _, factor in
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    HStack { Text(factor["label"]?.stringValue ?? "").font(FWTypography.bodySemibold); Spacer(); Text(factor["group"]?.stringValue ?? "").font(FWTypography.caption).foregroundStyle(.secondary) }
                                    Text(factor["description"]?.stringValue ?? "").font(FWTypography.caption).foregroundStyle(.secondary)
                                }.glassInset()
                            }
                        }.padding(.top, FWSpacing.md)
                    }
                }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "历史回测")
                        FWFormRow(label: "选择记录") {
                            FWDropdown(
                                selection: Binding(get: { run?["id"]?.stringValue ?? "" }, set: { id in if !id.isEmpty { Task { await open(id) } } }),
                                options: [FWDropdownOption(value: "", label: "请选择一条回测")] + history.map { item in
                                    FWDropdownOption(
                                        value: item["id"]?.stringValue ?? "",
                                        label: "\(item["label"]?.stringValue ?? "A 股样本") · \(item["strategy_label"]?.stringValue ?? "") · \(item["start"]?.stringValue ?? "") 至 \(item["end"]?.stringValue ?? "")"
                                    )
                                },
                                minWidth: 480
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let run { BacktestResultView(model: model, run: run, versions: versions, refresh: { await open(run["id"]?.stringValue ?? "") }) }
            }
        )
        .task(id: model.activeAccountID) { await load() }.sheet(isPresented: $editor) { versionSheet }
    }

    var versionSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                Text(editorTitle).font(FWTypography.pageTitle).foregroundStyle(FWColors.ink)
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    FWField("策略名称") { TextField("策略名称", text: $form.name).textFieldStyle(GlassTextFieldStyle()) }
                    FWField("策略模板") {
                        FWDropdown(
                            selection: $form.template,
                            options: StrategyTemplate.allCases.map { FWDropdownOption(value: $0, label: $0.title) },
                            minWidth: 280
                        )
                        .onChange(of: form.template) { _, _ in form.applyTemplateDefaults(templates: templates, preserving: [:]) }
                    }
                    Text(templateDescription).font(FWTypography.caption).foregroundStyle(FWColors.muted)
                }

                DisclosureGroup("入场条件") {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                            FWField("同日信号") {
                                FWDropdown(
                                    selection: $form.variant,
                                    options: variantOptions.map { FWDropdownOption(value: $0.0, label: $0.1) },
                                    minWidth: 200
                                )
                                .onChange(of: form.variant) { _, newValue in
                                    if newValue != "top" { form.requireCompleteRanking = false }
                                }
                            }
                            FWField("排名行情") {
                                FWDropdown(
                                    selection: $form.requireCompleteRanking,
                                    options: rankingOptions.map { FWDropdownOption(value: $0.0, label: $0.1) },
                                    minWidth: 200
                                )
                                .disabled(strictDisabled)
                            }
                            FWField("入场检查日") {
                                FWDropdown(selection: $form.entryDay, options: entryDayOptions.map { FWDropdownOption(value: $0.0, label: $0.1) }, minWidth: 200)
                            }
                            FWField("研究深度") {
                                FWDropdown(selection: $form.planDepth, options: planDepthOptions.map { FWDropdownOption(value: $0.0, label: $0.1) }, minWidth: 200)
                            }
                        }
                        FWField("突破条件") {
                            FWDropdown(selection: $form.breakout, options: breakoutOptions.map { FWDropdownOption(value: $0.0, label: $0.1) }, minWidth: 280)
                        }
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                            FWField("最低量比（倍）") { TextField("不限", text: $form.minRvol).textFieldStyle(GlassTextFieldStyle()) }
                            FWField("近 5 日最低超额（百分点）") { TextField("不限", text: $form.minExcess5).textFieldStyle(GlassTextFieldStyle()) }
                        }
                        FWField("最少多头周期") {
                            TextField("不限", text: $form.minBullish)
                                .textFieldStyle(GlassTextFieldStyle())
                                .disabled(form.planDepth == "light")
                        }
                    }.padding(.top, FWSpacing.md)
                }

                DisclosureGroup("模板参数") {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        let schema = templates[form.template.rawValue]?["parameters"]?.objectValue ?? [:]
                        if schema.isEmpty {
                            Text("当前模板无需额外参数").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                        } else {
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                                ForEach(schema.keys.sorted(), id: \.self) { key in
                                    FWField(schema[key]?["label"]?.stringValue ?? key) {
                                        TextField("参数", text: Binding(
                                            get: { form.parameters[key] ?? "" },
                                            set: { form.parameters[key] = $0 }
                                        )).textFieldStyle(GlassTextFieldStyle())
                                    }
                                }
                            }
                        }
                    }.padding(.top, FWSpacing.md)
                }

                DisclosureGroup("风控规则") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                        FWField("单股预算上限（%）") { TextField("10", text: $form.positionPct).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("最多持仓（只）") { TextField("4", text: $form.positions).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("现金预留（%）") { TextField("60", text: $form.reservePct).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("最长持有（交易日）") { TextField("3", text: $form.holdSessions).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("开盘保护幅度（±%）") { TextField("10", text: $form.openProtectionPct).textFieldStyle(GlassTextFieldStyle()) }
                    }.padding(.top, FWSpacing.md)
                }

                DisclosureGroup("敞口控制") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                        FWField("单股敞口（%）") { TextField("不限", text: $form.stockExposurePct).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("单板块敞口（%）") { TextField("不限", text: $form.groupExposurePct).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("总持仓敞口（%）") { TextField("不限", text: $form.grossExposurePct).textFieldStyle(GlassTextFieldStyle()) }
                    }.padding(.top, FWSpacing.md)
                }

                DisclosureGroup("交易成本") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                        FWField("买入佣金（基点）") { TextField("2.5", text: $form.buyBps).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("卖出佣金（基点）") { TextField("2.5", text: $form.sellBps).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("每笔最低佣金（元）") { TextField("5.00", text: $form.minimumCommission).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("过户费（基点）") { TextField("0.1", text: $form.transferBps).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("卖出税费（基点）") { TextField("5", text: $form.sellTaxBps).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("双边滑点（基点）") { TextField("5", text: $form.slippageBps).textFieldStyle(GlassTextFieldStyle()) }
                    }.padding(.top, FWSpacing.md)
                }

                HStack { Spacer(); Button("取消") { editor = false }.buttonStyle(FWSecondaryButtonStyle()); Button("保存为 V\((definition?.revision ?? 0) + 1)") { Task { await publish() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy) }
            }.padding(FWSpacing.xxl).frame(width: 680)
        }
    }

    func load() async {
        loading = true; error = nil
        do {
            async let runs = model.api.request("/api/research/portfolio-backtests", account: model.activeAccountID)
            async let definitions = model.api.request("/api/research/portfolio-backtests/definitions", account: model.activeAccountID)
            history = try await runs.arrayValue ?? []
            let library = try await definitions
            versions = library["versions"]?.arrayValue?.compactMap(StrategyDefinition.init(value:)) ?? []
            defaults = library["defaults"]; templates = library["templates"]?.objectValue ?? [:]
            factors = library["factor_catalog"]?.arrayValue ?? []
            if !versions.contains(where: { $0.selectionID == selectedVersion }) { selectedVersion = versions.first?.selectionID ?? "" }
            applyVersion()
        } catch { self.error = error.fireWatchMessage }
        if start.isEmpty {
            let now = Date()
            end = Self.day(now.addingTimeInterval(-86400)); start = Self.day(now.addingTimeInterval(-32 * 86400))
        }
        loading = false
    }
    static func day(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return String(format: "%04d-%02d-%02d", calendar.component(.year, from: date), calendar.component(.month, from: date), calendar.component(.day, from: date))
    }
    func applyVersion() {
        if let definition {
            form.load(definition: definition, defaults: defaults, templates: templates)
        } else {
            form.load(defaults: defaults, templates: templates)
        }
    }
    func editVersion() {
        if let definition {
            form.load(definition: definition, defaults: defaults, templates: templates)
        } else {
            form.load(defaults: defaults, templates: templates)
        }
        if strictDisabled { form.requireCompleteRanking = false }
        editor = true
    }
    func publish() async {
        busy = true; error = nil
        let body = JSONValue.object([
            "id": .text(definition?.id ?? UUID().uuidString.lowercased()),
            "base_revision": .number(Double(definition?.revision ?? 0)),
            "name": .text(form.name.trimmingCharacters(in: .whitespacesAndNewlines)),
            "spec": form.spec
        ])
        do {
            let saved = try await model.api.request("/api/research/portfolio-backtests/definitions", method: "POST", body: body, account: model.activeAccountID)
            selectedVersion = "\(saved["id"]?.stringValue ?? "")-\(saved["revision"]?.intValue ?? 0)"; editor = false; status = "策略版本已保存。"; await load()
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func createRun() async {
        guard Money.cents(from: capital) != nil else { error = "请输入有效资金。"; return }
        busy = true; error = nil; status = nil
        let selectedSymbols = selectedStocks.isEmpty ? model.account.stocks.map(\.symbol).filter { $0.hasPrefix("sh") || $0.hasPrefix("sz") || $0.hasPrefix("bj") } : selectedStocks.map(\.symbol)
        var body: [String: JSONValue] = ["start": .text(start), "end": .text(end), "capital": .text(capital), "label": .text(label),
            "symbols": .array(selectedSymbols.map(JSONValue.text)), "require_complete_ranking": .boolean(definition?.requireCompleteRanking ?? false)]
        if let definition { body["definition"] = definition.reference }
        if !groupName.isEmpty && !selectedGroupStocks.isEmpty { body["groups"] = .array([.object(["name": .text(groupName), "symbols": .array(selectedGroupStocks.map(\.symbol).map(JSONValue.text))])]) }
        if walk, let train = Int(training), let test = Int(testing) { body["walk_forward"] = .object(["training_sessions": .number(Double(train)), "test_sessions": .number(Double(test))]) }
        if let dataset { body["dataset"] = dataset; if selectedStocks.isEmpty { body.removeValue(forKey: "symbols") } }
        do {
            run = try await model.api.request("/api/research/portfolio-backtests", method: "POST", body: .object(body), account: model.activeAccountID, timeout: 150)
            status = "回测已保存，可用冻结快照复跑核验。"; history = try await model.api.request("/api/research/portfolio-backtests", account: model.activeAccountID).arrayValue ?? []
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func open(_ id: String) async {
        guard !id.isEmpty else { run = nil; return }
        error = nil
        do { run = try await model.api.request("/api/research/portfolio-backtests/\(id)", account: model.activeAccountID) }
        catch { self.error = error.fireWatchMessage }
    }
    static func codes(_ text: String) -> [String] { text.split { $0.isWhitespace || $0 == "," || $0 == "，" || $0 == "、" }.map(String.init) }
    func importDataset() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            guard data.count <= 8 * 1024 * 1024 else { error = "行情文件最大 8 MB。"; return }
            dataset = try JSONDecoder().decode(JSONValue.self, from: data)
            guard dataset?.objectValue != nil else { dataset = nil; error = "行情文件须为 JSON 对象。"; return }
            datasetName = url.lastPathComponent
        } catch { self.error = "无法读取行情 JSON，请检查文件格式。" }
    }
}

struct BacktestSkeletonView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xl) {
            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    SectionHeader(title: "策略与样本")
                    HStack { LoadingBlock(rows: 1).frame(height: 24).frame(maxWidth: .infinity) }
                    HStack { LoadingBlock(rows: 1).frame(height: 24).frame(maxWidth: .infinity) }
                    LoadingBlock(rows: 2)
                }
            }
            GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "策略规则摘要"); LoadingBlock(rows: 3) } }
            GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "历史回测"); LoadingBlock(rows: 2) } }
        }
    }
}

struct BacktestResultView: View {
    @ObservedObject var model: AppModel
    let run: JSONValue
    let versions: [StrategyDefinition]
    let refresh: () async -> Void
    @State private var arm = "top"
    @State private var verifying = false
    @State private var status: String?
    @State private var error: String?
    @State private var compareID = ""
    @State private var sensitivity = false
    @State private var robustness = false
    @State private var quantTools = false

    var report: JSONValue? { run["performance"]?["variants"]?[arm] }
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xl) {
            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    HStack {
                        SectionHeader(title: run["label"]?.stringValue ?? "A 股样本", subtitle: "\(run["start"]?.stringValue ?? "") 至 \(run["end"]?.stringValue ?? "")")
                        Spacer()
                        if verifying { ProgressView().controlSize(.small) }
                        Button("复跑核验") { Task { await verify() } }.buttonStyle(FWSecondaryButtonStyle()).disabled(verifying)
                        Button("版本对比", action: compare).buttonStyle(FWSecondaryButtonStyle()).disabled(compareID.isEmpty)
                    }
                    if let status { StatusMessage(text: status) }
                    if let error { ErrorBanner(text: error) }
                    Text("期初资金 \(RecordText.value(run["capital"], key: "capital")) · 基准区间 \(RecordText.value(run["benchmark_pct"], key: "benchmark_pct")) · 来源 \(run["source"]?.stringValue ?? "—")")
                        .font(FWTypography.caption).foregroundStyle(FWColors.muted)
                    FWFormRow(label: "版本对照") {
                        FWDropdown(
                            selection: $compareID,
                            options: [FWDropdownOption(value: "", label: "选择策略版本")] + versions.map { FWDropdownOption(value: $0.selectionID, label: "\($0.name) · V\($0.revision)") },
                            minWidth: 320
                        )
                    }
                    Text("输入快照 SHA-256 · \(run["input_hash"]?.stringValue ?? "—")").font(FWTypography.caption).foregroundStyle(FWColors.quiet).textSelection(.enabled)
                    HStack(spacing: FWSpacing.sm) {
                        FWSegmentedControl(
                            options: [FWSegmentedOption(value: "top", label: "集中度限制"), FWSegmentedOption(value: "all", label: "所有确认信号")],
                            selection: $arm
                        )
                        .frame(maxWidth: 340, alignment: .leading)
                        Spacer()
                        if run["walk_forward"] != nil {
                            Button(robustness ? "收起稳健性" : "稳健性实验室") { robustness.toggle() }.buttonStyle(FWSecondaryButtonStyle())
                        }
                        Button(sensitivity ? "收起敏感性" : "参数敏感性") { sensitivity.toggle() }.buttonStyle(FWSecondaryButtonStyle())
                        Button(quantTools ? "收起量化工具" : "量化工具") { quantTools.toggle() }.buttonStyle(FWSecondaryButtonStyle())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let report { PerformanceReportView(report: report) }
            if sensitivity { SensitivityView(model: model, run: run) }
            if robustness { RobustnessView(model: model, run: run) }
            if quantTools { QuantToolsView(model: model, run: run) }
            if let variants = run["variants"]?.arrayValue {
                ForEach(Array(variants.enumerated()), id: \.offset) { _, variant in
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            SectionHeader(title: variant["id"]?.stringValue == "top" ? "集中度限制 · 成交明细" : "所有确认信号 · 成交明细")
                            RecordTable(columns: [RecordColumn(key: "date", title: "交易日", width: 100), RecordColumn(key: "symbol", title: "证券代码", width: 100),
                                RecordColumn(key: "side", title: "方向", width: 56), RecordColumn(key: "quantity", title: "股数"),
                                RecordColumn(key: "price", title: "成交价"), RecordColumn(key: "amount", title: "成交金额"),
                                RecordColumn(key: "realized", title: "已实现")], rows: variant["fills"]?.arrayValue ?? [])
                            DisclosureGroup("每日净值") { RecordTable(columns: [RecordColumn(key: "date", title: "交易日"), RecordColumn(key: "equity", title: "资产"),
                                RecordColumn(key: "drawdown_pct", title: "回撤")], rows: variant["daily"]?.arrayValue ?? []) }
                        }
                    }
                }
            }
            GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.lg) { SectionHeader(title: "行情覆盖")
                RecordTable(columns: [RecordColumn(key: "symbol", title: "证券代码"), RecordColumn(key: "warmup_bars", title: "前置日线"),
                    RecordColumn(key: "minute_bars", title: "分钟线"), RecordColumn(key: "missing_sessions", title: "缺少日线的交易日")], rows: run["coverage"]?.arrayValue ?? [])
            } }
        }
    }
    func verify() async {
        verifying = true; status = nil; error = nil
        do {
            let result = try await model.api.request("/api/research/portfolio-backtests/\(run["id"]?.stringValue ?? "")/verify", method: "POST", body: .object([:]), account: model.activeAccountID, timeout: 120)
            status = result["verified"]?.boolValue == true ? "复跑一致，行情快照与计算结果已核验。" : "复跑结果与保存的记录存在差异。"
        } catch { self.error = error.fireWatchMessage }
        verifying = false
    }
    func compare() {
        guard let definition = versions.first(where: { $0.selectionID == compareID }) else { return }
        Task {
            error = nil
            do {
                let result = try await model.api.request("/api/research/portfolio-backtests/\(run["id"]?.stringValue ?? "")/compare-version", method: "POST",
                    body: .object(["definition": definition.reference, "baseline_variant": .text("top")]), account: model.activeAccountID, timeout: 120)
                status = "版本对比已保存为新回测记录：\(result["id"]?.stringValue ?? "已完成")。"
            } catch { self.error = error.fireWatchMessage }
        }
    }
}

struct PerformancePoint: Identifiable {
    let date: String
    let strategy: Double?
    let benchmark: Double?
    var id: String { date }
}

struct PerformanceReportView: View {
    let report: JSONValue
    var points: [PerformancePoint] {
        report["series"]?.arrayValue?.compactMap { row in
            guard let date = row["date"]?.stringValue else { return nil }
            return PerformancePoint(date: date, strategy: row["strategy_index"]?.doubleValue, benchmark: row["benchmark_index"]?.doubleValue)
        } ?? []
    }
    var drawdownPoints: [PerformancePoint] {
        report["series"]?.arrayValue?.compactMap { row in
            guard let date = row["date"]?.stringValue, let drawdown = row["drawdown_pct"]?.doubleValue else { return nil }
            return PerformancePoint(date: date, strategy: -drawdown, benchmark: nil)
        } ?? []
    }
    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                SectionHeader(title: "收益与风险", subtitle: "年化按 252 个交易日 · 无风险利率 0%")
                let summary = report["summary"]
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: FWSpacing.md)], spacing: FWSpacing.lg) {
                    MetricView(label: "累计收益", value: RecordText.value(summary?["total_return_pct"], key: "total_return_pct"))
                    MetricView(label: "年化收益", value: RecordText.value(summary?["annualized_return_pct"], key: "annualized_return_pct"))
                    MetricView(label: "最大回撤", value: RecordText.value(summary?["max_drawdown_pct"], key: "max_drawdown_pct"))
                    MetricView(label: "Sharpe", value: summary?["sharpe"]?.displayText ?? "—")
                    MetricView(label: "Sortino", value: summary?["sortino"]?.displayText ?? "—")
                    MetricView(label: "Calmar", value: summary?["calmar"]?.displayText ?? "—")
                    MetricView(label: "年化波动", value: RecordText.value(summary?["annualized_volatility_pct"], key: "annualized_volatility_pct"))
                    MetricView(label: "Beta", value: summary?["beta"]?.displayText ?? "—")
                    MetricView(label: "95% VaR（日）", value: RecordText.value(summary?["var_95_pct"], key: "var_95_pct"))
                    MetricView(label: "95% CVaR（日）", value: RecordText.value(summary?["cvar_95_pct"], key: "cvar_95_pct"))
                    MetricView(label: "年化 Alpha", value: RecordText.value(summary?["alpha_annualized_pct"], key: "alpha_annualized_pct"))
                    MetricView(label: "信息比率", value: summary?["information_ratio"]?.displayText ?? "—")
                }
                if !points.isEmpty {
                    Text("策略与基准归一化净值").font(.headline)
                    Chart {
                        ForEach(points) { point in
                            if let strategy = point.strategy { LineMark(x: .value("日期", point.date), y: .value("净值", strategy), series: .value("序列", "策略")).foregroundStyle(.blue) }
                            if let benchmark = point.benchmark { LineMark(x: .value("日期", point.date), y: .value("净值", benchmark), series: .value("序列", "基准")).foregroundStyle(.purple) }
                        }
                    }.frame(height: 240)
                }
                if !drawdownPoints.isEmpty {
                    Text("策略回撤曲线").font(.headline)
                    Chart {
                        ForEach(drawdownPoints) { point in
                            if let strategy = point.strategy { AreaMark(x: .value("日期", point.date), y: .value("回撤", strategy)).foregroundStyle(FWColors.down.opacity(0.6)) }
                        }
                    }.frame(height: 180)
                }
                HStack(alignment: .top, spacing: FWSpacing.xl) {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) { Text("月度收益").font(.headline)
                        RecordTable(columns: [RecordColumn(key: "month", title: "月份"), RecordColumn(key: "return_pct", title: "收益率")], rows: report["monthly"]?.arrayValue ?? []) }
                    VStack(alignment: .leading, spacing: FWSpacing.lg) { Text("主要回撤区间").font(.headline)
                        RecordTable(columns: [RecordColumn(key: "peak_day", title: "峰值日"), RecordColumn(key: "trough_day", title: "谷底日"),
                            RecordColumn(key: "recovery_day", title: "恢复日"), RecordColumn(key: "depth_pct", title: "深度")], rows: report["drawdowns"]?.arrayValue ?? []) }
                }
                DisclosureGroup("交易统计与指标口径") {
                    HStack(alignment: .top, spacing: FWSpacing.xxxl) { RecordInspector(value: report["trades"]); RecordInspector(value: report["unavailable"]) }.padding(.top, FWSpacing.md)
                }
                DisclosureGroup("每日绩效") { RecordTable(columns: [RecordColumn(key: "date", title: "交易日"), RecordColumn(key: "equity", title: "资产"),
                    RecordColumn(key: "return_pct", title: "日收益"), RecordColumn(key: "drawdown_pct", title: "回撤"), RecordColumn(key: "exposure_pct", title: "暴露")], rows: report["series"]?.arrayValue ?? []) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SensitivityView: View {
    @ObservedObject var model: AppModel
    let run: JSONValue
    @State private var holding = "1,3,5"
    @State private var position = "5,10"
    @State private var slippage = "5,10"
    @State private var study: JSONValue?
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    var scenarioRows: [JSONValue] {
        study?["scenarios"]?.arrayValue?.map { row in
            var fields = row.objectValue ?? [:]
            for (key, value) in row["stats"]?.objectValue ?? [:] { fields[key] = value }
            return .object(fields)
        } ?? []
    }
    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "参数敏感性", subtitle: "相同冻结行情 · 重算信号、成本与净值")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                    FWField("持有交易日（逗号分隔）") { TextField("1,3,5", text: $holding).textFieldStyle(GlassTextFieldStyle()) }
                    FWField("单笔仓位 %") { TextField("5,10", text: $position).textFieldStyle(GlassTextFieldStyle()) }
                    FWField("滑点 bp") { TextField("5,10", text: $slippage).textFieldStyle(GlassTextFieldStyle()) }
                }
                HStack(spacing: FWSpacing.sm) { Button("运行并保存检验") { Task { await start() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(busy)
                    Button("复跑当前检验") { Task { await verify() } }.buttonStyle(FWSecondaryButtonStyle()).disabled(study?["id"]?.stringValue == nil || busy)
                    if busy { ProgressView().controlSize(.small) } }
                if let status { StatusMessage(text: status) }
                if let error { ErrorBanner(text: error) }
                if busy && study == nil { LoadingBlock(rows: 4) }
                if let study {
                    RecordTable(columns: [RecordColumn(key: "index", title: "情景", width: 56), RecordColumn(key: "return_pct", title: "累计收益"),
                        RecordColumn(key: "drawdown_pct", title: "最大回撤"), RecordColumn(key: "pnl", title: "净盈亏"),
                        RecordColumn(key: "change", title: "参数变化"), RecordColumn(key: "unavailable", title: "说明")], rows: scenarioRows)
                    DisclosureGroup("检验完整结果") { RecordInspector(value: study, excluded: ["scenarios"]) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    func levels(_ text: String) throws -> [JSONValue] {
        let values = text.split { $0 == "," || $0 == "，" || $0.isWhitespace }.map(String.init)
        guard !values.isEmpty else { return [] }
        return try values.map { guard let value = Double($0), value.isFinite else { throw APIError.invalidResponse }; return .number(value) }
    }
    func start() async {
        busy = true; error = nil
        do {
            let body = JSONValue.object(["variant": .text("top"), "period": .text("full"), "compare_coverage": .boolean(false),
                "levels": .object(["hold_sessions": .array(try levels(holding)), "position_pct": .array(try levels(position)), "slippage_bps": .array(try levels(slippage))])])
            study = try await model.api.request("/api/research/portfolio-backtests/\(run["id"]?.stringValue ?? "")/sensitivity", method: "POST", body: body, account: model.activeAccountID, timeout: 150)
            status = "敏感性检验已保存。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func verify() async {
        guard let id = study?["id"]?.stringValue else { return }
        busy = true; error = nil
        do {
            let result = try await model.api.request("/api/research/portfolio-backtests/\(run["id"]?.stringValue ?? "")/sensitivity/\(id)/verify", method: "POST", body: .object([:]), account: model.activeAccountID, timeout: 150)
            status = result["verified"]?.boolValue == true ? "检验复跑结果一致。" : "检验复跑结果与归档存在差异。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
}

struct RobustnessView: View {
    @ObservedObject var model: AppModel
    let run: JSONValue
    @State private var firstFactor = "hold_sessions"
    @State private var secondFactor = ""
    @State private var firstValues = "2,5,10"
    @State private var secondValues = ""
    @State private var training = "60"
    @State private var testing = "10"
    @State private var objective = "sharpe"
    @State private var minTrades = "5"
    @State private var tail = ""
    @State private var report: JSONValue?
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    let factors = [
        "hold_sessions": "最长持有（日）",
        "position_pct": "单笔仓位（%）",
        "min_rvol": "最低量比（倍）",
        "commission_multiple": "佣金倍数",
        "slippage_bps": "单边滑点（bp）",
    ]
    let objectives = [
        "pnl": "累计盈亏", "return_pct": "收益率", "sharpe": "Sharpe",
        "max_drawdown_pct": "最大回撤", "profit_factor": "盈亏比", "win_rate": "胜率",
    ]

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "稳健性实验室", subtitle: "双因素网格 · 训练期选参 · 验证期评估")
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    FWFormRow(label: "参数一", labelWidth: 112) {
                        HStack(spacing: FWSpacing.sm) {
                            FWDropdown(selection: $firstFactor, options: Array(factors.keys.sorted()).map { FWDropdownOption(value: $0, label: factors[$0] ?? $0) }, minWidth: 170)
                            TextField("取值，如 2,5,10", text: $firstValues).textFieldStyle(GlassTextFieldStyle())
                        }
                    }
                    FWFormRow(label: "参数二（可选）", labelWidth: 112) {
                        HStack(spacing: FWSpacing.sm) {
                            FWDropdown(selection: $secondFactor, options: [FWDropdownOption(value: "", label: "无")] + Array(factors.keys.sorted()).map { FWDropdownOption(value: $0, label: factors[$0] ?? $0) }, minWidth: 170)
                            TextField("取值，如 5,10", text: $secondValues).textFieldStyle(GlassTextFieldStyle())
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 5), spacing: FWSpacing.md) {
                        FWField("训练窗") { TextField("60", text: $training).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("验证窗") { TextField("10", text: $testing).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("优化目标") {
                            FWDropdown(selection: $objective, options: Array(objectives.keys.sorted()).map { FWDropdownOption(value: $0, label: objectives[$0] ?? $0) }, minWidth: 110)
                        }
                        FWField("最少交易") { TextField("5", text: $minTrades).textFieldStyle(GlassTextFieldStyle()) }
                        FWField("截断尾期") { TextField("可选", text: $tail).textFieldStyle(GlassTextFieldStyle()) }
                    }
                }
                HStack { Button("运行稳健性实验") { Task { await start() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(busy)
                    if busy { ProgressView().controlSize(.small) } }
                if let status { StatusMessage(text: status) }
                if let error { ErrorBanner(text: error) }
                if busy && report == nil { LoadingBlock(rows: 5) }
                if let report { renderReport(report) }
            }
        }
    }

    func renderReport(_ report: JSONValue) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            Text("最优组合：\(label(for: report["selected"]?["change"])) · 训练期 \(dateRange(report["training"])) · 验证期 \(dateRange(report["testing"]))")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                MetricView(label: "训练目标分", value: report["selected"]?["score"]?.displayText ?? "—")
                MetricView(label: "验证收益", value: RecordText.value(report["test_stats"]?["return_pct"], key: "return_pct"))
                MetricView(label: "验证回撤", value: RecordText.value(report["test_stats"]?["drawdown_pct"], key: "drawdown_pct"))
                MetricView(label: "验证盈亏", value: RecordText.value(report["test_stats"]?["pnl"], key: "pnl"))
            }
            if let check = report["truncated_check"] {
                Text("截断最后 \(check["tail_sessions"]?.displayText ?? "—") 日复跑：收益率 \(RecordText.value(check["truncated_return_pct"], key: "truncated_return_pct"))，差异 \(RecordText.value(check["return_delta_pct"], key: "return_delta_pct"))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let grid = report["grid"]?.arrayValue, !grid.isEmpty {
                Text("网格结果").font(.headline)
                RecordTable(columns: [
                    RecordColumn(key: "change", title: "参数组合"),
                    RecordColumn(key: "score", title: "目标分"),
                    RecordColumn(key: "pnl", title: "累计盈亏"),
                    RecordColumn(key: "return_pct", title: "收益率"),
                    RecordColumn(key: "drawdown_pct", title: "最大回撤"),
                    RecordColumn(key: "closed", title: "交易数"),
                ], rows: gridRows(grid, report))
                heatmap(report)
            }
        }
    }

    func gridRows(_ grid: [JSONValue], _ report: JSONValue) -> [JSONValue] {
        grid.map { row in
            var fields: [String: JSONValue] = [:]
            fields["change"] = .text(label(for: row["change"]))
            fields["score"] = row["score"] ?? .text("—")
            fields["closed"] = row["closed"] ?? .number(0)
            for (key, value) in row["stats"]?.objectValue ?? [:] { fields[key] = value }
            return .object(fields)
        }
    }

    func heatmap(_ report: JSONValue) -> some View {
        let keys = report["grid"]?.arrayValue?.first?["change"]?.objectValue?.keys.map { $0 } ?? []
        guard keys.count == 2, let grid = report["grid"]?.arrayValue else { return AnyView(EmptyView()) }
        let a = keys[0], b = keys[1]
        let aValues = Set(grid.compactMap { $0["change"]?[a]?.doubleValue }).sorted()
        let bValues = Set(grid.compactMap { $0["change"]?[b]?.doubleValue }).sorted()
        let max = grid.compactMap { $0["score"]?.doubleValue }.max() ?? 1
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.sm) {
            Text("\(factors[a] ?? a) × \(factors[b] ?? b) 热力图").font(.headline)
            HStack(spacing: FWSpacing.xxs) {
                Text("").frame(width: 60, alignment: .trailing)
                ForEach(aValues, id: \.self) { value in Text(String(format: "%g", value)).font(.caption).frame(width: 48) }
            }
            ForEach(bValues, id: \.self) { bv in
                HStack(spacing: FWSpacing.xxs) {
                    Text(String(format: "%g", bv)).font(.caption).frame(width: 60, alignment: .trailing)
                    ForEach(aValues, id: \.self) { av in
                        let row = grid.first { $0["change"]?[a]?.doubleValue == av && $0["change"]?[b]?.doubleValue == bv }
                        let score = row?["score"]?.doubleValue ?? 0
                        let selected = row?["index"]?.intValue == report["selected"]?["index"]?.intValue
                        Text(String(format: "%.2f", score))
                            .font(.caption2)
                            .frame(width: 48, height: 28)
                            .background(heatmapColor(score: score, max: max, selected: selected))
                            .cornerRadius(4)
                    }
                }
            }
        })
    }

    func heatmapColor(score: Double, max: Double, selected: Bool) -> Color {
        if selected { return .yellow.opacity(0.6) }
        let ratio = max > 0 ? score / max : 0
        return .green.opacity(0.2 + ratio * 0.6)
    }

    func label(for change: JSONValue?) -> String {
        guard let object = change?.objectValue, !object.isEmpty else { return "原参数" }
        return object.map { "\(factors[$0] ?? $0): \(String(format: "%g", $1.doubleValue ?? 0))" }.joined(separator: " · ")
    }

    func dateRange(_ value: JSONValue?) -> String {
        guard let object = value?.objectValue else { return "—" }
        return "\(object["start"]?.stringValue ?? "—") 至 \(object["end"]?.stringValue ?? "—") (\(object["sessions"]?.intValue ?? 0) 日)"
    }

    func values(_ text: String) throws -> [JSONValue] {
        let parts = text.split { $0 == "," || $0 == "，" || $0.isWhitespace }.map(String.init)
        return try parts.map { guard !$0.isEmpty, let value = Double($0), value.isFinite else { throw APIError.invalidResponse }; return .number(value) }
    }

    func start() async {
        busy = true; error = nil; status = nil
        do {
            var grid: [String: JSONValue] = [firstFactor: .array(try values(firstValues))]
            if !secondFactor.isEmpty && !secondValues.isEmpty { grid[secondFactor] = .array(try values(secondValues)) }
            var body: [String: JSONValue] = [
                "grid": .object(grid),
                "training_sessions": .number(Double(training) ?? 60),
                "test_sessions": .number(Double(testing) ?? 10),
                "objective": .text(objective),
                "min_trades": .number(Double(minTrades) ?? 5),
            ]
            if let tailValue = Double(tail), tailValue > 0 { body["truncated_tail_sessions"] = .number(tailValue) }
            report = try await model.api.request("/api/research/portfolio-backtests/\(run["id"]?.stringValue ?? "")/robustness", method: "POST", body: .object(body), account: model.activeAccountID, timeout: 180)
            status = "稳健性实验完成。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
}


struct QuantToolsView: View {
    @ObservedObject var model: AppModel
    let run: JSONValue
    @State private var variant = "top"
    @State private var predLen = "5"
    @State private var riskResult: JSONValue?
    @State private var forecastResult: JSONValue?
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    let captions = ["all": "原规则 · 所有确认信号", "top": "集中度限制 · 同日只取第一", "walk": "滚动样本外"]

    var variants: [JSONValue] { run["variants"]?.arrayValue ?? [] }
    var selectedVariant: JSONValue? { variants.first { $0["id"]?.stringValue == variant } }

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "量化工具", subtitle: "quant-trading-math 风险分析 · Kronos K 线预测")
                FWSegmentedControl(
                    options: variants.map { item in
                        FWSegmentedOption(
                            value: item["id"]?.stringValue ?? "",
                            label: captions[item["id"]?.stringValue ?? ""] ?? (item["id"]?.stringValue ?? "")
                        )
                    },
                    selection: $variant
                )
                .frame(maxWidth: 560, alignment: .leading)

                HStack(spacing: FWSpacing.lg) {
                    Button("运行风险分析") { Task { await analyzeRisk() } }
                        .buttonStyle(FWPrimaryButtonStyle())
                        .disabled(busy || selectedVariant == nil)
                    HStack(spacing: FWSpacing.sm) {
                        Text("预测步数").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                        TextField("5", text: $predLen).textFieldStyle(GlassTextFieldStyle()).frame(width: 80)
                    }
                    Button("运行 Kronos 预测") { Task { await forecastKronos() } }
                        .buttonStyle(FWSecondaryButtonStyle())
                        .disabled(busy || selectedVariant == nil)
                    if busy { ProgressView().controlSize(.small) }
                }

                if let status { StatusMessage(text: status) }
                if let error { ErrorBanner(text: error) }
                if busy && riskResult == nil && forecastResult == nil { LoadingBlock(rows: 4) }

                if let risk = riskResult {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "风险摘要", subtitle: risk["source"]?.stringValue ?? "quant-trading-math")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                            MetricView(label: "Sharpe", value: risk["sharpe"]?.displayText ?? "—")
                            MetricView(label: "年化 Sharpe", value: risk["annualized_sharpe"]?.displayText ?? "—")
                            MetricView(label: "年化波动率", value: RecordText.value(risk["volatility_annualized"], key: "volatility_annualized"))
                            MetricView(label: "最大回撤", value: RecordText.value(risk["max_drawdown"], key: "max_drawdown"))
                            MetricView(label: "95% VaR", value: RecordText.value(risk["var"], key: "var"))
                            MetricView(label: "95% ES", value: RecordText.value(risk["expected_shortfall"], key: "expected_shortfall"))
                            MetricView(label: "Kelly 比例", value: risk["kelly_fraction"]?.displayText ?? "—")
                            MetricView(label: "样本数", value: risk["sample_count"]?.displayText ?? "—")
                        }
                    }
                }

                if let forecast = forecastResult, let rows = forecast["forecast"]?.arrayValue {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "Kronos 预测", subtitle: "未来 \(rows.count) 根 K 线")
                        RecordTable(columns: [RecordColumn(key: "time", title: "时间"),
                            RecordColumn(key: "open", title: "开盘"), RecordColumn(key: "high", title: "最高"),
                            RecordColumn(key: "low", title: "最低"), RecordColumn(key: "close", title: "收盘")], rows: rows)
                    }
                }
            }
        }
    }

    func dailyReturns() -> [Double]? {
        guard let daily = selectedVariant?["daily"]?.arrayValue, daily.count > 1 else { return nil }
        var returns: [Double] = []
        for index in 1..<daily.count {
            guard let previous = daily[index - 1]["equity"]?.doubleValue, previous > 0,
                  let current = daily[index]["equity"]?.doubleValue else { continue }
            returns.append(current / previous - 1)
        }
        return returns.isEmpty ? nil : returns
    }

    func analyzeRisk() async {
        guard let returns = dailyReturns(), returns.count > 1 else {
            error = "日收益序列过短，无法计算。"; return
        }
        if returns.allSatisfy({ abs($0) < 1e-12 }) {
            error = "选中规则在回测期内没有产生交易，日收益全部为零。"; return
        }
        busy = true; error = nil; status = nil
        do {
            let body = JSONValue.object(["returns": .array(returns.map(JSONValue.number)), "periods_per_year": .number(252)])
            riskResult = try await model.api.request("/api/research/quant/qtmath-risk", method: "POST", body: body, account: model.activeAccountID, timeout: 30)
            status = "风险分析完成。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }

    func forecastKronos() async {
        guard let daily = selectedVariant?["daily"]?.arrayValue, daily.count > 2 else {
            error = "日收益序列过短，无法预测。"; return
        }
        let steps = max(1, min(30, Int(predLen) ?? 5))
        let bars: [JSONValue] = daily.map { row in
            guard let date = row["date"]?.stringValue,
                  let equity = row["equity"]?.doubleValue else { return .null }
            return .object(["time": .text(date + "T15:00:00+08:00"), "open": .number(equity),
                            "high": .number(equity), "low": .number(equity), "close": .number(equity), "volume": .number(0)])
        }
        busy = true; error = nil; status = nil
        do {
            let body = JSONValue.object(["bars": .array(bars), "pred_len": .number(Double(steps))])
            forecastResult = try await model.api.request("/api/research/quant/kronos-forecast", method: "POST", body: body, account: model.activeAccountID, timeout: 300)
            status = "Kronos 预测完成。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
}
