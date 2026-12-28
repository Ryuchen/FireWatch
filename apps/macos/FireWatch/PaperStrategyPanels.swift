import SwiftUI

/// Converts strongly typed DTO arrays into the JSONValue shape RecordTable expects.
func jsonRows<T: Encodable>(_ items: [T]) -> [JSONValue] {
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    return items.compactMap { item in
        guard let data = try? encoder.encode(item) else { return nil }
        return try? decoder.decode(JSONValue.self, from: data)
    }
}

struct PaperStrategyWorkspace: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var paperStore: PaperStore
    let changed: () async -> Void
    @State private var strategyID = ""
    @State private var planID = ""
    @State private var matching = "open"
    @State private var busy = false
    @State private var deployOpen = false
    @State private var deployRun = ""
    @State private var deployVariant = "top"
    @State private var reason = ""

    var strategy: PaperStrategyDTO? { paperStore.strategies.first { $0.id == strategyID } }
    var plan: PaperPlanDTO? { paperStore.plans.first { $0.id == planID } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                if let error = paperStore.error { ErrorBanner(text: error) { Task { await load() } } }
                if let status = paperStore.status { StatusMessage(text: status) }
                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        HStack { SectionHeader(title: "策略与计划"); Spacer(); Button("从回测接入") { Task { await prepareDeploy() } }.buttonStyle(.fwPrimary) }
                        if paperStore.strategies.isEmpty && !paperStore.loading { EmptyState(title: "尚未接入策略", detail: "选择一条已保存的回测记录，生成下一交易日模拟计划。") }
                        if !paperStore.strategies.isEmpty {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                FWField("已接入策略") {
                                    FWDropdown(
                                        selection: Binding(get: { strategyID }, set: { id in
                                            guard id != strategyID else { return }
                                            strategyID = id
                                            planID = ""
                                            paperStore.preview = nil
                                            Task { await loadPlans() }
                                        }),
                                        options: paperStore.strategies.map { row in
                                            FWDropdownOption(
                                                value: row.id,
                                                label: "\(row.definition?.name ?? row.label ?? "内置放量突破") · \(row.variant ?? "top")"
                                            )
                                        },
                                        fillWidth: true
                                    )
                                }
                                FWField("模拟计划") {
                                    FWDropdown(
                                        selection: $planID,
                                        options: paperStore.plans.map { row in
                                            FWDropdownOption(value: row.id, label: "\(row.signalDay) → \(row.executionDay)")
                                        },
                                        placeholder: "暂无模拟计划",
                                        fillWidth: true
                                    )
                                    .onChange(of: planID) { _, _ in paperStore.preview = nil }
                                }
                            }
                        }
                    }
                }
                if model.market != .CN {
                    FWSection { EmptyState(title: "策略执行目前面向 A 股", detail: "切换至 A 股市场后可生成和确认模拟计划。") }
                } else if !paperStore.strategies.isEmpty {
                    ControlPanel(controls: paperStore.controls, reason: $reason, busy: busy, action: control)
                    FWSection {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "开盘计划", subtitle: plan?.canExecute == true ? "可确认执行" : "等待执行窗口")
                            HStack(spacing: FWSpacing.sm) {
                                Button("生成下一交易日计划") { Task { await action("prepare") } }.buttonStyle(.fwSecondary).disabled(busy)
                                Text("撮合").fwText(.label).foregroundStyle(FWColors.muted)
                                FWDropdown(selection: $matching, options: [FWDropdownOption(value: "open", label: "开盘价"), FWDropdownOption(value: "book_ioc", label: "对手一档 IOC")], minWidth: 140)
                                Button("开盘预检") { Task { await action("preview") } }.buttonStyle(.fwSecondary).disabled(busy || plan == nil)
                                Button("确认模拟执行") { Task { await action("execute") } }.buttonStyle(.fwPrimary).disabled(busy || plan?.canExecute != true)
                            }
                            if busy { ProgressView().controlSize(.small) }
                            if let plan {
                                Text("信号日 \(plan.signalDay) · 执行日 \(plan.executionDay) · 资金基准 \(Money.format(plan.capital?.int ?? 0))")
                                    .fwText(.caption).foregroundStyle(FWColors.quiet)
                                FWDataTable<FWTableJSONRow>(
                                    columns: fwJSONTableColumns([
                                        (key: "symbol", title: "证券代码", numeric: false, signed: false),
                                        (key: "side", title: "方向", numeric: false, signed: false),
                                        (key: "rank", title: "排名", numeric: true, signed: false),
                                        (key: "reference", title: "参考昨收", numeric: true, signed: false),
                                        (key: "reason", title: "信号依据", numeric: false, signed: false),
                                        (key: "state", title: "状态", numeric: false, signed: false),
                                    ]),
                                    rows: fwJSONRows(jsonRows(plan.outcome ?? plan.orders)),
                                    emptyText: "暂无计划明细"
                                )
                                ForEach(plan.orders) { order in
                                    if let key = order.orderID {
                                        HStack {
                                            Text("\(order.symbol) · \(order.side == "buy" ? "买入" : "卖出") · \(key.prefix(8))").fwText(.detail)
                                            Spacer()
                                            DecisionLinkButton(kind: .order, target: plan.id + "/" + key, symbols: [order.symbol], side: order.side)
                                        }
                                    }
                                }
                                if !plan.skipped.isEmpty { DisclosureGroup("计划筛除记录（\(plan.skipped.count)）") { FWDataTable<FWTableJSONRow>(
                                    columns: fwJSONTableColumns([
                                        (key: "symbol", title: "代码", numeric: false, signed: false),
                                        (key: "reason", title: "原因", numeric: false, signed: false),
                                    ]),
                                    rows: fwJSONRows(jsonRows(plan.skipped)),
                                    emptyText: "无筛除记录"
                                ) } }
                            } else { Text("尚无模拟计划，请先生成。").foregroundStyle(FWColors.quiet) }
                        }
                    }
                    if let preview = paperStore.preview {
                        let table = previewTable(preview)
                        FWSection { VStack(alignment: .leading, spacing: FWSpacing.lg) { SectionHeader(title: "预检结果", subtitle: "执行时将重新核对行情与账户余额")
                            Text(previewCaption(preview)).fwText(.detail).foregroundStyle(FWColors.quiet)
                            HStack { MetricView(label: "预检前现金", value: Money.format(preview.cashBefore?.int ?? 0)); MetricView(label: "预检后现金", value: Money.format(preview.cashAfter?.int ?? 0)) }
                            FWDataTable<FWTableJSONRow>(
                                columns: fwJSONTableColumns(table.columns.map { col in
                                    let numericKeys: Set<String> = ["quantity", "price", "amount", "fee", "approved_quantity"]
                                    return (key: col.key, title: col.title, numeric: numericKeys.contains(col.key), signed: false)
                                }),
                                rows: fwJSONRows(table.rows),
                                emptyText: "暂无预检明细"
                            )
                            let riskyOrders = preview.orders.filter { $0.risk != nil }
                            if !riskyOrders.isEmpty {
                                Text("订单风控详情").fwText(.cardTitle)
                                ForEach(riskyOrders) { order in
                                    if let risk = order.risk {
                                        FWSection {
                                            OrderRiskView(risk: risk)
                                        }
                                    }
                                }
                            }
                        } }
                    }
                    if let performance = paperStore.performance { StrategyPerformanceView(report: performance) }
                }
                if paperStore.loading && paperStore.strategies.isEmpty { FWSection { LoadingBlock(rows: 4) } }
            }
        }.task(id: model.activeAccountID) { await load() }.sheet(isPresented: $deployOpen) { deploySheet }
    }

    var deploySheet: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: "从回测接入模拟盘", subtitle: "选择一条已保存的回测记录生成模拟策略")
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                FWField("回测记录") {
                    FWDropdown(
                        selection: $deployRun,
                        options: paperStore.deployOptions.map { run in
                            FWDropdownOption(value: run.id, label: "\(run.label ?? "A 股样本") · \(run.start ?? "") 至 \(run.end ?? "")")
                        },
                        fillWidth: true
                    )
                }
                FWField("执行版本") {
                    FWSegmentedControl(
                        options: [FWSegmentedOption(value: "all", label: "所有确认信号"), FWSegmentedOption(value: "top", label: "同日第一名 / 集中度限制")],
                        selection: $deployVariant
                    )
                }
            }
            if let error = paperStore.error { ErrorBanner(text: error) }
            HStack { Spacer(); Button("取消") { deployOpen = false }.buttonStyle(.fwSecondary); Button("接入") { Task { await deploy() } }.buttonStyle(.fwPrimary).disabled(deployRun.isEmpty || busy) }
        }.fwDialog()
    }

    func load() async {
        let target = model.strategyTarget
        model.strategyTarget = nil
        await paperStore.loadStrategies(account: model.activeAccountID)
        guard !Task.isCancelled, paperStore.error == nil else { return }
        if let target {
            paperStore.preview = nil
            guard paperStore.strategies.contains(where: { $0.id == target.strategy }) else {
                paperStore.error = "找不到对应模拟策略，请核对账户和策略记录。"
                return
            }
            strategyID = target.strategy
            planID = target.plan ?? ""
        } else if !paperStore.strategies.contains(where: { $0.id == strategyID }) {
            strategyID = paperStore.strategies.first?.id ?? ""
        }
        await loadPlans(expected:target?.plan)
    }
    func loadPlans(expected: String? = nil) async {
        guard !strategyID.isEmpty else { paperStore.plans = []; paperStore.performance = nil; return }
        let id = strategyID
        await paperStore.loadPlans(strategyID: id, account: model.activeAccountID)
        guard !Task.isCancelled, strategyID == id else { return }
        if let expected, !paperStore.plans.contains(where: { $0.id == expected }) {
            planID = ""
            if paperStore.error == nil { paperStore.error = "对应模拟计划不可用，请从计划列表核对历史记录。" }
            return
        }
        planID = paperStore.plans.contains { $0.id == planID } ? planID : paperStore.plans.first?.id ?? ""
        await paperStore.loadPerformance(strategyID: strategyID, account: model.activeAccountID)
    }
    func prepareDeploy() async {
        await paperStore.loadDeployOptions(account: model.activeAccountID)
        deployRun = paperStore.deployOptions.first?.id ?? ""; deployOpen = true
    }
    func deploy() async {
        busy = true
        await paperStore.deploy(runID: deployRun, variant: deployVariant, account: model.activeAccountID)
        if paperStore.error == nil { deployOpen = false; strategyID = paperStore.strategies.first?.id ?? ""; await loadPlans() }
        busy = false
    }
    func action(_ name: String) async {
        guard !busy, !strategyID.isEmpty, name == "prepare" || plan != nil else { return }
        busy = true
        await paperStore.planAction(planID: plan?.id ?? "", strategyID: strategyID, action: name,
            revision: plan?.revision?.int ?? 0, matching: matching == "book_ioc", account: model.activeAccountID)
        if name == "prepare", paperStore.error == nil { planID = paperStore.plans.first?.id ?? "" }
        if name == "execute", paperStore.error == nil { await changed() }
        busy = false
    }
    func control(_ name: String) async {
        guard !busy else { return }
        busy = true
        await paperStore.updateControls(action: name, reason: reason, account: model.activeAccountID)
        if paperStore.error == nil {
            reason = ""
            if !strategyID.isEmpty { await paperStore.loadPlans(strategyID: strategyID, account: model.activeAccountID) }
        }
        busy = false
    }

    func previewCaption(_ preview: PlanPreviewDTO) -> String {
        let ready = preview.orders.filter { $0.state == "ready" }.count
        let partial = preview.orders.filter { $0.state == "partial_ready" }.count
        let unfilled = preview.orders.filter { $0.state == "unfilled" }.count
        let blocked = preview.orders.filter { $0.state == "blocked" }.count
        var parts = ["\(preview.asOf ?? "—") 上海时间", "可成交 \(ready) 笔"]
        if partial > 0 { parts.append("可部分成交 \(partial) 笔") }
        if unfilled > 0 { parts.append("即时撤回 \(unfilled) 笔") }
        parts.append("拦截 \(blocked) 笔")
        return parts.joined(separator: " · ")
    }

    func previewTable(_ preview: PlanPreviewDTO) -> (columns: [RecordColumn], rows: [JSONValue]) {
        let audited = preview.orders.contains { $0.risk != nil }
        let book = preview.matching == "book_ioc"
        var columns: [RecordColumn] = [RecordColumn(key: "symbol", title: "证券代码"), RecordColumn(key: "state", title: "预检结果"),
            RecordColumn(key: "quantity", title: "预计股数"), RecordColumn(key: "price", title: "预计价格"),
            RecordColumn(key: "amount", title: "成交金额"), RecordColumn(key: "fee", title: "预计费用")]
        if audited { columns.append(RecordColumn(key: "approved_quantity", title: "风控核准", width: 80)) }
        if book { columns.append(RecordColumn(key: "book_text", title: "盘口与余量")) }
        let rows: [JSONValue] = preview.orders.map { order in
            var copy: [String: JSONValue] = [:]
            copy["symbol"] = .text(order.symbol)
            copy["state"] = .text(order.blockedReason ?? order.remainderReason ?? order.state ?? "—")
            copy["quantity"] = order.quantity?.int.map { .number(Double($0)) }
            copy["price"] = order.price?.double.map(JSONValue.number)
            copy["amount"] = order.amount?.int.map { .number(Double($0)) }
            copy["fee"] = order.fee?.int.map { .number(Double($0)) }
            if let risk = order.risk, let approved = risk.approvedQuantity {
                copy["approved_quantity"] = .number(Double(approved.int ?? 0))
            }
            if book, let bookInfo = order.book {
                let side = bookInfo.side == "bid" ? "买一" : "卖一"
                let price = bookInfo.price?.double.map { String(format: "%.2f", $0) } ?? "—"
                copy["book_text"] = .text("委托 \(order.requestedQuantity?.int ?? 0) 股 · 余 \(order.remainingQuantity?.int ?? 0) 股 · \(side) \(price)")
            }
            return .object(copy)
        }
        return (columns, rows)
    }
}

struct ControlPanel: View {
    let controls: PaperControlsDTO?
    @Binding var reason: String
    let busy: Bool
    let action: (String) async -> Void
    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "账户级风控", subtitle: controls?.pausedBy == nil ? "策略可运行" : "当前已暂停")
                Text(scopeCaption).fwText(.detail).foregroundStyle(FWColors.quiet)
                HStack(spacing: FWSpacing.sm) { fwInput("操作原因（会记录到风控事件）", text: $reason).textFieldStyle(FWTextFieldStyle())
                    Button(controls?.pausedBy == nil ? "暂停策略" : "恢复策略") { Task { await action(controls?.pausedBy == nil ? "pause" : "resume") } }.buttonStyle(.fwSecondary).disabled(busy)
                    Button("撤销待执行计划") { Task { await action("cancel_pending") } }.buttonStyle(.fwSecondary).disabled(busy) }
                if let events = controls?.events, !events.isEmpty {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        Text("风控事件历史").fwText(.cardTitle)
                        VStack(alignment: .leading, spacing: FWSpacing.xs) {
                            ForEach(events) { event in
                                HStack(alignment: .top, spacing: FWSpacing.md) {
                                    Badge(text: eventLabel(event.action), tone: eventTone(event.action))
                                    VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                                        Text("\(event.at) · 操作 #\(event.seq?.int ?? 0)\(event.orders != nil ? " · 撤回 \(event.orders?.int ?? 0) 笔委托" : "")")
                                            .fwText(.caption).foregroundStyle(FWColors.quiet)
                                        if let reasonText = event.reason, !reasonText.isEmpty {
                                            Text(reasonText).fwText(.detail)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    var scopeCaption: String {
        let plans = controls?.plans?.int ?? 0
        let orders = controls?.orders?.int ?? 0
        return "A 股模拟策略 · \(plans) 个待执行计划 · \(orders) 笔委托"
    }

    func eventLabel(_ value: String) -> String {
        switch value {
        case "pause": return "暂停开仓"
        case "resume": return "恢复开仓"
        case "cancel_pending": return "批量撤单"
        default: return value
        }
    }

    func eventTone(_ value: String) -> Color {
        switch value {
        case "pause": return FWColors.warningText
        case "resume": return FWColors.connected
        case "cancel_pending": return FWColors.upText
        default: return FWColors.quiet
        }
    }
}

struct StrategyPerformanceView: View {
    let report: StrategyPerformanceDTO
    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "策略收盘绩效", subtitle: "按可核对的收盘价计算")
                Text(countsCaption).fwText(.detail).foregroundStyle(FWColors.quiet)
                if report.counts.awaitingClose > 0 {
                    Text("本交易日已成交 \(report.counts.awaitingClose) 笔，收盘后计入绩效。").fwText(.detail).foregroundStyle(FWColors.quiet)
                }
                let summary = report.summary
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: FWSpacing.md)], spacing: FWSpacing.lg) {
                    MetricView(label: "累计净盈亏", value: Money.format(summary.pnl?.int ?? 0))
                    MetricView(label: "已实现", value: Money.format(summary.realized?.int ?? 0))
                    MetricView(label: "浮动盈亏", value: Money.format(summary.unrealized?.int ?? 0))
                    MetricView(label: "最大回撤额", value: Money.format(summary.drawdown?.int ?? 0))
                }
                Text(coverageCaption).fwText(.detail).foregroundStyle(FWColors.quiet)
                if summary.intervened ?? 0 > 0 {
                    Text("\(summary.intervened ?? 0) 次持仓出现账户其他成交，介入后累计盈亏和全期回撤待核对。").fwText(.detail).foregroundStyle(FWColors.warningText)
                }
                if let peak = summary.peakDay, let trough = summary.troughDay, (summary.drawdown?.int ?? 0) > 0 {
                    Text("最大收盘回撤区间 · \(peak) 至 \(trough)").fwText(.detail).foregroundStyle(FWColors.quiet)
                }
                if !report.missingCalendarYears.isEmpty {
                    Text("交易日历待核对 · " + report.missingCalendarYears.map(String.init).joined(separator: "、")).fwText(.detail).foregroundStyle(FWColors.warningText)
                }
                if !report.issues.isEmpty {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        Text("待核对记录（\(report.issues.count)）").fwText(.cardTitle)
                        FWDataTable<FWTableJSONRow>(
                            columns: fwJSONTableColumns([
                                (key: "day", title: "交易日", numeric: false, signed: false),
                                (key: "symbol", title: "证券代码", numeric: false, signed: false),
                                (key: "reason", title: "原因", numeric: false, signed: false),
                                (key: "plan", title: "计划", numeric: false, signed: false),
                            ]),
                            rows: fwJSONRows(jsonRows(report.issues)),
                            emptyText: "无待核对记录"
                        )
                    }
                }
                if !report.rounds.isEmpty {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        Text("持仓与平仓明细（\(report.rounds.count)）").fwText(.cardTitle)
                        FWDataTable<FWTableJSONRow>(
                            columns: fwJSONTableColumns([
                                (key: "symbol", title: "证券代码", numeric: false, signed: false),
                                (key: "opened", title: "买入日", numeric: false, signed: false),
                                (key: "state", title: "状态", numeric: false, signed: false),
                                (key: "quantity", title: "股数", numeric: true, signed: false),
                                (key: "cost", title: "含费成本", numeric: true, signed: false),
                                (key: "market_value", title: "市值／卖出净额", numeric: true, signed: false),
                                (key: "profit", title: "净盈亏", numeric: true, signed: true),
                            ]),
                            rows: fwJSONRows(jsonRows(report.rounds)),
                            emptyText: "暂无持仓与平仓明细"
                        )
                    }
                }
                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                    Text("每日收盘盈亏").fwText(.cardTitle)
                    FWDataTable<FWTableJSONRow>(
                        columns: fwJSONTableColumns([
                            (key: "date", title: "交易日", numeric: false, signed: false),
                            (key: "realized", title: "已实现", numeric: true, signed: false),
                            (key: "unrealized", title: "浮动盈亏", numeric: true, signed: true),
                            (key: "pnl", title: "累计净盈亏", numeric: true, signed: true),
                        ]),
                        rows: fwJSONRows(jsonRows(report.daily.reversed())),
                        emptyText: "暂无每日盈亏数据"
                    )
                }
            }
        }
    }

    var countsCaption: String {
        let counts = report.counts
        var parts = ["截至 \(report.asOf ?? "—") 收盘", "成交 \(counts.filled) 笔", "拦截 \(counts.blocked) 笔", "撤单 \(counts.cancelled) 笔", "到期未确认 \(counts.unconfirmed) 笔", "成交费用 \(Money.format(counts.fees?.int ?? 0))"]
        if let partial = counts.partial, partial > 0 { parts.append("部分成交 \(partial) 笔") }
        if let unfilled = counts.unfilled, unfilled > 0 { parts.append("即时未成交 \(unfilled) 笔") }
        return parts.joined(separator: " · ")
    }

    var coverageCaption: String {
        let summary = report.summary
        let open = summary.open ?? 0
        let marked = summary.marked ?? 0
        let closed = summary.closed ?? 0
        let complete = summary.completeDays ?? 0
        let total = report.daily.count
        let coverage = open > 0 ? "持仓收盘估值 \(marked)/\(open) 只" : "当前无策略持仓"
        return "已平仓 \(closed) 次 · \(coverage) · 可核对盈亏 \(complete)/\(total) 个交易日"
    }
}

struct OrderRiskView: View {
    let risk: OrderRiskDTO
    var status: String {
        if !(risk.missingMarks ?? []).isEmpty { return "持仓待估值" }
        guard let approved = risk.approvedQuantity?.int else { return "未获额度" }
        guard let requested = risk.requestedQuantity?.int else { return "—" }
        if approved < requested { return "已缩量" }
        return "通过"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            HStack {
                Label(status, systemImage: status == "通过" ? "checkmark.shield" : "exclamationmark.shield")
                    .fwText(.cardTitle)
                    .foregroundStyle(statusColor)
                Spacer()
                Text("预算 \(risk.requestedQuantity?.int ?? 0) 股 · 核准 \(risk.approvedQuantity?.int ?? 0) 股")
                    .fwText(.detail).foregroundStyle(FWColors.quiet)
            }
            HStack(spacing: FWSpacing.lg) {
                MetricView(label: "预检前现金", value: Money.format(risk.cashBefore?.int ?? 0))
                MetricView(label: "本单预算", value: Money.format(risk.budget?.int ?? 0))
                if let before = risk.navBefore, let after = risk.navAfter {
                    MetricView(label: "NAV", value: "\(Money.format(before.int ?? 0)) → \(Money.format(after.int ?? 0))")
                }
            }
            if let matched = risk.matchedQuantity?.int, matched > 0 {
                Text("撮合 \(matched) 股 · 金额 \(Money.format(risk.matchedAmount?.int ?? 0)) · 费用 \(Money.format(risk.matchedFee?.int ?? 0)) · 开盘估值 \(Money.format(risk.matchedOpenValue?.int ?? 0))")
                    .fwText(.detail).foregroundStyle(FWColors.quiet)
            }
            if !risk.limits.isEmpty {
                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                    Text("敞口限额").fwText(.label).foregroundStyle(FWColors.muted)
                    ForEach(Array(risk.limits.enumerated()), id: \.offset) { _, limit in
                        HStack {
                            Text(limitName(limit)).fwText(.body)
                            Text("\(limit.pct?.double ?? 0)%").fwText(.detail).foregroundStyle(FWColors.quiet)
                            Spacer()
                            Text("\(Money.format(limit.before?.int ?? 0)) → \(Money.format(limit.after?.int ?? 0)) / 上限 \(Money.format(limit.ceiling?.int ?? 0))")
                                .fwText(.detail).monospacedDigit()
                            if limit.binding == true {
                                Badge(text: "原委托超限", tone: FWColors.warningText)
                            }
                        }
                    }
                }
            }
            if let missing = risk.missingMarks, !missing.isEmpty {
                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                    Text("持仓开盘估值待核对").fwText(.detail).foregroundStyle(FWColors.quiet)
                    ForEach(Array(missing.enumerated()), id: \.offset) { _, item in
                        Text("\(item.symbol) · \(item.reason ?? "—")")
                            .fwText(.detail).foregroundStyle(FWColors.quiet)
                    }
                }
            }
            if !risk.holdings.isEmpty {
                DisclosureGroup("开盘持仓估值（\(risk.holdings.count)）") {
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        ForEach(Array(risk.holdings.enumerated()), id: \.offset) { _, stock in
                            Text("\(displayTicker(stock.symbol)) · \(stock.quantity?.int ?? 0) 股 · \(Money.format(stock.value?.int ?? 0))\(holdingGroups(stock))")
                                .fwText(.detail).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    func limitName(_ limit: RiskLimitDTO) -> String {
        let name = limit.name ?? "—"
        guard limit.key == "stock_exposure_pct" else { return name }
        return displayTicker(name)
    }

    func holdingGroups(_ stock: RiskHoldingDTO) -> String {
        guard let groups = stock.groups, !groups.isEmpty else { return "" }
        return " · " + groups.joined(separator: " · ")
    }

    var statusColor: Color {
        switch status {
        case "通过": FWColors.connected
        case "已缩量", "持仓待估值": FWColors.warningText
        default: FWColors.upText
        }
    }
}

private func displayTicker(_ symbol: String) -> String {
    symbol.replacingOccurrences(of: "sh", with: "").replacingOccurrences(of: "sz", with: "").replacingOccurrences(of: "bj", with: "")
}
