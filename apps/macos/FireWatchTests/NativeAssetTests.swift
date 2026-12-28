import XCTest
@testable import FireWatch

@MainActor
final class NativeAssetTests:XCTestCase {
    private func client(_ home:URL,loader:NativeFeed.Loader? = nil) async throws -> APIClient {
        try WorkspaceDatabase.prepare(in:home)
        let workspace = NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3"))
        let feed = loader.map { NativeFeed(workspace:workspace,load:$0) } ?? NativeFeed(workspace:workspace)
        let api = APIClient(clientID:UUID().uuidString.lowercased())

        await api.useWorkspace(workspace,feed:feed)
        return api
    }

    func testSymbolValidationAndSettlement() throws {
        let catalog = try NativeWorkspace.resource("AssetCatalog")
        for group in ["main","international","crypto","commodity"] {
            let list = try XCTUnwrap(catalog[group]?.arrayValue)
            XCTAssertFalse(list.isEmpty)
            for ref in list { _ = try NativeAsset(try XCTUnwrap(ref.stringValue),catalog:catalog) }
        }
        XCTAssertThrowsError(try NativeAsset("FUT:AU0&other=1",catalog:catalog))
        XCTAssertThrowsError(try NativeAsset("CMDTY:GOLD",hint:"crypto",catalog:catalog))
        let future = try NativeAsset("IF0",hint:"futures",catalog:catalog)
        var fields = Array(repeating:"0",count:50)
        fields[3]="3100"; fields[4]="7"; fields[14]="3000"; fields[48]="3001"
        fields[36]="2026-12-25"; fields[37]="14:30:01"
        let quote = try XCTUnwrap(future.sina(fields))
        XCTAssertEqual(quote["prev_settle"],.number(3000))
        XCTAssertEqual(quote["turnover_amount"],.number(6302100))
        XCTAssertEqual(quote["as_of"],.text("2026-12-25T06:30:01Z"))
        XCTAssertNil(future.sina([]))
        XCTAssertNil(NativeAsset.bar("x",[.number(1),.number(2),.number(0),.number(3),.number(1)]))
    }

    func testListsDetailsAndBars() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        let api = try await client(home) { req in
            switch req.url?.host {
            case "push2.eastmoney.com":
                let item = req.url?.query?.contains("MK0021") == true ?
                    #"{"f12":"510300","f13":1,"f14":"沪深300ETF","f2":4.5,"f3":1.1,"f6":0,"f124":1700000000}"# :
                    #"{"f12":"au2702","f14":"黄金","f2":440,"f4":5,"f18":438}"#
                return Data((#"{"rc":0,"data":{"total":1,"diff":["#+item+"]}}").utf8)
            case "hq.sinajs.cn":
                return Data(#"var hq_str_nf_AU0="AU,140001,440,460,420,0,444,446,445,440,435,0,0,300,20,0,0,2026-12-25";"#.utf8)
            case "stock2.finance.sina.com.cn":
                return Data(#"var data=([{"d":"2026-12-25","o":"440","h":"460","l":"420","c":"445","v":"20"}]);"#.utf8)
            case "api.binance.com":
                if req.url?.path.hasSuffix("/klines")==true { return Data(#"[[1700000000000,"1","2","1","2","0"]]"#.utf8) }
                return Data(#"[{"symbol":"BTCUSDT","lastPrice":"300","priceChangePercent":"0","closeTime":1700000000000}]"#.utf8)
            case "api.coingecko.com": return Data(#"{"bitcoin":{"usd":301,"usd_24h_change":2}}"#.utf8)
            default: throw APIError.offline
            }
        }
        let p = "/api/market/assets/"
        let etf:AssetListDTO = try await api.requestCodable(p+"list?asset_class=etf&category=broad")
        XCTAssertEqual(etf.rows?.first?.symbol,"sh510300")
        XCTAssertEqual(etf.rows?.first?.turnoverAmount,0)
        let futures:AssetListDTO = try await api.requestCodable(p+"list?asset_class=futures&category=contracts")
        XCTAssertEqual(futures.rows?.first?.prevSettle,435)
        XCTAssertEqual(futures.rows?.first?.prevClose,438)
        let detail:AssetDetailDTO = try await api.requestCodable(p+"detail?symbol=FUT:AU0&asset_class=futures")
        XCTAssertEqual(detail.quote?["price"],.number(445))
        XCTAssertEqual(detail.contract?.prevSettle,435)
        XCTAssertEqual(detail.related?.first?.symbol,"CMDTY:GOLD")
        XCTAssertEqual(detail.bars?.first?["close"],.number(445))
        let crypto:AssetDetailDTO = try await api.requestCodable(p+"detail?symbol=CRYPTO:BTC&asset_class=crypto")
        XCTAssertEqual(crypto.sourcesComparison?.first?.currency,"USDT")
        XCTAssertEqual(crypto.sourcesComparison?.first?.medianPrice,300)
        XCTAssertEqual(crypto.sourcesComparison?[1].medianPrice,301)
        XCTAssertEqual(crypto.bars?.count,1)
        do { _ = try await api.request(p+"list?asset_class=crypto&limit=201"); XCTFail("Page size accepted") }
        catch APIError.http(status:422,detail:_) {}
    }

    func testCompanyBlocksAndAdjustedBars() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        let api = try await client(home) { req in
            switch req.url?.host {
            case "emweb.securities.eastmoney.com":
                return Data(#"{"zygcfx":[{"REPORT_DATE":"2025-06-30","MAINOP_TYPE":1,"ITEM_NAME":"test","MBI_RATIO":0.45,"GROSS_RPOFIT_RATIO":0.30},{"REPORT_DATE":"2025-12-31","ITEM_NAME":"new"},{"REPORT_DATE":"2025-06-30","ITEM_NAME":"合计"}]}"#.utf8)
            case "reportapi.eastmoney.com":
                return Data(#"{"data":[{"publishDate":"2025-03-02","title":"Report","encodeUrl":"A&x=y","indvAimPriceL":"13.2"}]}"#.utf8)
            case "datacenter-web.eastmoney.com":
                return Data(#"{"result":{"data":[{"REPORT_DATE":"2025-03-31","PRETAX_BONUS_RMB":0,"EX_DIVIDEND_DATE":"2025-06-10"}]}}"#.utf8)
            case "query1.finance.yahoo.com":
                return Data(#"{"chart":{"result":[{"meta":{"symbol":"7203.T","currency":"JPY","exchangeTimezoneName":"Asia/Tokyo","regularMarketPrice":2,"chartPreviousClose":99},"timestamp":[1699913600,1700000000],"indicators":{"quote":[{"open":[1,1],"close":[1,2],"high":[1,3],"low":[1,1],"volume":[0,0]}],"adjclose":[{"adjclose":[2,4]}]}}]}}"#.utf8)
            default: throw APIError.offline
            }
        }
        let p = "/api/market/company-intel/"
        let b = try await api.request(p+"business?symbol=sh600017&report_date=2025-06-30")
        XCTAssertEqual(b["items"]?.arrayValue?.count,1)
        XCTAssertEqual(b["items"]?.arrayValue?.first?["income_ratio_pct"],.number(45))
        XCTAssertEqual(b["items"]?.arrayValue?.first?["gross_margin_pct"],.number(30))
        let r = try await api.request(p+"reports?symbol=sh600017")
        XCTAssertEqual(r["items"]?.arrayValue?.first?["target_price_low"],.number(13.2))
        XCTAssertTrue(r["items"]?.arrayValue?.first?["url"]?.stringValue?.hasSuffix("A%26x%3Dy")==true)
        let d = try await api.request(p+"dividends?symbol=sh600017")
        XCTAssertEqual(d["items"]?.arrayValue?.first?["cash_per_10"],.number(0))
        let chart = try await api.request("/api/market/series?symbol=7203.T&period=day&adjustment=qfq")
        XCTAssertEqual(chart["rows"]?.arrayValue?.last?["high"],.number(6))
        XCTAssertEqual(chart["rows"]?.arrayValue?.last?["close"],.number(4))
        XCTAssertEqual(chart["quote"]?["previous_close"],.number(1))
    }

    func testQuoteComparison() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        try WorkspaceDatabase.prepare(in:home)
        let workspace = NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3"))
        let feed = NativeFeed(workspace:workspace) { req in
            if req.url?.host == "qt.gtimg.cn" {
                var parts = Array(repeating:"",count:53)
                parts[1]="name"; parts[2]="600017"; parts[3]="10"; parts[4]="10"; parts[6]="12"; parts[30]="20261225150000"
                return Data(("v_sh600017=\""+parts.joined(separator:"~")+"\";").utf8)
            }
            return Data(#"{"data":{"diff":[{"f12":"600017","f13":1,"f2":10.2,"f18":10,"f5":7,"f124":1700000000}]}}"#.utf8)
        }
        await feed.retain(["sh600017"])
        _ = await feed.pollQuotes(["sh600017"])
        let report = try await feed.marketInfo("/api/market/feeds")
        XCTAssertEqual(report?["diverged"],.array([.text("sh600017")]))
        XCTAssertEqual(report?["detail"]?["sh600017"]?["diff_pct"],.number(2))
        let info = try await feed.marketInfo("/api/market/warehouse")
        XCTAssertTrue(info?["health"]?.arrayValue?.contains(where: { $0["provider"] == .text("eastmoney") }) == true)
    }

    func testPublicIntel() async throws {
        guard ProcessInfo.processInfo.environment["FIREWATCH_INTEL_LIVE"]=="1" else { throw XCTSkip("实时资讯需单独启用") }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        let api = try await client(home)
        for name in ["reports","dividends","business"] {
            do {
                let block = try await api.request("/api/market/company-intel/"+name+"?symbol=sh600519")
                let count = block["items"]?.arrayValue?.count ?? 0
                print("Verified intel",name,count)
                XCTAssertGreaterThan(count,0,name)
            } catch { XCTFail(name+" "+error.fireWatchMessage) }
        }
    }

    func testForeignCatalogLive() async throws {
        guard ProcessInfo.processInfo.environment["FIREWATCH_FOREIGN_LIVE"]=="1" else { throw XCTSkip("需显式联网") }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        let api = try await client(home)
        for market in ["US","HK"] {
            do {
                let page = try await api.stockPool(market:market,query:"",concept:"",tag:"",offset:0,limit:10,account:"test")
                XCTAssertEqual(page.rows.count,10)
                print("Foreign catalog",market,page.total)
            } catch { XCTFail("Catalog \(market): \(error)") }
        }
        for symbol in ["7203.T","005930.KS","D05.SI","0700.HK","AAPL"] {
            let path = "/api/market/series?symbol="+symbol+"&period=day&adjustment=raw"
            do {
                let first = try await api.request(path)
                let count = first["rows"]?.arrayValue?.count ?? 0
                print("Foreign series",symbol,count,first["source"]?.stringValue ?? "")
                XCTAssertGreaterThan(count,200)
                let reload = try await client(home,loader:{ _ in throw APIError.offline })
                let cache = try await reload.request(path)
                XCTAssertEqual(cache["stale"],.bool(true))
                XCTAssertEqual(cache["rows"]?.arrayValue?.count,count)
                XCTAssertEqual(first["rows"]?.arrayValue?.last?["close"],cache["rows"]?.arrayValue?.last?["close"])
            } catch { XCTFail("Series \(symbol): \(error)") }
        }
    }

    func testDirectoryRetryAndTruncation() async throws {
        actor Directory {
            var requests = 0
            let truncated:Bool
            init(truncated:Bool) { self.truncated = truncated }

            func respond(_ request:URLRequest) throws -> Data {
                guard let url = request.url,url.host == "vip.stock.finance.sina.com.cn" else { throw APIError.offline }
                if url.path.hasSuffix("getHQNodeStockCount") {
                    requests += 1
                    if requests == 1 {
                        if !truncated { return Data() }
                        throw URLError(.timedOut)
                    }
                    return Data((truncated ? "2":"1").utf8)
                }
                return Data(#"[{"symbol":"sh510300","name":"测试 ETF","trade":"4.50","settlement":"4.00"}]"#.utf8)
            }
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        for truncated in [false,true] {
            let server = Directory(truncated:truncated)
            let workspace = NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3"))
            let feed = NativeFeed(workspace:workspace) { try await server.respond($0) }
            let catalog = try NativeWorkspace.resource("AssetCatalog")
            do {
                let rows = try await feed.sinaTable("etf",catalog:catalog)
                XCTAssertFalse(truncated)
                XCTAssertEqual(rows.count,1)
                XCTAssertEqual(rows.first?["source"],.text("sina_etf"))
            } catch APIError.invalidResponse {
                XCTAssertTrue(truncated)
            }
            let cached = await feed.assetTables
            XCTAssertEqual(cached["etf"]?.rows.count,truncated ? nil:1)
            let count = await server.requests
            XCTAssertEqual(count,2)
        }
    }

    func testFundCloseRequiresLatestSessionAndMarketPriceColumn() throws {
        let day = "2026-12-25"
        func session(_ when:String) throws -> String {
            try NativeAsset.fundCloseDay(ResearchDataset.time(.text("2026-12-\(when):00+08:00")))
        }
        XCTAssertEqual(try session("27T11:00"),day)
        XCTAssertEqual(try session("28T09:15"),day)
        XCTAssertThrowsError(try session("28T10:00"))
        XCTAssertEqual(try session("28T15:01"),"2026-12-28")
        let table = NativeFeed.AssetTable(until:.now.advanced(by:.seconds(60)),rows:[],closeDay:day)
        let opening = try ResearchDataset.time(.text("2026-12-28T09:30:00+08:00"))
        XCTAssertTrue(table.fresh(at:opening.addingTimeInterval(-1)))
        XCTAssertFalse(table.fresh(at:opening))
        XCTAssertFalse(table.fresh(at:opening.addingTimeInterval(6*3600)))
        let catalog = try NativeWorkspace.resource("AssetCatalog")
        let headers = ["关注","比较","序号","基金代码","基金简称","类型","<nobr>\(day)</nobr>","昨日","增长值","增长率","<a>市价</a>","<a>折价率</a>"]
        let values = ["","","1","510300","<a>沪深300ETF</a>","指数型","3.98","1.80","4.00","1.81","-0.02","-0.5%","<span>3.978</span>","0.1%"]
        func cells(_ fields:[String]) -> String { fields.map { "<td>\($0)</td>" }.joined() }
        let page = "数据日期<br />\(day)<table id=\"oTable\"><tr>\(cells(headers))</tr><tr><td>单位净值</td></tr><tr id=\"tr510300\">\(cells(values))</tr></table>"
        func read(_ text:String) throws -> JSONValue {
            let encoding = String.Encoding(rawValue:CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            let data = try XCTUnwrap(text.data(using:encoding))
            let rows = try NativeAsset.fundCloses(data,day:day,catalog:catalog)
            return try XCTUnwrap(rows.first)
        }
        let row = try read(page)
        XCTAssertEqual(row["symbol"],.text("sh510300"))
        XCTAssertEqual(row["price"],.number(3.978))
        XCTAssertEqual(row["trading_date"],.text(day))
        XCTAssertEqual(row["as_of"],.text(day+"T15:00:00+08:00"))
        XCTAssertNil(row["change_pct"])
        var second = values
        second[2] = "2"
        second[3] = "510301"
        let mixed = page.replacingOccurrences(of:"3.978",with:"---")
            .replacingOccurrences(of:"</table>",with:"<tr id=\"tr510301\">\(cells(second))</tr></table>")
        let unquoted = try read(mixed)
        XCTAssertEqual(unquoted["price"],.null)
        XCTAssertEqual(unquoted["as_of"],.null)
        for (before,after) in [("市价","净值"),("3.978","---"),("3.978","-2"),(day,"2026-12-24"),
                               ("<td>1</td>","<td>2</td>"),("tr510300","tr510301"),("</table>","")] {
            XCTAssertThrowsError(try read(page.replacingOccurrences(of:before,with:after)))
        }
    }

    func testFuturesMarketsAndNightSession() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        let contracts = ["113":"au2702","114":"a2703","115":"CF705","142":"sc2701","220":"IF2703","225":"si2709"]
        let api = try await client(home) { request in
            guard let url = request.url, url.host == "futsseapi.eastmoney.com",
                  let code = contracts[url.lastPathComponent] else { throw APIError.offline }
            let price = code == "IF2703" ? #""-""# : "440"
            return Data("""
            {"total":2,"list":[{"sc":\(url.lastPathComponent),"dm":"aum"},
              {"sc":\(url.lastPathComponent),"dm":"\(code)","name":"合约","p":\(price),"zjsj":435,"qrspj":438,
               "vol":0,"utime":1798218000,"spsj":1798441200}]}
            """.utf8)
        }
        let result = try await api.request("/api/market/assets/list?asset_class=futures&category=contracts")
        let rows = try XCTUnwrap(result["rows"]?.arrayValue)
        XCTAssertEqual(Set(rows.compactMap { $0["symbol"]?.stringValue }),Set(contracts.values.map { "FUT:"+$0.uppercased() }))
        let gold = try XCTUnwrap(rows.first { $0["symbol"] == .text("FUT:AU2702") })
        XCTAssertEqual(gold["prev_settle"],.number(435))
        XCTAssertEqual(gold["prev_close"],.number(438))
        XCTAssertEqual(gold["as_of"],.text("2026-12-25T17:00:00Z"))
        XCTAssertEqual(gold["trading_date"],.text("2026-12-28"))
        XCTAssertEqual(gold["volume"],.number(0))
        XCTAssertEqual(rows.first { $0["symbol"] == .text("FUT:IF2703") }?["price"],.null)
    }

    func testIncompleteDirectoryKeepsFallbackAcrossPages() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        actor Source {
            var reads = 0
            func respond(_ request:URLRequest) throws -> Data {
                guard let url = request.url else { throw APIError.offline }
                if url.host == "futsseapi.eastmoney.com" {
                    return Data(#"{"total":2,"list":[{"sc":113,"dm":"au2702","name":"黄金","p":440}]}"#.utf8)
                }
                if url.host == "push2.eastmoney.com" {
                    reads += 1
                    if reads > 1 {
                        return Data(#"{"rc":0,"data":{"total":1,"diff":[{"f12":"au2702","f14":"黄金","f2":440}]}}"#.utf8)
                    }
                }
                guard url.host == "hq.sinajs.cn" else { throw APIError.offline }
                var values = Array(repeating:"0",count:50)
                for i in [3,8,10,14] { values[i] = "440" }
                return Data(url.absoluteString.matches(of:/nf_[A-Z0-9]+/).map {
                    "var hq_str_\($0.0)=\"\(values.joined(separator:","))\";"
                }.joined().utf8)
            }
        }
        let source = Source()
        let api = try await client(home) { try await source.respond($0) }
        let path = "/api/market/assets/list?asset_class=futures&category=contracts&limit=10"
        let first = try await api.request(path)
        XCTAssertEqual(first["category"],.text("main_fallback"))
        XCTAssertEqual(first["total"],.number(33))
        XCTAssertEqual(first["partial"],.bool(true))
        let again = try await api.request(path+"&offset=0")
        XCTAssertEqual(again["rows"],first["rows"])
        let second = try await api.request(path+"&offset=10")
        XCTAssertEqual(second["total"],first["total"])
        XCTAssertEqual(second["category"],first["category"])
        XCTAssertEqual(second["partial"],.bool(true))
        XCTAssertEqual(second["rows"]?.arrayValue?.count,10)
        XCTAssertNotEqual(second["rows"],first["rows"])
    }

    func testSinaDirectoryLive() async throws {
        guard ProcessInfo.processInfo.environment["FIREWATCH_ASSETS_LIVE"]=="1" else { throw XCTSkip("需显式联网") }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        let api = try await client(home) { request in
            guard ["vip.stock.finance.sina.com.cn","hq.sinajs.cn"].contains(request.url?.host ?? "") else { throw APIError.offline }
            return try await NativeHTTP.read(request,limit:4_194_304)
        }
        for (kind,category) in [("etf","all"),("futures","contracts")] {
            let base = "/api/market/assets/list?asset_class="+kind+"&category="+category+"&limit=200"
            let page = try await api.request(base)
            let total = try XCTUnwrap(page["total"]?.intValue)
            print("Directory",kind,page["source"]?.stringValue ?? "",total)
            XCTAssertEqual(page["source"],.text(kind == "etf" ? "sina_etf":"sina_futures"))
            XCTAssertGreaterThan(total,kind == "etf" ? 1000:400)
            XCTAssertEqual(page["category"],.text(category))
            XCTAssertEqual(page["partial"],.bool(false))
            XCTAssertEqual(page["stale"],.bool(false))
            var symbols = Set<String>()
            for offset in stride(from:0,to:total,by:200) {
                let data = try await api.request(base+"&offset="+String(offset))
                XCTAssertEqual(data["total"],page["total"])
                for row in data["rows"]?.arrayValue ?? [] {
                    XCTAssertTrue(symbols.insert(try XCTUnwrap(row["symbol"]?.stringValue)).inserted)
                }
            }
            XCTAssertEqual(symbols.count,total)
            XCTAssertTrue(symbols.contains(where:{ kind == "etf" ? $0=="sh510300":$0.hasPrefix("FUT:IF") }))
        }
    }

    func testPublicAssetSources() async throws {
        guard ProcessInfo.processInfo.environment["FIREWATCH_ASSETS_LIVE"]=="1" else { throw XCTSkip("公开行情需单独启用") }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        let api = try await client(home)
        for (kind,category) in [("etf","all"),("futures","main"),("futures","contracts"),("futures","international"),
                                ("commodity","all"),("crypto","all")] {
            do {
                let result:AssetListDTO = try await api.requestCodable("/api/market/assets/list?asset_class="+kind+"&category="+category)
                print("Verified asset list",kind,category,result.total ?? -1,result.source ?? "missing",result.partial ?? false)
                XCTAssertEqual(result.category,category)
                if kind == "etf" || category == "contracts" {
                    XCTAssertEqual(result.source,"eastmoney")
                    XCTAssertEqual(result.partial,false)
                    XCTAssertEqual(result.stale,false)
                    XCTAssertGreaterThan(result.total ?? 0,kind == "etf" ? 1000:400)
                    XCTAssertEqual(result.rows?.first?.source,"eastmoney")
                    XCTAssertNotNil(result.rows?.first?.asOf)
                }
                if category == "main" { XCTAssertEqual(result.total,33) }
                XCTAssertGreaterThan(result.rows?.count ?? 0,0)
                XCTAssertNotNil(result.rows?.first?.price)
            } catch { XCTFail("No public list for \(kind) \(category): \(error.fireWatchMessage)") }
        }
    }
}
