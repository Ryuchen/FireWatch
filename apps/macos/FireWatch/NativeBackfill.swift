import Foundation
import OSLog

extension NativeFeed {
    func maintainHistory() async {
        let log = Logger(subsystem:"FireWatch",category:"warehouse")
        while !Task.isCancelled {
            let symbols = subscription.filter { !$0.contains(":") }.sorted()
            for id in symbols where subscription.contains(id) {
                for basis in MarketSymbol.isIndex(id) ? ["raw"] : ["raw","qfq"] {
                    do {
                        guard let query = NativeSeries("/api/market/series?symbol=\(id)&period=day&adjustment=\(basis)") else { continue }
                        if query.mainland { try await refill(query,now:Date()) }
                        else { _ = try await series(query) }
                    } catch {
                        if Task.isCancelled { return }
                        log.warning("日线未补齐，保留已核验记录。")
                    }
                }
            }
            do { try await Task.sleep(for:.seconds(symbols.isEmpty ? 5:240)) } catch { return }
        }
    }

    func refill(_ query:NativeSeries,now:Date) async throws {
        guard query.mainland,query.period=="day" else { throw APIError.invalidResponse }
        let day = PortfolioHistory.dayFormat
        let years = try NativeWorkspace.resource("ResearchCatalog")["holidays"]?.objectValue ?? [:]
        var end = try PortfolioHistory.parseDay(query.latest(now))
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = NativeStrategy.zone
        while calendar.isDateInWeekend(end) || years[String(end.ISO8601Format(day).prefix(4))]?.arrayValue?.contains(.text(end.ISO8601Format(day))) == true {
            end.addTimeInterval(-86400)
        }
        let start = end.addingTimeInterval(-1095*86400)
        let last = end.ISO8601Format(day)
        let db = try WorkspaceDatabase(file:workspace.marketURL,write:false)
        let dates = try db.rows("""
            SELECT ts FROM bars WHERE symbol=? AND basis=? AND provider='tencent' AND ts BETWEEN ? AND ? ORDER BY ts
            """,[query.symbol,query.basis,start.ISO8601Format(day),last]).compactMap { $0["ts"]?.stringValue }
        var ranges = try workspace.sessionGaps(start:start,end:end,sessions:Set(dates),mainland:true)
        if dates.last != last, let prior = dates.last {
            if ranges.last?.arrayValue?.last == .text(last) { ranges.removeLast() }
            ranges.append(.array([.text(prior),.text(last)]))
        }
        warehouseRetries = warehouseRetries.filter { $0.value > .now }
        for pair in ranges.suffix(8).reversed() {
            guard let bounds = pair.arrayValue,let low = bounds.first?.stringValue,let high = bounds.last?.stringValue else {
                throw APIError.invalidResponse
            }
            let first = try PortfolioHistory.parseDay(low)
            var finish = try PortfolioHistory.parseDay(high)
            while finish >= first {
                try Task.checkCancellation()
                guard subscription.contains(query.symbol) else { return }
                let from = max(first,finish.addingTimeInterval(-700*86400))
                let window = from.ISO8601Format(day)...finish.ISO8601Format(day)
                let basis = query.basis == "raw" ? "bfq":"qfq"
                let url = "https://web.ifzq.gtimg.cn/appstock/app/fqkline/get?param=\(query.code),day,\(window.lowerBound),\(window.upperBound),640,\(basis)"
                if warehouseRetries[url] == nil {
                    do {
                        try await request(url) { bytes in
                            guard subscription.contains(query.symbol) else { throw CancellationError() }
                            _ = try query.parse(bytes,workspace:workspace,cutoff:now,window:window)
                        }
                    } catch {
                        try Task.checkCancellation()
                        if error as? APIError == .invalidResponse { warehouseRetries[url] = .now.advanced(by:.seconds(2880)) }
                        throw error
                    }
                    try await Task.sleep(for:.milliseconds(600))
                }
                finish = from.addingTimeInterval(-86400)
            }
        }
    }
}
