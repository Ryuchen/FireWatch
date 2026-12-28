import SwiftUI
import UniformTypeIdentifiers

struct StatementView: View {
    @EnvironmentObject private var decisions: DecisionStore
    @State private var selected: String?
    @State private var unmatched = false
    @State private var editTime = false
    let account: String
    let label: String
    let api: APIClient
    @State private var busy = false
    @State private var choosing = false
    @State private var pending: StatementFile?
    @State private var snapshot: JSONValue?
    @State private var history = [JSONValue]()
    @State private var merged: JSONValue?
    @State private var transfer = "0"
    @State private var schedule = false
    @State private var error: String?
    @State private var message: String?
    @State private var conflicts = [JSONValue]()

    private var path: String { "/api/ledger/" + account }
    private var audit: String { "/api/eod-audit/" + account + "/audit" }

    var body: some View {
        FWSection {
            VStack(alignment:.leading,spacing:FWSpacing.lg) {
                SectionHeader(title:"券商台账",subtitle:"\(label) · 仅记录对账单，不下单，不改模拟余额")
                if let error { Text(error).fwText(.body).foregroundStyle(FWColors.upText).textSelection(.enabled) }
                if let message { StatusMessage(text:message) }
                HStack {
                    Button("选择对账单") { choosing = true }.buttonStyle(.fwSecondary)
                    Button("盘后核对") { Task { await perform(.audit) } }.buttonStyle(.fwSecondary)
                    Button("刷新") { Task { await perform(.refresh) } }.buttonStyle(.fwSecondary)
                    if busy { ProgressView().controlSize(.small) }
                }
                if let pending {
                    Text("将按文件顺序导入 \(pending.records.count) 条流水到 \(label)。冲突行单独列出，其余记录写入台账。").fwText(.body)
                    HStack {
                        Button("取消") { self.pending = nil }.buttonStyle(.fwSecondary)
                        Button("确认导入") { Task { await perform(.apply(pending)) } }.buttonStyle(.fwPrimary)
                    }
                } else {
                    Text("支持 UTF-8 CSV 或 JSON，最多 24,000 字节。每条流水需要唯一的 request_id。").fwText(.detail)
                }
                if !conflicts.isEmpty {
                    ForEach(Array(conflicts.enumerated()),id:\.offset) { _,row in
                        Text("\(row["request_id"]?.stringValue ?? "缺少流水号") · \(row["reason"]?.stringValue ?? "冲突")")
                            .fwText(.body).foregroundStyle(FWColors.warningText).textSelection(.enabled)
                    }
                }
                if let snapshot {
                    statements(snapshot)
                    DisclosureGroup("过户费与佣金") {
                        VStack(alignment:.leading,spacing:FWSpacing.md) {
                            FWField("每笔过户费（元）") {
                                fwInput("0.00",text:$transfer).textFieldStyle(FWTextFieldStyle()).frame(maxWidth:200)
                            }
                            Toggle("人民币买入费率为零时按分档规则计佣",isOn:$schedule)
                            Button("保存台账费率") { Task { await perform(.saveFees) } }.buttonStyle(.fwSecondary)
                        }.padding(.top,8)
                    }
                }
                if !history.isEmpty {
                    DisclosureGroup("盘后核对记录（\(history.count)）") {
                        ForEach(Array(history.enumerated()),id:\.offset) { _,row in
                            DisclosureGroup(row["generated_at"]?.stringValue ?? "—") {
                                auditDetail(row)
                            }
                        }
                    }
                }
            }
            .disabled(busy)
            .task { await perform(.refresh); await decisions.load() }
            .fileImporter(isPresented:$choosing,allowedContentTypes:[.commaSeparatedText,.json]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom:url)
                    defer { try? file.close() }
                    pending = try StatementFile(file.read(upToCount:24001) ?? Data(),csv:url.pathExtension.lowercased()=="csv")
                    error = nil
                    conflicts = []
                    message = nil
                } catch {
                    pending = nil
                    self.error = error.fireWatchMessage
                }
            }
        }
    }

    @ViewBuilder private func statements(_ snapshot:JSONValue) -> some View {
        let totals = snapshot["totals"]?.objectValue ?? [:]
        if totals.isEmpty { Text("当前账户暂无流水。").fwText(.detail) }
        ForEach(totals.keys.sorted(),id:\.self) { currency in
            let row = totals[currency]
            HStack {
                Text(currency).fwText(.cardTitle)
                Spacer()
                Button("同币种跨账户汇总") { Task { await perform(.merge(currency)) } }.buttonStyle(.fwSecondary)
            }
            let fields = [("cash","现金"),("fees","费用"),("realized","已实现盈亏"),("unrealized_pnl","浮动盈亏")]
            LazyVGrid(columns:[GridItem(.adaptive(minimum:145))],alignment:.leading) {
                ForEach(fields,id:\.0) { key,title in
                    MetricView(label:title,value:row?[key]?.intValue.map { Money.format($0,currency:currency) } ?? "—")
                }
            }
            if let merged, merged["currency"] == .text(currency) {
                Text("合计现金 \(Money.format(merged["total_cash"]?.intValue ?? 0,currency:currency)) · 往返费率 \(merged["round_trip_bps"]?.doubleValue?.formatted() ?? "—") 基点")
                    .fwText(.body).textSelection(.enabled)
            }
        }
        if let positions = snapshot["positions"]?.objectValue, !positions.isEmpty {
            FWDataTable(columns:fwJSONTableColumns([("symbol","代码",false,false),("currency","币种",false,false),
                                                    ("quantity","数量",true,false),("basis","含费成本",true,false)]),
                        rows:fwJSONRows(positions.keys.sorted().compactMap { positions[$0] }),emptyText:"暂无持仓")
        }
        let fills = snapshot["fills"]?.arrayValue ?? []
        let flows = snapshot["cash_flows"]?.arrayValue ?? []
        let linked = Set(decisions.files.flatMap { $0.links.filter { $0.kind == .ledger && $0.removed == nil }.map(\.target) })
        let pending = fills.filter { !linked.contains(String($0["id"]?.intValue ?? -1)) }
        DisclosureGroup("成交流水 · 待匹配 \(pending.count) 笔") {
            Toggle("仅显示未匹配的成交",isOn:$unmatched)
            FWDataTable(columns:fwJSONTableColumns([("request","流水号",false,false),("symbol","代码",false,false),
                                                    ("occurred_at","发生时间",false,false),("filled_at","导入时间",false,false),
                                                    ("side","方向",false,false),("quantity","数量",true,false),
                                                    ("price","单价",true,false),("amount","金额",true,false),("fee","费用",true,false),
                                                    ("realized","已实现盈亏",true,true)]),
                        rows:fwJSONRows(unmatched ? pending : fills),emptyText:"暂无成交",onRowTap:{ selected = $0.fields["request"]?.stringValue })
        }
        DisclosureGroup("资金流水") {
            FWDataTable(columns:fwJSONTableColumns([("request","流水号",false,false),("kind","类型",false,false),
                                                    ("occurred_at","发生时间",false,false),("created_at","导入时间",false,false),
                                                    ("currency","币种",false,false),("delta","变动",true,true),("balance","余额",true,false)]),
                        rows:fwJSONRows(flows),emptyText:"暂无资金流水",onRowTap:{ selected = $0.fields["request"]?.stringValue })
        }
        if let selected, let row = (fills + flows).first(where: { $0["request"]?.stringValue == selected }) {
            HStack {
                Text("\(selected) · \(row["occurred_at"]?.stringValue ?? "发生时间未知") · \(row["time_source"]?.stringValue ?? "—")").fwText(.detail)
                Spacer()
                Button("补录或更正时间") { editTime = true }.buttonStyle(.fwSecondary)
                if let symbol = row["symbol"]?.stringValue, let id = row["id"]?.intValue {
                    DecisionLinkButton(kind:.ledger,target:String(id),symbols:[symbol],side:row["side"]?.stringValue,
                                       occurred:row["occurred_at"]?.stringValue)
                }
            }
            .sheet(isPresented:$editTime) {
                StatementTimeSheet(row:row,account:account,api:api,time:row["occurred_at"]?.stringValue ?? "") {
                    self.snapshot = $0
                    await decisions.load()
                }
            }
            if let history = row["time_history"]?.stringValue, history != "[]" {
                DisclosureGroup("更正前的记录") { Text(history).fwText(.detail).textSelection(.enabled) }
            }
        } else {
            Text("点选流水可补录发生时间或关联决定。缺少时区的流水不计算日内偏差。").fwText(.detail).foregroundStyle(FWColors.quiet)
        }
    }

    private func auditDetail(_ row:JSONValue) -> some View {
        let fields = [("missing_quotes","缺收盘价"),("missing_drawdown_history","缺高点历史"),
                      ("stock_stop_losses_triggered","股票止损条件"),("etf_drawdowns_triggered","ETF 回撤条件"),
                      ("per_name_caps_exceeded","单项超限"),("partial_profit_triggers","分批止盈条件"),
                      ("small_positions","小额仓位"),("out_of_plan_flags","成交偏离")]
        return VStack(alignment:.leading,spacing:FWSpacing.sm) {
            Text("交易日 \(row["trading_day"]?.stringValue ?? "—") · 计划外买入 \(row["unplanned_count"]?.intValue.map(String.init) ?? "未匹配计划")").fwText(.body)
            ForEach(fields,id:\.0) { key,title in
                let codes = row[key]?.arrayValue?.compactMap { $0.stringValue ?? $0["symbol"]?.stringValue } ?? []
                if !codes.isEmpty { Text(title + " · " + codes.joined(separator:"、")).fwText(.body) }
            }
            DisclosureGroup("全部核对数据") {
                Text(formatted(row)).fwText(.body).textSelection(.enabled)
            }
        }
    }

    private func formatted(_ row: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { return String(decoding: try encoder.encode(row), as: UTF8.self) }
        catch { return error.fireWatchMessage }
    }

    private enum Action { case refresh, apply(StatementFile), saveFees, audit, merge(String) }

    private func perform(_ action:Action) async {
        guard !busy else { return }
        busy = true
        error = nil
        message = nil
        defer { busy = false }
        do {
            switch action {
            case .refresh:
                let data = try await api.request(path,account:account)
                snapshot = data
                merged = nil
                transfer = Money.decimalString(data["transfer_fee_cents"]?.intValue ?? 0)
                schedule = data["cny_buy_schedule"]?.boolValue == true
                history = try await api.request(audit+"/history",account:account)["history"]?.arrayValue ?? []
            case .saveFees:
                guard let fee = Money.cents(from:transfer), fee <= 1_000_000 else {
                    throw APIError.http(status:422,detail:"过户费应为 0 到 10,000 元，最多两位小数。")
                }
                _ = try await api.request(path+"/fees",method:"PUT",body:.object(["transfer_fee_cents":.number(Double(fee)),
                                                                               "cny_buy_schedule":.bool(schedule)]),account:account)
                message = "台账费率已保存。"
            case .merge(let code):
                merged = try await api.request(path+"/merged?currency="+code,account:account)
            case .apply(let file):
                let result = try await api.request(path+"/import",method:"POST",body:file.body,account:account)
                snapshot = result["snapshot"]
                merged = nil
                conflicts = result["conflicts"]?.arrayValue ?? []
                pending = nil
                message = "已核对 \(file.records.count) 条，冲突 \(conflicts.count) 条。同内容的重复流水不会再次入账。"
            case .audit:
                let result = try await api.request(audit,method:"POST",body:.object([:]),account:account)
                history = Array(([result]+history).prefix(30))
                message = "已保存核对记录，缺收盘价 \(result["missing_quote_count"]?.intValue ?? 0) 只。"
            }
        } catch { self.error = error.fireWatchMessage }
    }
}

private struct StatementTimeSheet: View {
    let row: JSONValue
    let account: String
    let api: APIClient
    @State var time: String
    let saved: (JSONValue) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var source = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment:.leading,spacing:FWSpacing.lg) {
            FWDialogHeader(title:"记录发生时间",subtitle:"保留导入时间与历史更正，已存审计和复盘不变。")
            decisionField("发生时间（含时区）",$time,"2026-06-10T10:30:00+08:00")
            decisionField("可核验的出处与原因",$source,"对账单日期、页码等")
            if let error { ErrorBanner(text:error) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(.fwSecondary)
                Button("确认记录") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let body = JSONValue.object(["request_id":row["request"] ?? .null,"expected":row["recorded_at"] ?? .null,
                                                        "occurred_at":.text(time),"source":.text(source)])
                            let data = try await api.request("/api/ledger/\(account)/occurrence",method:"PUT",body:body,account:account)
                            await saved(data)
                            dismiss()
                        } catch { self.error = error.fireWatchMessage }
                    }
                }.buttonStyle(.fwPrimary).disabled(time.isEmpty || source.isEmpty)
            }
        }.fwDialog().disabled(busy).interactiveDismissDisabled(busy)
    }
}
