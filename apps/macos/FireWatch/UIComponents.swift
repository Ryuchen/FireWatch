import SwiftUI

struct RecordColumn: Identifiable {
    let key: String
    let title: String
    var width: CGFloat? = nil
    var id: String { key }
}

enum RecordText {
    static let labels: [String: String] = [
        "id": "标识", "name": "名称", "title": "标题", "label": "名称", "kind": "类型",
        "symbol": "证券代码", "currency": "币种", "date": "日期", "created": "创建时间",
        "created_at": "创建时间", "generated_at": "生成时间", "session_day": "交易日",
        "published": "发布日期", "institution": "机构", "source": "来源", "url": "原文链接",
        "side": "方向", "quantity": "数量（股）", "price": "价格", "amount": "成交金额",
        "fee": "费用", "fees": "费用", "cash": "可用资金", "balance": "余额", "basis": "含费成本",
        "realized": "已实现盈亏", "unrealized": "浮动盈亏", "profit": "净盈亏", "delta": "资金变动",
        "net_contributions": "净入金", "value": "市值", "equity": "资产", "total_return": "总盈亏",
        "filled_at": "成交时间", "note": "交易笔记", "state": "状态", "status": "状态",
        "reason": "原因", "revision": "版本", "positions": "持仓数", "return_pct": "区间收益",
        "total_return_pct": "累计收益", "annualized_return_pct": "年化收益", "benchmark_pct": "基准收益",
        "excess_return_pct": "超额收益", "max_drawdown_pct": "最大回撤", "drawdown_pct": "回撤",
        "sharpe_ratio": "夏普比率", "sortino_ratio": "索提诺比率", "calmar_ratio": "卡玛比率",
        "volatility_pct": "年化波动", "win_rate_pct": "胜率", "profit_factor": "盈亏比",
        "turnover_pct": "换手率", "trades": "交易笔数", "start": "开始日期", "end": "结束日期",
        "capital": "期初资金", "enabled": "已启用", "description": "说明", "instructions": "使用说明",
        "text": "内容", "summary": "摘要", "risk": "风险", "check": "待验证", "evidence": "证据",
        "reference": "参考价", "rank": "排名", "signal_day": "信号日", "execution_day": "执行日",
        "can_execute": "可执行", "expired": "已过期", "matching": "撮合方式", "request_id": "请求标识",
        "verified": "复跑一致", "input_hash": "输入快照 SHA-256", "initial": "期初资金",
        "buy_bps": "买入费率（基点）", "sell_bps": "卖出费率（基点）", "minimum": "最低费用（分）",
        "slippage_bps": "滑点（基点）", "position_pct": "单笔预算（%）", "reserve_pct": "预留现金（%）",
        "hold_sessions": "持有交易日", "open_protection_pct": "开盘保护（%）",
    ]

    static let moneyKeys: Set<String> = ["cash", "balance", "basis", "realized", "unrealized", "profit", "delta",
        "net_contributions", "value", "equity", "total_return", "amount", "fee", "fees", "capital", "initial",
        "cost", "proceeds", "pnl", "drawdown", "daily_move", "expectancy_cents", "average_win_cents", "average_loss_cents"]
    static let percentKeys: Set<String> = ["return_pct", "total_return_pct", "annualized_return_pct", "benchmark_pct",
        "excess_return_pct", "max_drawdown_pct", "drawdown_pct", "volatility_pct", "win_rate_pct", "turnover_pct",
        "annualized_volatility_pct", "depth_pct", "exposure_pct", "benchmark_return_pct", "positive_day_pct",
        "average_exposure_pct", "one_sided_turnover_pct", "benchmark_total_return_pct", "alpha_annualized_pct",
        "tracking_error_pct", "var_95_pct", "cvar_95_pct", "ratio", "change_pct"]

    static func label(_ key: String) -> String { labels[key] ?? key.replacingOccurrences(of: "_", with: " ") }

    static func value(_ value: JSONValue?, key: String = "", currency: String? = nil) -> String {
        guard let value else { return "—" }
        if moneyKeys.contains(key), let cents = value.intValue { return Money.format(cents, currency: currency ?? "CNY") }
        if percentKeys.contains(key), let number = value.doubleValue { return String(format: "%.2f%%", number) }
        if key == "side" { return value.stringValue == "buy" ? "买入" : "卖出" }
        if key == "kind", let text = value.stringValue {
            return ["pre": "盘前计划", "post": "盘后复盘", "manual": "手动", "scheduled": "定时", "deposit": "转入", "withdraw": "转出"][text] ?? text
        }
        if key == "verified", let verified = value.boolValue { return verified ? "是，结果一致" : "否，结果存在差异" }
        return value.displayText
    }
}

struct LoadingBlock: View {
    var rows = 4
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            ForEach(0..<rows, id: \.self) { index in
                RoundedRectangle(cornerRadius: FWRadius.control)
                    .fill(.quaternary.opacity(0.7))
                    .frame(height: index == 0 ? 32 : 52)
                    .frame(maxWidth: index == 0 ? 280 : .infinity)
            }
        }
        .accessibilityLabel("正在加载")
    }
}

struct RecordTable: View {
    let columns: [RecordColumn]
    let rows: [JSONValue]
    var limit = 30
    var currency: String? = nil
    var onSelect: ((JSONValue) -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: FWSpacing.md) {
                ForEach(columns) { column in
                    Text(column.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: column.width, alignment: .leading)
                        .frame(maxWidth: column.width == nil ? .infinity : nil, alignment: .leading)
                }
            }
            .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
            Divider()
            if rows.isEmpty {
                Text("暂无记录").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(FWSpacing.xxl)
            } else {
                ForEach(Array(rows.prefix(limit).enumerated()), id: \.offset) { _, row in
                    Button { onSelect?(row) } label: {
                        HStack(spacing: FWSpacing.md) {
                            ForEach(columns) { column in
                                Text(RecordText.value(row[column.key], key: column.key, currency: row["currency"]?.stringValue ?? currency))
                                    .font(.callout).monospacedDigit().lineLimit(2)
                                    .frame(width: column.width, alignment: .leading)
                                    .frame(maxWidth: column.width == nil ? .infinity : nil, alignment: .leading)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
                    .background(onSelect == nil ? Color.clear : Color.accentColor.opacity(0.025))
                    Divider().opacity(0.5)
                }
            }
        }
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: FWRadius.control))
        .accessibilityElement(children: .contain)
    }
}

struct RecordInspector: View {
    let value: JSONValue?
    var excluded: Set<String> = []
    var body: some View {
        if let object = value?.objectValue {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                ForEach(object.keys.filter { !excluded.contains($0) }.sorted(), id: \.self) { key in
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        Text(RecordText.label(key)).font(.caption).foregroundStyle(.secondary)
                        Text(RecordText.value(object[key], key: key, currency: object["currency"]?.stringValue))
                            .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if key != object.keys.sorted().last { Divider().opacity(0.5) }
                }
            }
        } else {
            Text("选择一条记录查看明细").foregroundStyle(.secondary)
        }
    }
}

struct StatusMessage: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.callout).foregroundStyle(.green).fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    func busy(_ value: Bool) -> some View {
        disabled(value).overlay { if value { ProgressView().controlSize(.small) } }
    }
}

struct GlassTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<_Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(FWTypography.body)
            .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.sm)
            .frame(minHeight: FWLayout.controlHeight)
            .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.lighterBorder, lineWidth: 1))
            .foregroundStyle(FWColors.ink)
    }
}

struct Badge: View {
    let text: String
    var tone: Color? = nil

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, FWSpacing.sm)
            .padding(.vertical, 3)
            .background((tone ?? FWColors.accent).opacity(0.1), in: RoundedRectangle(cornerRadius: FWRadius.pill))
            .foregroundStyle(tone ?? FWColors.accent)
    }
}
