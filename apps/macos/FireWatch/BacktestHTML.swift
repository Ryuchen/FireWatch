import Foundation

extension BacktestRunDTO {
    func html(arm:String, validation:Bool) throws -> String {
        let section = validation ? "walk_forward" : "variants"
        guard let report = performance?[section]?[arm], let series = report["series"]?.arrayValue, !series.isEmpty,
              let summary = report["summary"], let trades = report["trades"], let assumptions = performance?["assumptions"] else {
            throw APIError.http(status:422,detail:"这条记录缺少所选区间的绩效数据。")
        }
        func escape(_ value:String) -> String {
            value.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;")
                .replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;").replacingOccurrences(of:"'",with:"&#39;")
        }
        func number(_ n:Double) -> String { String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),n) }
        func format(_ row:JSONValue,_ key:String) -> String {
            if let text = row[key]?.stringValue { return text }
            guard let n = row[key]?.doubleValue else { return "—" }
            if key.hasSuffix("_pct") { return number(n)+"%" }
            if key.hasSuffix("_sessions") { return "\(n.formatted()) 个交易日" }
            if key.hasSuffix("_cents") || key == "equity" { return Int(exactly:n).map { Money.format($0) } ?? "—" }
            return number(n)
        }
        func table(_ title:String,_ columns:[String],_ rows:[[String]]) -> String {
            let header = columns.map { "<th scope=\"col\">"+escape($0)+"</th>" }.joined()
            let body = rows.map { row in "<tr>"+row.map { "<td>"+escape($0)+"</td>" }.joined()+"</tr>" }.joined()
            return "<section><h2>\(title)</h2><div><table><thead><tr>\(header)</tr></thead><tbody>\(body)</tbody></table></div></section>"
        }
        func metrics(_ title:String,_ row:JSONValue,_ fields:[(String,String)]) -> String {
            table(title,["指标","数值","不可用原因"],fields.map { key,name in
                [name,format(row,key),report["unavailable"]?[key]?.stringValue ?? ""]
            })
        }
        func chart(_ equity:Bool) -> String {
            let title = equity ? "净值指数 · 策略与基准" : "回撤（%）"
            let keys = equity ? ["strategy_index","benchmark_index"] : ["drawdown_pct"]
            let points = keys.map { key in series.map { $0[key]?.doubleValue.map { equity ? $0 : -$0 } } }
            let values = points.flatMap { $0.compactMap { $0 } } + [equity ? 100.0 : 0.0]
            let lo = values.min() ?? 0, hi = max(lo+0.01,values.max() ?? 1)
            var paths = ""
            for (index,data) in points.enumerated() {
                var path = "", start = true
                for (i,value) in data.enumerated() {
                    guard let value else { start = true; continue }
                    let x = 86+Double(i)*830/Double(max(1,data.count-1)), y = 12+(hi-value)*150/(hi-lo)
                    path += (start ? "M":"L")+number(x)+" "+number(y)
                    start = false
                }
                paths += "<path class=\"line\(index)\" d=\"\(path)\"/>"
            }
            let first = escape(format(series.first ?? .null,"date")), last = escape(format(series.last ?? .null,"date"))
            return """
            <h2>\(title)</h2><svg viewBox="0 0 936 202" role="img" aria-label="\(title)">
            <path class="axis" d="M86 12V162H916"/>\(paths)<text x="2" y="23">\(number(hi))</text>
            <text x="2" y="162">\(number(lo))</text><text x="86" y="189">\(first)</text>
            <text x="916" y="189" text-anchor="end">\(last)</text></svg>
            """
        }
        let variant = ["top":"集中度限制","all":"所有确认信号","walk":"滚动选择"][arm] ?? arm
        let title = escape((label ?? "A 股样本")+" · "+(validation ? "样本外 · " : "")+variant)
        let initial = capital?.int.map { Money.format($0) } ?? "—"
        let confidence = assumptions["var_confidence"]?.doubleValue.map { number($0*100)+"%" } ?? "—"
        let version = definition?["name"]?.stringValue.map { $0 + " · V" + String(definition?["revision"]?.intValue ?? 1) } ?? "内置放量突破"
        var output = """
        <!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'"><title>\(title)</title>
        <style>body{font:14px/22px Inter,MiSans,system-ui,sans-serif;color:#202128;background:white;max-width:1080px;margin:32px auto;padding:0 20px}
        h1{font:600 18px/26px MiSans,system-ui}h2{font:600 16px/24px MiSans,system-ui;margin:28px 0 8px}p,pre{overflow-wrap:anywhere;white-space:pre-wrap}
        div{overflow-x:auto}table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums}
        th,td{padding:8px;text-align:right;border-bottom:1px solid #8884}th:first-child,td:first-child{text-align:left}
        svg{width:100%;fill:currentColor}path{stroke-width:2;stroke:#5054bd;fill:none}.axis{stroke:#8888;stroke-width:1}.line1{stroke:#858994;stroke-dasharray:6 4}
        @media(prefers-color-scheme:dark){body{color:#e9e9ed;background:#18191c}.line0{stroke:#b7baff}}</style><body>
        <h1>\(title)</h1><p>\(escape(start ?? "—")) 至 \(escape(end ?? "—")) · 期初资金 \(initial) · \(escape(version))</p>
        <p>数据来源 \(escape(source ?? "—")) · 快照 SHA-256 \(escape(inputHash ?? "—"))</p>
        <p>年化按 \(format(assumptions,"annualization_sessions")) · 无风险利率 \(format(assumptions,"risk_free_rate"))% · VaR 置信度 \(confidence)</p>
        <p>模拟研究。实线为策略，虚线为基准。金额按分计算，交易胜率仅统计已平仓回合。</p>
        """
        output += metrics("收益与风险",summary,[
            ("total_return_pct","累计收益"),("annualized_return_pct","年化收益"),("annualized_volatility_pct","年化波动"),
            ("sharpe","Sharpe"),("sortino","Sortino"),("calmar","Calmar"),("max_drawdown_pct","最大回撤"),
            ("max_drawdown_duration_sessions","最长回撤持续"),("positive_day_pct","正收益交易日"),("average_exposure_pct","平均持仓暴露"),
            ("one_sided_turnover_pct","区间单边换手"),("benchmark_total_return_pct","基准累计收益"),("alpha_annualized_pct","年化 Alpha"),
            ("beta","Beta"),("tracking_error_pct","年化跟踪误差"),("information_ratio","信息比率"),("var_95_pct","95% VaR（日）"),("cvar_95_pct","95% CVaR（日）")])
        output += chart(true)+chart(false)
        output += table("月度收益",["月份","收益率"],(report["monthly"]?.arrayValue ?? []).map { [format($0,"month"),format($0,"return_pct")] })
        output += table("主要回撤区间",["峰值日","谷底日","恢复日","深度","持续","恢复耗时"],(report["drawdowns"]?.arrayValue ?? []).map {
            [$0["peak_day"]?.stringValue ?? "期初",format($0,"trough_day"),$0["recovery_day"]?.stringValue ?? "尚未恢复",
             format($0,"depth_pct"),format($0,"duration_sessions"),format($0,"recovery_sessions")]
        })
        output += metrics("交易统计",trades,[("closed","已平仓"),("open","未平仓"),("win_rate_pct","已平仓胜率"),
            ("payoff_ratio","盈亏比"),("profit_factor","Profit Factor"),("expectancy_cents","每笔期望"),
            ("average_win_cents","平均盈利"),("average_loss_cents","平均亏损"),("average_holding_sessions","平均持有")])
        let keys = ["date","equity","return_pct","strategy_index","drawdown_pct","exposure_pct","benchmark_index","benchmark_return_pct"]
        output += table("每日绩效数据",["交易日","权益","日收益","策略指数","回撤","暴露","基准指数","基准日收益"],series.map { row in keys.map { format(row,$0) } })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        let raw = try encoder.encode(["strategy":definition?["spec"]?["strategy"] ?? .null,"execution_rules":rules ?? .null])
        return output+"<h2>策略规则</h2><pre>"+escape(String(decoding:raw,as:UTF8.self))+"</pre></body></html>"
    }
}
