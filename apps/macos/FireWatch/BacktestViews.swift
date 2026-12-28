import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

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
    @State private var history: [BacktestListItemDTO] = []
    @State private var versions: [StrategyDefinition] = []
    @State private var defaults: JSONValue?
    @State private var templates: [String: JSONValue] = [:]
    @State private var factors: [FactorCatalogItemDTO] = []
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
    @State private var run: BacktestRunDTO?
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
                    Button("导入行情 JSON", action: importDataset).buttonStyle(.fwSecondary)
                    if dataset != nil { Button("移除 \(datasetName)") { dataset = nil; datasetName = "" }.buttonStyle(.fwSecondary) }
                }
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        HStack(alignment: .firstTextBaseline) {
                            SectionHeader(title: "策略与样本")
                            Spacer()
                            Button("编辑并保存新版本") { editVersion() }.buttonStyle(.fwSecondary).disabled(defaults == nil)
                        }
                        FWField("策略版本") {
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
                            FWField("开始日期") { fwInput("YYYY-MM-DD", text: $start).textFieldStyle(FWTextFieldStyle()) }
                            FWField("结束日期") { fwInput("YYYY-MM-DD", text: $end).textFieldStyle(FWTextFieldStyle()) }
                            FWField("初始资金") { fwInput("200000", text: $capital).textFieldStyle(FWTextFieldStyle()) }
                        }
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            FWField("回测名称") { fwInput("例如：自选放量突破", text: $label).textFieldStyle(FWTextFieldStyle()) }
                            FWField("证券名称（可多选）") { StockCapsulePicker(items: $selectedStocks, apiProvider: { model.api }, placeholder: "输入股票名称搜索加入；留空用自选") }
                        }
                        DisclosureGroup("概念板块与滚动验证") {
                            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                                Text("指定板块后会替代上方的自由证券名称。当前为固定成分分组。").fwText(.detail).foregroundStyle(FWColors.quiet)
                                fwInput("板块名称", text: $groupName).textFieldStyle(FWTextFieldStyle())
                                StockCapsulePicker(items: $selectedGroupStocks, apiProvider: { model.api }, placeholder: "成分股名称搜索加入胶囊")
                                Toggle("启用滚动样本外验证", isOn: $walk)
                                if walk {
                                    HStack(spacing: FWSpacing.lg) {
                                        FWField("训练交易日") { fwInput("20", text: $training).textFieldStyle(FWTextFieldStyle()) }.frame(maxWidth: 180)
                                        FWField("测试交易日") { fwInput("5", text: $testing).textFieldStyle(FWTextFieldStyle()) }.frame(maxWidth: 180)
                                    }
                                }
                            }.padding(.top, FWSpacing.md)
                        }
                        HStack {
                            Button(walk ? "运行回测与滚动验证" : "运行两版回测") { Task { await createRun() } }.buttonStyle(.fwPrimary).disabled(busy || (!selectedVersion.isEmpty && definition == nil))
                            if busy { ProgressView("读取行情并计算…").controlSize(.small) }
                            Spacer(); Text(datasetName.isEmpty ? "行情来自数据仓库" : "使用 \(datasetName)").fwText(.detail).foregroundStyle(FWColors.quiet)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if loading && versions.isEmpty { BacktestSkeletonView() }
                if !ruleSummaryItems.isEmpty {
                    FWSection {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            HStack {
                                SectionHeader(title: "策略规则摘要", subtitle: "\(definition?.name ?? "") · V\(definition?.revision ?? 0)")
                                Spacer()
                                if !ruleChangeItems.isEmpty {
                                    Text("相对 V\((definition?.revision ?? 0) - 1) 有 \(ruleChangeItems.count) 处变化")
                                        .fwText(.detail).foregroundStyle(FWColors.quiet)
                                }
                            }
                            if !ruleChangeItems.isEmpty {
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    ForEach(Array(ruleChangeItems.enumerated()), id: \.offset) { _, item in
                                        Text("\(item.label) \(item.before) → \(item.after)")
                                            .fwText(.detail).foregroundStyle(FWColors.quiet)
                                    }
                                }
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                                ForEach(Array(ruleSummaryItems.enumerated()), id: \.offset) { _, item in
                                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                        Text(item.label).fwText(.label).foregroundStyle(FWColors.muted)
                                        Text(item.value).fwText(.cardTitle)
                                    }.fwInset()
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !factors.isEmpty {
                    DisclosureGroup("指标与因子字典（\(factors.count) 项）") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                            ForEach(factors) { factor in
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(factor.label ?? "").fwText(.cardTitle).foregroundStyle(FWColors.ink)
                                        Spacer()
                                        Text(factor.group ?? "").fwText(.detail).foregroundStyle(FWColors.quiet)
                                    }
                                    Text(factor.description ?? "").fwText(.detail).foregroundStyle(FWColors.quiet)
                                }.fwInset()
                            }
                        }.padding(.top, FWSpacing.md)
                    }
                }
                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "历史回测")
                        FWField("选择记录") {
                            FWDropdown(
                                selection: Binding(get: { run?.id ?? "" }, set: { id in if !id.isEmpty { Task { await open(id) } } }),
                                options: [FWDropdownOption(value: "", label: "请选择一条回测")] + history.map { item in
                                    FWDropdownOption(
                                        value: item.id,
                                        label: "\(item.label ?? "A 股样本") · \(item.strategyLabel ?? "") · \(item.start ?? "") 至 \(item.end ?? "")"
                                    )
                                },
                                minWidth: 480
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let run { BacktestResultView(model: model, run: run, versions: versions, refresh: { await open(run.id) }).id(run.id) }
            }
        )
        .task(id: model.activeAccountID) {
            let target = model.takeSource(.backtest)
            await load()
            if let target, !Task.isCancelled { await open(target) }
        }.sheet(isPresented: $editor) { versionSheet }
    }

    var versionSheet: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: editorTitle)
            ScrollView {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        FWField("策略名称") { fwInput("策略名称", text: $form.name).textFieldStyle(FWTextFieldStyle()) }
                        FWField("策略模板") {
                            FWDropdown(
                                selection: $form.template,
                                options: StrategyTemplate.allCases.map { FWDropdownOption(value: $0, label: $0.title) },
                                minWidth: 280
                            )
                            .onChange(of: form.template) { _, _ in form.applyTemplateDefaults(templates: templates, preserving: [:]) }
                        }
                        Text(templateDescription).fwText(.detail).foregroundStyle(FWColors.quiet)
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
                                FWField("最低量比（倍）") { fwInput("不限", text: $form.minRvol).textFieldStyle(FWTextFieldStyle()) }
                                FWField("近 5 日最低超额（百分点）") { fwInput("不限", text: $form.minExcess5).textFieldStyle(FWTextFieldStyle()) }
                            }
                            FWField("最少多头周期") {
                                fwInput("不限", text: $form.minBullish)
                                    .textFieldStyle(FWTextFieldStyle())
                                    .disabled(form.planDepth == "light")
                            }
                        }.padding(.top, FWSpacing.md)
                    }

                    DisclosureGroup("模板参数") {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            let schema = templates[form.template.rawValue]?["parameters"]?.objectValue ?? [:]
                            if schema.isEmpty {
                                Text("当前模板无需额外参数").fwText(.detail).foregroundStyle(FWColors.quiet)
                            } else {
                                LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                                    ForEach(schema.keys.sorted(), id: \.self) { key in
                                        FWField(schema[key]?["label"]?.stringValue ?? key) {
                                            fwInput("参数", text: Binding(
                                                get: { form.parameters[key] ?? "" },
                                                set: { form.parameters[key] = $0 }
                                            )).textFieldStyle(FWTextFieldStyle())
                                        }
                                    }
                                }
                            }
                        }.padding(.top, FWSpacing.md)
                    }

                    DisclosureGroup("风控规则") {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                            FWField("单股预算上限（%）") { fwInput("10", text: $form.positionPct).textFieldStyle(FWTextFieldStyle()) }
                            FWField("最多持仓（只）") { fwInput("4", text: $form.positions).textFieldStyle(FWTextFieldStyle()) }
                            FWField("现金预留（%）") { fwInput("60", text: $form.reservePct).textFieldStyle(FWTextFieldStyle()) }
                            FWField("最长持有（交易日）") { fwInput("3", text: $form.holdSessions).textFieldStyle(FWTextFieldStyle()) }
                            FWField("开盘保护幅度（±%）") { fwInput("10", text: $form.openProtectionPct).textFieldStyle(FWTextFieldStyle()) }
                        }.padding(.top, FWSpacing.md)
                    }

                    DisclosureGroup("敞口控制") {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                            FWField("单股敞口（%）") { fwInput("不限", text: $form.stockExposurePct).textFieldStyle(FWTextFieldStyle()) }
                            FWField("单板块敞口（%）") { fwInput("不限", text: $form.groupExposurePct).textFieldStyle(FWTextFieldStyle()) }
                            FWField("总持仓敞口（%）") { fwInput("不限", text: $form.grossExposurePct).textFieldStyle(FWTextFieldStyle()) }
                        }.padding(.top, FWSpacing.md)
                    }

                    DisclosureGroup("交易成本") {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                            FWField("买入佣金（基点）") { fwInput("2.5", text: $form.buyBps).textFieldStyle(FWTextFieldStyle()) }
                            FWField("卖出佣金（基点）") { fwInput("2.5", text: $form.sellBps).textFieldStyle(FWTextFieldStyle()) }
                            FWField("每笔最低佣金（元）") { fwInput("5.00", text: $form.minimumCommission).textFieldStyle(FWTextFieldStyle()) }
                            FWField("过户费（基点）") { fwInput("0.1", text: $form.transferBps).textFieldStyle(FWTextFieldStyle()) }
                            FWField("卖出税费（基点）") { fwInput("5", text: $form.sellTaxBps).textFieldStyle(FWTextFieldStyle()) }
                            FWField("双边滑点（基点）") { fwInput("5", text: $form.slippageBps).textFieldStyle(FWTextFieldStyle()) }
                        }.padding(.top, FWSpacing.md)
                    }
                }
            }
            .frame(maxHeight: 480)
            HStack { Spacer(); Button("取消") { editor = false }.buttonStyle(.fwSecondary); Button("保存为 V\((definition?.revision ?? 0) + 1)") { Task { await publish() } }.buttonStyle(.fwPrimary).disabled(form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy) }
        }
        .fwDialog(width: 680)
    }

    func load() async {
        loading = true; error = nil
        do {
            async let runs: [BacktestListItemDTO] = model.api.requestCodable("/api/research/portfolio-backtests", account: model.activeAccountID)
            async let definitions: BacktestDefinitionsDTO = model.api.requestCodable("/api/research/portfolio-backtests/definitions", account: model.activeAccountID)
            history = try await runs
            let library = try await definitions
            versions = library.versions.compactMap { StrategyDefinition(value: $0) }
            defaults = library.defaults; templates = library.templates
            factors = library.factorCatalog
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
            let saved: SaveDefinitionDTO = try await model.api.requestCodable("/api/research/portfolio-backtests/definitions", method: "POST", body: body, account: model.activeAccountID)
            selectedVersion = "\(saved.id)-\(saved.revision)"; editor = false; status = "策略版本已保存。"; await load()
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
            run = try await model.api.requestCodable("/api/research/portfolio-backtests", method: "POST", body: .object(body), account: model.activeAccountID)
            status = "回测已保存，可用冻结快照复跑核验。"; history = try await model.api.requestCodable("/api/research/portfolio-backtests", account: model.activeAccountID)
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func open(_ id: String) async {
        guard !id.isEmpty else { run = nil; return }
        error = nil
        do { run = try await model.api.requestCodable("/api/research/portfolio-backtests/\(id)", account: model.activeAccountID) }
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
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    SectionHeader(title: "策略与样本")
                    HStack { LoadingBlock(rows: 1).frame(height: 24).frame(maxWidth: .infinity) }
                    HStack { LoadingBlock(rows: 1).frame(height: 24).frame(maxWidth: .infinity) }
                    LoadingBlock(rows: 2)
                }
            }
            FWSection { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "策略规则摘要"); LoadingBlock(rows: 3) } }
            FWSection { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "历史回测"); LoadingBlock(rows: 2) } }
        }
    }
}

struct BacktestResultView: View {
    @ObservedObject var model: AppModel
    let run: BacktestRunDTO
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

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xl) {
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    HStack {
                        SectionHeader(title: run.label ?? "A 股样本", subtitle: "\(run.start ?? "") 至 \(run.end ?? "")")
                        Spacer()
                        if verifying { ProgressView().controlSize(.small) }
                        DecisionLinkButton(kind: .backtest, target: run.id, symbols: run.coverage.compactMap { $0["symbol"]?.stringValue })
                        Button("复跑核验") { Task { await verify() } }.buttonStyle(.fwSecondary).disabled(verifying)
                        Button("版本对比", action: compare).buttonStyle(.fwSecondary).disabled(compareID.isEmpty)
                    }
                    if let status { StatusMessage(text: status) }
                    if let error { ErrorBanner(text: error) }
                    Text("期初资金 \(run.capital?.int.map { Money.format($0) } ?? "—") · 基准区间 \(Money.percent(run.benchmarkPct?.double)) · 来源 \(run.source ?? "—")")
                        .fwText(.caption).foregroundStyle(FWColors.quiet)
                    FWField("版本对照") {
                        FWDropdown(
                            selection: $compareID,
                            options: [FWDropdownOption(value: "", label: "选择策略版本")] + versions.map { FWDropdownOption(value: $0.selectionID, label: "\($0.name) · V\($0.revision)") },
                            minWidth: 320
                        )
                    }
                    if run.performance != nil { exportActions }
                    Text("输入快照 SHA-256 · \(run.inputHash ?? "—")").fwText(.caption).foregroundStyle(FWColors.quiet).textSelection(.enabled)
                    HStack(spacing: FWSpacing.sm) {
                        FWSegmentedControl(
                            options: [FWSegmentedOption(value: "top", label: "集中度限制"), FWSegmentedOption(value: "all", label: "所有确认信号")],
                            selection: $arm
                        )
                        .frame(maxWidth: 340, alignment: .leading)
                        Spacer()
                        if run.walkForward != nil {
                            Button(robustness ? "收起稳健性" : "稳健性实验室") { robustness.toggle() }.buttonStyle(.fwSecondary)
                        }
                        Button(sensitivity ? "收起敏感性" : "参数敏感性") { sensitivity.toggle() }.buttonStyle(.fwSecondary)
                        Button(quantTools ? "收起量化工具" : "量化工具") { quantTools.toggle() }.buttonStyle(.fwSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if sensitivity { SensitivityView(model: model, run: run) }
            if robustness { RobustnessView(model: model, run: run) }
            if quantTools { QuantToolsView(model: model, run: run).id(run.id) }
            ForEach(run.variants.filter { $0.id == arm }) { variant in
                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: variant.id == "top" ? "集中度限制 · 成交明细" : "所有确认信号 · 成交明细")
                        FWDataTable<FWTableJSONRow>(
                            columns: fwJSONTableColumns([
                                (key: "date", title: "交易日", numeric: false, signed: false),
                                (key: "symbol", title: "证券代码", numeric: false, signed: false),
                                (key: "side", title: "方向", numeric: false, signed: false),
                                (key: "quantity", title: "股数", numeric: true, signed: false),
                                (key: "price", title: "成交价", numeric: true, signed: false),
                                (key: "amount", title: "成交金额", numeric: true, signed: false),
                                (key: "realized", title: "已实现", numeric: true, signed: true),
                            ]),
                            rows: fwJSONRows(variant.fills),
                            emptyText: "暂无成交明细"
                        )
                        DisclosureGroup("每日净值") { FWDataTable<FWTableJSONRow>(
                            columns: fwJSONTableColumns([
                                (key: "date", title: "交易日", numeric: false, signed: false),
                                (key: "equity", title: "资产", numeric: true, signed: false),
                                (key: "drawdown_pct", title: "回撤", numeric: true, signed: true),
                            ]),
                            rows: fwJSONRows(variant.daily),
                            emptyText: "暂无每日净值数据"
                        ) }
                    }
                }
            }
            FWSection { VStack(alignment: .leading, spacing: FWSpacing.lg) { SectionHeader(title: "行情覆盖")
                FWDataTable<FWTableJSONRow>(
                    columns: fwJSONTableColumns([
                        (key: "symbol", title: "证券代码", numeric: false, signed: false),
                        (key: "warmup_bars", title: "前置日线", numeric: true, signed: false),
                        (key: "minute_bars", title: "分钟线", numeric: true, signed: false),
                        (key: "missing_sessions", title: "缺少日线的交易日", numeric: true, signed: false),
                    ]),
                    rows: fwJSONRows(run.coverage),
                    emptyText: "暂无行情覆盖数据"
                )
            } }
        }
    }
    private var exportActions: some View {
        HStack(spacing: FWSpacing.md) {
            Button("导出 HTML") { export(arm, validation: false) }.buttonStyle(.fwSecondary)
            if let available = run.performance?["walk_forward"]?.objectValue {
                if available[arm] != nil {
                    Button("导出样本外报告") { export(arm, validation: true) }.buttonStyle(.fwSecondary)
                }
                if available["walk"] != nil {
                    Button("导出滚动选择报告") { export("walk", validation: true) }.buttonStyle(.fwSecondary)
                }
            }
        }
    }

    private func export(_ key: String, validation: Bool) {
        error = nil
        status = nil
        do {
            let html = try run.html(arm: key, validation: validation)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.html]
            panel.nameFieldStringValue = "FireWatch-\(run.id)-\(validation ? "walk-" : "")\(key).html"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try html.write(to: url, atomically: true, encoding: .utf8)
            status = "已导出离线报告。"
        } catch { self.error = error.fireWatchMessage }
    }

    func verify() async {
        verifying = true; status = nil; error = nil
        do {
            let result: VerifyAckDTO = try await model.api.requestCodable("/api/research/portfolio-backtests/\(run.id)/verify", method: "POST", body: .object([:]), account: model.activeAccountID)
            status = result.verified == true ? "复跑一致，行情快照与计算结果已核验。" : "复跑结果与保存的记录存在差异。"
        } catch { self.error = error.fireWatchMessage }
        verifying = false
    }
    func compare() {
        guard let definition = versions.first(where: { $0.selectionID == compareID }) else { return }
        Task {
            error = nil
            do {
                let result: CompareAckDTO = try await model.api.requestCodable("/api/research/portfolio-backtests/\(run.id)/compare-version", method: "POST",
                    body: .object(["definition": definition.reference, "baseline_variant": .text(arm)]), account: model.activeAccountID)
                status = "版本对比已保存为新回测记录：\(result.id ?? "已完成")。"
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

struct SensitivityView: View {
    @ObservedObject var model: AppModel
    let run: BacktestRunDTO
    @State private var holding = "1,3,5"
    @State private var position = "5,10"
    @State private var slippage = "5,10"
    @State private var study: SensitivityDTO?
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    var scenarioRows: [JSONValue] {
        study?.scenarios.map { row in
            var fields = row.stats ?? [:]
            fields["index"] = row.index?.int.map { .number(Double($0)) } ?? .null
            fields["change"] = .text(row.change?.objectValue?.isEmpty == true ? "原始参数" : row.change?.displayText ?? "—")
            fields["unavailable"] = .text(row.unavailable ?? "")
            return .object(fields)
        } ?? []
    }
    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "参数敏感性", subtitle: "相同冻结行情 · 重算信号、成本与净值")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible(), spacing: FWSpacing.lg), GridItem(.flexible())], spacing: FWSpacing.md) {
                    FWField("持有交易日（逗号分隔）") { fwInput("1,3,5", text: $holding).textFieldStyle(FWTextFieldStyle()) }
                    FWField("单笔仓位 %") { fwInput("5,10", text: $position).textFieldStyle(FWTextFieldStyle()) }
                    FWField("滑点 bp") { fwInput("5,10", text: $slippage).textFieldStyle(FWTextFieldStyle()) }
                }
                HStack(spacing: FWSpacing.sm) { Button("运行并保存检验") { Task { await start() } }.buttonStyle(.fwPrimary).disabled(busy)
                    Button("复跑当前检验") { Task { await verify() } }.buttonStyle(.fwSecondary).disabled(study?.id == nil || busy)
                    if busy { ProgressView().controlSize(.small) } }
                if let status { StatusMessage(text: status) }
                if let error { ErrorBanner(text: error) }
                if busy && study == nil { LoadingBlock(rows: 4) }
                if study != nil {
                    FWDataTable<FWTableJSONRow>(
                        columns: fwJSONTableColumns([
                            (key: "index", title: "情景", numeric: true, signed: false),
                            (key: "return_pct", title: "累计收益", numeric: true, signed: true),
                            (key: "drawdown_pct", title: "最大回撤", numeric: true, signed: true),
                            (key: "pnl", title: "净盈亏", numeric: true, signed: true),
                            (key: "change", title: "参数变化", numeric: false, signed: false),
                            (key: "unavailable", title: "说明", numeric: false, signed: false),
                        ]),
                        rows: fwJSONRows(scenarioRows),
                        emptyText: "暂无情景数据"
                    )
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
            study = try await model.api.requestCodable("/api/research/portfolio-backtests/\(run.id)/sensitivity", method: "POST", body: body, account: model.activeAccountID)
            status = "敏感性检验已保存。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func verify() async {
        guard let id = study?.id else { return }
        busy = true; error = nil
        do {
            let result: VerifyAckDTO = try await model.api.requestCodable("/api/research/portfolio-backtests/\(run.id)/sensitivity/\(id)/verify", method: "POST", body: .object([:]), account: model.activeAccountID)
            status = result.verified == true ? "检验复跑结果一致。" : "检验复跑结果与归档存在差异。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
}

struct RobustnessView: View {
    @ObservedObject var model: AppModel
    let run: BacktestRunDTO
    @State private var firstFactor = "hold_sessions"
    @State private var secondFactor = ""
    @State private var firstValues = "2,5,10"
    @State private var secondValues = ""
    @State private var training = "60"
    @State private var testing = "10"
    @State private var objective = "sharpe"
    @State private var minTrades = "5"
    @State private var tail = ""
    @State private var report: RobustnessDTO?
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
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "稳健性实验室", subtitle: "双因素网格 · 训练期选参 · 验证期评估")
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    FWField("参数一") {
                        HStack(spacing: FWSpacing.sm) {
                            FWDropdown(selection: $firstFactor, options: Array(factors.keys.sorted()).map { FWDropdownOption(value: $0, label: factors[$0] ?? $0) }, minWidth: 170)
                            fwInput("取值，如 2,5,10", text: $firstValues).textFieldStyle(FWTextFieldStyle())
                        }
                    }
                    FWField("参数二（可选）") {
                        HStack(spacing: FWSpacing.sm) {
                            FWDropdown(selection: $secondFactor, options: [FWDropdownOption(value: "", label: "无")] + Array(factors.keys.sorted()).map { FWDropdownOption(value: $0, label: factors[$0] ?? $0) }, minWidth: 170)
                            fwInput("取值，如 5,10", text: $secondValues).textFieldStyle(FWTextFieldStyle())
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 5), spacing: FWSpacing.md) {
                        FWField("训练窗") { fwInput("60", text: $training).textFieldStyle(FWTextFieldStyle()) }
                        FWField("验证窗") { fwInput("10", text: $testing).textFieldStyle(FWTextFieldStyle()) }
                        FWField("优化目标") {
                            FWDropdown(selection: $objective, options: Array(objectives.keys.sorted()).map { FWDropdownOption(value: $0, label: objectives[$0] ?? $0) }, minWidth: 110)
                        }
                        FWField("最少交易") { fwInput("5", text: $minTrades).textFieldStyle(FWTextFieldStyle()) }
                        FWField("截断尾期") { fwInput("可选", text: $tail).textFieldStyle(FWTextFieldStyle()) }
                    }
                }
                HStack { Button("运行稳健性实验") { Task { await start() } }.buttonStyle(.fwPrimary).disabled(busy)
                    if busy { ProgressView().controlSize(.small) } }
                if let status { StatusMessage(text: status) }
                if let error { ErrorBanner(text: error) }
                if busy && report == nil { LoadingBlock(rows: 5) }
                if let report { renderReport(report) }
            }
        }
    }

    func renderReport(_ report: RobustnessDTO) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            Text("最优组合：\(label(for: report.selected?.change)) · 训练期 \(dateRange(report.training)) · 验证期 \(dateRange(report.testing))")
                .fwText(.detail).foregroundStyle(FWColors.quiet)
            HStack {
                MetricView(label: "训练目标分", value: report.selected?.score?.double.map { String(format: "%g", $0) } ?? "—")
                MetricView(label: "验证收益", value: report.testStats?.returnPct?.double.map { String(format: "%.2f%%", $0) } ?? "—")
                MetricView(label: "验证回撤", value: report.testStats?.drawdownPct?.double.map { String(format: "%.2f%%", $0) } ?? "—")
                MetricView(label: "验证盈亏", value: report.testStats?.pnl?.double.map { String(format: "%.2f", $0) } ?? "—")
            }
            if let check = report.truncatedCheck {
                Text("截断最后 \(check.tailSessions?.int ?? 0) 日复跑：收益率 \(check.truncatedReturnPct?.double.map { String(format: "%.2f%%", $0) } ?? "—")，差异 \(check.returnDeltaPct?.double.map { String(format: "%.2f%%", $0) } ?? "—")")
                    .fwText(.detail).foregroundStyle(FWColors.quiet)
            }
            if !report.grid.isEmpty {
                Text("网格结果").fwText(.cardTitle)
                FWDataTable<FWTableJSONRow>(
                    columns: fwJSONTableColumns([
                        (key: "change", title: "参数组合", numeric: false, signed: false),
                        (key: "score", title: "目标分", numeric: true, signed: false),
                        (key: "pnl", title: "累计盈亏", numeric: true, signed: true),
                        (key: "return_pct", title: "收益率", numeric: true, signed: true),
                        (key: "drawdown_pct", title: "最大回撤", numeric: true, signed: true),
                        (key: "closed", title: "交易数", numeric: true, signed: false),
                    ]),
                    rows: fwJSONRows(gridRows(report.grid)),
                    emptyText: "暂无网格结果"
                )
                heatmap(report)
            }
        }
    }

    func gridRows(_ grid: [RobustnessGridRowDTO]) -> [JSONValue] {
        grid.map { row in
            var fields: [String: JSONValue] = [:]
            fields["change"] = .text(label(for: row.change))
            fields["score"] = row.score?.double.map { .number($0) } ?? .text("—")
            fields["closed"] = .number(Double(row.closed?.int ?? 0))
            for (key, value) in row.stats { fields[key] = value }
            return .object(fields)
        }
    }

    func heatmap(_ report: RobustnessDTO) -> some View {
        let keys = report.grid.first?.change?.keys.map { $0 } ?? []
        guard keys.count == 2, !report.grid.isEmpty else { return AnyView(EmptyView()) }
        let a = keys[0], b = keys[1]
        let aValues = Set(report.grid.compactMap { $0.change?[a] }).sorted()
        let bValues = Set(report.grid.compactMap { $0.change?[b] }).sorted()
        let max = report.grid.compactMap { $0.score?.double }.max() ?? 1
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.sm) {
            Text("\(factors[a] ?? a) × \(factors[b] ?? b) 热力图").fwText(.cardTitle)
            HStack(spacing: FWSpacing.xxs) {
                Text("").frame(width: 60, alignment: .trailing)
                ForEach(aValues, id: \.self) { value in Text(String(format: "%g", value)).fwText(.detail).frame(width: 48) }
            }
            ForEach(bValues, id: \.self) { bv in
                HStack(spacing: FWSpacing.xxs) {
                    Text(String(format: "%g", bv)).fwText(.detail).frame(width: 60, alignment: .trailing)
                    ForEach(aValues, id: \.self) { av in
                        let row = report.grid.first { $0.change?[a] == av && $0.change?[b] == bv }
                        let score = row?.score?.double ?? 0
                        let selected = row?.index?.int == report.selected?.index?.int
                        Text(String(format: "%.2f", score))
                            .fwText(.body)
                            .frame(width: 48, height: 28)
                            .background(heatmapColor(score: score, max: max, selected: selected))
                            .overlay { if selected { RoundedRectangle(cornerRadius: 4).strokeBorder(FWColors.accentText) } }
                            .cornerRadius(4)
                    }
                }
            }
        })
    }

    func heatmapColor(score: Double, max: Double, selected: Bool) -> Color {
        if selected { return FWColors.accentDim }
        let ratio = max > 0 ? score / max : 0
        return FWColors.chart.opacity(0.06 + Swift.min(1, Swift.max(0, ratio)) * 0.20)
    }

    func label(for change: [String: Double]?) -> String {
        guard let object = change, !object.isEmpty else { return "原参数" }
        return object.map { "\(factors[$0] ?? $0): \(String(format: "%g", $1))" }.joined(separator: " · ")
    }

    func dateRange(_ value: DateRangeDTO?) -> String {
        guard let object = value else { return "—" }
        return "\(object.start ?? "—") 至 \(object.end ?? "—") (\(object.sessions?.int ?? 0) 日)"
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
            report = try await model.api.requestCodable("/api/research/portfolio-backtests/\(run.id)/robustness", method: "POST", body: .object(body), account: model.activeAccountID)
            status = "稳健性实验完成。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
}


extension ForecastRowDTO {
    var portfolioFields: [String:JSONValue] {
        let cents = close?.double.flatMap { Int(exactly:$0.rounded()) }
        return ["time":.text(String(time.prefix(10))), "equity":cents.map { .number(Double($0)) } ?? .null]
    }
}

struct QuantToolsView: View {
    @ObservedObject var model: AppModel
    let run: BacktestRunDTO
    @State private var variant = "top"
    @State private var predLen = "5"
    @State private var kronos = KronosWeights.Model.small
    @State private var riskResult: RiskMetricsDTO?
    @State private var forecastResult: ForecastDTO?
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    let captions = ["all": "原规则 · 所有确认信号", "top": "集中度限制 · 同日只取第一", "walk": "滚动样本外"]

    var selectedVariant: BacktestVariantDTO? { run.variants.first { $0.id == variant } }

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "量化工具", subtitle: "风险分析 · Kronos 组合权益情景")
                FWSegmentedControl(
                    options: run.variants.map { item in
                        FWSegmentedOption(
                            value: item.id,
                            label: captions[item.id] ?? item.id
                        )
                    },
                    selection: $variant
                )
                .frame(maxWidth: 560, alignment: .leading)
                .disabled(busy)
                .onChange(of:variant) { _,_ in
                    forecastResult = nil; riskResult = nil; status = nil; error = nil
                }

                FWFlowLayout(spacing: FWSpacing.md) {
                    Button("运行风险分析") { Task { await analyzeRisk() } }
                        .buttonStyle(.fwPrimary)
                        .disabled(busy || selectedVariant == nil)
                    HStack(spacing: FWSpacing.sm) {
                        Text("预测步数").fwText(.label).foregroundStyle(FWColors.muted)
                        fwInput("5", text: $predLen).textFieldStyle(FWTextFieldStyle()).frame(width: 80)
                            .accessibilityLabel("预测步数")
                            .disabled(busy)
                            .onChange(of:predLen) { _,_ in forecastResult = nil; status = nil; error = nil }
                    }
                    FWDropdown(selection:$kronos,options:KronosWeights.Model.allCases.map {
                        FWDropdownOption(value:$0,label:"Kronos-"+$0.rawValue)
                    },minWidth:142)
                    .disabled(busy)
                    .onChange(of:kronos) { _,_ in forecastResult = nil; status = nil; error = nil }
                    Button("运行 Kronos 预测") { Task { await forecastKronos() } }
                        .buttonStyle(.fwSecondary)
                        .disabled(busy || selectedVariant == nil)
                    if busy { ProgressView().controlSize(.small).frame(height:32) }
                }

                if let status { StatusMessage(text: status) }
                if let error { ErrorBanner(text: error) }
                if busy && riskResult == nil && forecastResult == nil { LoadingBlock(rows: 4) }

                if let risk = riskResult {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "风险摘要", subtitle: risk.source ?? "quant-trading-math")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                            MetricView(label: "Sharpe", value: risk.sharpe?.double.map { String(format: "%.2f", $0) } ?? "—")
                            MetricView(label: "年化 Sharpe", value: risk.annualizedSharpe?.double.map { String(format: "%.2f", $0) } ?? "—")
                            MetricView(label: "年化波动率", value: risk.volatilityAnnualized?.double.map { String(format: "%.2f%%", $0) } ?? "—")
                            MetricView(label: "最大回撤", value: risk.maxDrawdown?.double.map { String(format: "%.2f%%", $0) } ?? "—")
                            MetricView(label: "95% VaR", value: risk.varPct?.double.map { String(format: "%.2f%%", $0) } ?? "—")
                            MetricView(label: "95% ES", value: risk.expectedShortfall?.double.map { String(format: "%.2f%%", $0) } ?? "—")
                            MetricView(label: "Kelly 比例", value: risk.kellyFraction?.double.map { String(format: "%.2f", $0) } ?? "—")
                            MetricView(label: "样本数", value: risk.sampleCount?.int.map(String.init) ?? "—")
                        }
                    }
                }

                if let forecast = forecastResult, !forecast.forecast.isEmpty {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "组合权益情景", subtitle: "根据回测每日收盘权益推算未来 \(forecast.forecast.count) 个交易日。")
                        FWDataTable<FWTableJSONRow>(
                            columns: fwJSONTableColumns([
                                (key: "time", title: "交易日", numeric: false, signed: false),
                                (key: "equity", title: "预计收盘权益（元）", numeric: true, signed: false),
                            ]),
                            rows: forecast.forecast.map { row in
                                FWTableJSONRow(id:row.id, fields:row.portfolioFields)
                            },
                            emptyText: "暂无预测数据"
                        )
                    }
                }
            }
        }
    }

    func dailyReturns() -> [Double]? {
        guard let daily = selectedVariant?.daily, daily.count > 1 else { return nil }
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
            riskResult = try await model.api.requestCodable("/api/research/quant/qtmath-risk", method: "POST", body: body)
            status = "风险分析完成。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }

    func forecastKronos() async {
        forecastResult = nil; status = nil
        guard let daily = selectedVariant?.daily, daily.count > 2 else {
            error = "组合权益序列过短，无法预测。"; return
        }
        guard let steps = Int(predLen), (1...30).contains(steps) else {
            error = "预测步数请输入 1 到 30 的整数。"; return
        }
        let bars: [JSONValue] = daily.map { row in
            guard let date = row["date"]?.stringValue,
                  let equity = row["equity"]?.doubleValue else { return .null }
            return .object(["time": .text(date + "T15:00:00+08:00"), "open": .number(equity),
                            "high": .number(equity), "low": .number(equity), "close": .number(equity), "volume": .number(0)])
        }
        busy = true; error = nil; status = nil
        do {
            let body = JSONValue.object(["bars":.array(bars),"pred_len":.number(Double(steps)),"calendar":.text("CN"),
                                         "model_id":.text(kronos.id),"tokenizer_id":.text("NeoQuasar/Kronos-"+kronos.tokenizer)])
            forecastResult = try await model.api.requestCodable("/api/research/quant/kronos-forecast", method: "POST", body: body)
            status = "Kronos 预测完成。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
}
