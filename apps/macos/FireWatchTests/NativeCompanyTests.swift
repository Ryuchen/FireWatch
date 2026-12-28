import Foundation
import XCTest
@testable import FireWatch

@MainActor
final class NativeCompanyTests: XCTestCase {
    func testOfficialOverseasDisclosures() async throws {
        let instant = try Date("2026-11-27T13:00:00+08:00",strategy:.iso8601)
        let path = "/api/market/disclosures?symbol="
        let hongKong = try XCTUnwrap(CompanyQuery(path + "0700.HK",at: instant))
        let first = try await hongKong.fetch { request in
            XCTAssertEqual(request.url?.host,"www1.hkexnews.hk")
            if request.url?.path.hasSuffix(".json") == true {
                return Data(#"[{"i":5,"c":"00700","s":6994}]"#.utf8)
            }
            XCTAssertTrue(request.url?.query?.contains("stockId=5&") == true)
            let row = #"<tr><td>25/11/2026 18:20</td><td class="stock-short-code"><span>代码</span>00700</td><td><a href="/listedco/listconews/sehk/2026/a.pdf">中期業績</a></td></tr>"#
            let other = row.replacingOccurrences(of: "00700",with: "00999").replacingOccurrences(of: "a.pdf",with: "b.pdf")
            return Data(("<table>" + other + row + row + "</table>").utf8)
        }
        XCTAssertEqual(first["items"]?.arrayValue?.count,1)
        XCTAssertEqual(first["financials"]?.arrayValue?.first?["provider"],.text("hkex"))
        XCTAssertEqual(first["items"]?.arrayValue?.first?["date"],.text("2026-11-25T18:20:00+08:00"))
        let america = try XCTUnwrap(CompanyQuery(path + "AAPL",at: instant))
        let second = try await america.fetch { request in
            XCTAssertEqual(request.url?.host,"www.sec.gov")
            if request.url?.path.hasSuffix(".json") == true { return Data(#"{"0":{"ticker":"AAPL","cik_str":320193}}"#.utf8) }
            XCTAssertTrue(request.url?.query?.contains("CIK=0000320193") == true)
            let row = "<tr><td>10-K</td><td>Acc-no: 0000320193-26-000010</td><td>2026-10-10</td></tr>"
            let later = row.replacingOccurrences(of: "2026-10",with:"2026-12").replacingOccurrences(of:"000010",with:"000011")
            return Data(("<table>" + later + row + "</table>").utf8)
        }
        XCTAssertEqual(second["items"]?.arrayValue?.count,1)
        XCTAssertEqual(second["financials"],.null)
        XCTAssertEqual(second["items"]?.arrayValue?.first?["url"],.text("https://www.sec.gov/Archives/edgar/data/320193/000032019326000010/0000320193-26-000010-index.htm"))
    }

    func testQuarterlyFallbackAndFilings() async throws {
        let instant = try Date("2026-11-27T13:00:00+08:00",strategy:.iso8601)
        let query = try XCTUnwrap(CompanyQuery("/api/market/fundamentals/sz002815",at:instant))
        let data = try await query.fundamentals { _ in
            Data(#"{"result":{"data":[{"REPORT_DATE":"2025-09-30","UPDATE_DATE":"2025-10-20","TOTALOPERATEREVE":0},{"REPORT_DATE":"2026-09-30","UPDATE_DATE":"2027-01-01","TOTALOPERATEREVE":1}]}}"#.utf8)
        }
        XCTAssertEqual(data["rows"]?.arrayValue?.count,1)
        XCTAssertEqual(data["rows"]?.arrayValue?.first?["period"],.text("2025Q3"))
        XCTAssertEqual(data["rows"]?.arrayValue?.first?["revenue"],.number(0))
        let guide = try query.guide("""
            <table><tr><td>报告日期</td><td>2025-06-30</td><td>2025-03-31</td></tr>
            <tr><td>净资产收益率(%)</td><td>4.5</td><td>--</td></tr></table>
            """)
        XCTAssertEqual(guide.count,1)
        XCTAssertEqual(guide.first?["roe"],.number(4.5))
        XCTAssertEqual(guide.first?["net_profit"],.null)
        let filing = try XCTUnwrap(CompanyQuery("/api/market/disclosures?symbol=sz002815",at:instant))
        let response = try await filing.fetch { request in
            guard request.httpMethod == "POST", request.url?.host == "www.cninfo.com.cn" else { throw APIError.invalidResponse }
            if request.url?.path.contains("topSearch") == true { return Data(#"[{"code":"002815","orgId":"sample"}]"#.utf8) }
            return Data(#"{"announcements":[{"secCode":"002815","orgId":"sample","adjunctUrl":"finalpage/2026-10-10/test.PDF","announcementTitle":"<em>年报</em>"},{"secCode":"002815","orgId":"other","adjunctUrl":"finalpage/2026-10-10/other.PDF","announcementTitle":"其他"},{"secCode":"002815","orgId":"sample","adjunctUrl":"https://example.invalid/bad.pdf","announcementTitle":"站外"}]}"#.utf8)
        }
        XCTAssertEqual(response["items"]?.arrayValue?.count,1)
        XCTAssertEqual(response["financials"]?.arrayValue?.first?["title"],.text("年报"))
    }

    func testMarketScopeAndDates() throws {
        let date = try Date("2026-11-27T00:00:00+08:00",strategy:.iso8601)
        let input = try XCTUnwrap(CompanyQuery("/api/market/company/profile?symbol=sz002815",at:date))
        let row: JSONValue = .object(["SECUCODE":.text("002815.SZ"),"NOTICE_DATE":.text("2026-11-27"),
                                     "REPORT_DATE":.text("2026-09-30"),"REPORT_DATE_NAME":.text("三季报"),"EPSJB":.text("1.25")])
        var future = try XCTUnwrap(row.objectValue)
        future["NOTICE_DATE"] = .text("2026-11-28")
        future["REPORT_DATE_NAME"] = .text("其他")
        let results = input.financials([.object(future),row,row])
        XCTAssertEqual(results.arrayValue?.count,1)
        XCTAssertEqual(results.arrayValue?.first?["eps"],.number(1.25))
        let hongKong = try XCTUnwrap(CompanyQuery("/api/market/company/financials?symbol=0700.HK",at:date))
        XCTAssertEqual(hongKong.code,"00700.HK")
        XCTAssertEqual(hongKong.financials([row]),.array([]))
        XCTAssertThrowsError(try input.flow(.object(["code":.text("600519"),"market":.number(1)]),market:"0",ticker:"002815"))
        let flow = try input.flow(.object(["code":.text("002815"), "market":.number(0),
            "klines":.array([.text("2026-11-25,1,2,3,4,5,6,7,8,9,10"),.text("2026-11-28,1,2,3,4,5,6,7,8,9,10")])]),
            market:"0",ticker:"002815")
        XCTAssertEqual(flow.arrayValue?.count,1)
        XCTAssertEqual(flow.arrayValue?.first?["ratios"]?["large"],.number(9))
        XCTAssertEqual(input.link(.text("https://eastmoney.com.invalid/a"),news:true),.null)
        XCTAssertEqual(input.link(.text("https://user@eastmoney.com/a"),news:true),.null)
        XCTAssertEqual(input.link(.text("http://finance.eastmoney.com/a#x"),news:true),.text("https://finance.eastmoney.com/a"))
    }

    func testCompanySectionsAndOfflineArchive() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try WorkspaceDatabase.prepare(in: folder)
        let workspace = NativeWorkspace(database: folder.appendingPathComponent("tracking.sqlite3"))
        let api = APIClient(clientID: UUID().uuidString.lowercased())

        let feed = NativeFeed(workspace: workspace) { request in
            guard let url = request.url, url.scheme == "https", request.value(forHTTPHeaderField:"Cookie") == nil else {
                throw APIError.invalidResponse
            }
            if url.path.contains("CompanySurvey") {
                return Data(#"{"jbzl":[{"SECUCODE":"002815.SZ","ORG_NAME":"样本","SECURITY_NAME_ABBR":"崇达技术"}]}"#.utf8)
            }
            if url.path.contains("ShareholderResearch") {
                return Data(#"{"gdrs":[{"SECUCODE":"002815.SZ","END_DATE":"2025-10-01","HOLDER_TOTAL_NUM":20}]}"#.utf8)
            }
            if url.path.contains("NewFinanceAnalysis") {
                return Data(#"{"data":[{"SECUCODE":"002815.SZ","REPORT_DATE":"2025-10-01","EPSJB":1.05,"REPORT_TYPE":"年报"}]}"#.utf8)
            }
            guard url.path.hasSuffix("/jsonp") else { throw APIError.offline }
            return Data(#"firewatch({"code":0,"result":{"cmsArticleWebOld":[{"title":"<em>崇达技术</em>动态","url":"https://finance.eastmoney.com/a","date":"2025-10-01"},{"title":"其他","url":"https://finance.eastmoney.com/b","date":"2025-10-01"}]}});"#.utf8)
        }
        await api.useWorkspace(workspace,feed:feed)
        let path = "/api/market/company/", suffix = "?symbol=sz002815"
        let holders: HolderCountsDTO = try await api.requestCodable(path+"holders"+suffix)
        XCTAssertEqual(holders.counts.count,1)
        XCTAssertTrue(holders.institutionalHistory.isEmpty)
        let news = try await api.request(path+"news"+suffix)
        XCTAssertEqual(news["items"]?.arrayValue?.count,1)
        XCTAssertEqual(news["items"]?.arrayValue?.first?["title"],.text("崇达技术动态"))
        let financials = try await api.request(path+"financials"+suffix)
        XCTAssertEqual(financials["items"]?.arrayValue?.first?["eps"],.number(1.05))
        await api.useWorkspace(workspace,feed:NativeFeed(workspace:workspace) { _ in throw APIError.offline })
        let stale = try await api.request(path+"financials"+suffix)
        XCTAssertEqual(stale["items"],financials["items"])
        XCTAssertEqual(stale["stale"],.bool(true))
        XCTAssertNotNil(stale["cached_at"]?.stringValue)
    }
}
