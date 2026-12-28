import SwiftUI
import XCTest
@testable import FireWatch

@MainActor
final class NativeBriefTests: XCTestCase {
    func testExchangeRequiresAllHolidayGroups() throws {
        let names = ["元旦","春节","清明节","劳动节","端午节","中秋节","国庆节"]
        let rows = names.enumerated().map { i,label in
            "<tr><td><b>\(label)</b></td><td>\(i+1)月1日（周一）至\(i+1)月2日（周二）休市。</td></tr>"
        }
        let html = "<strong>2027年休市安排</strong>\n<table>\n"+rows.joined()+"</table>"
        let parsed = try ExchangeCalendar.parse(Data(html.utf8))
        XCTAssertEqual(parsed.year,"2027")
        XCTAssertEqual(parsed.days.count,14)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:directory) }
        let url = directory.appendingPathComponent("sse-2027.notice")
        try Data(html.utf8).write(to:url)
        var restored = [String]()
        try ExchangeCalendar.restore(from:directory) { restored = $0.days }
        XCTAssertEqual(restored,parsed.days)
        try Data(html.replacingOccurrences(of:"2027年",with:"2028年").utf8).write(to:url)
        XCTAssertThrowsError(try ExchangeCalendar.restore(from:directory) { _ in XCTFail("错年缓存被采用") })
        for broken in [html.replacingOccurrences(of:"国庆节",with:"节日"),
                       html.replacingOccurrences(of:"2月2日",with:"2月31日"),
                       html.replacingOccurrences(of:"1月2日",with:"2月2日")] {
            XCTAssertThrowsError(try ExchangeCalendar.parse(Data(broken.utf8)))
        }
    }

    func testStoreSavesCorrectKindAndClearsPreviousAccount() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        try WorkspaceDatabase.prepare(in:folder)
        let workspace = NativeWorkspace(database:folder.appendingPathComponent("tracking.sqlite3"))
        let api = APIClient(clientID:UUID().uuidString.lowercased())

        await api.useWorkspace(workspace,feed:NativeFeed(workspace:workspace) { _ in
            XCTFail("Daily prices disabled")
            throw APIError.offline
        })
        let store = ResearchDataStore(apiProvider:{api})
        await store.loadBriefs(market:.CN,account:"test")
        await store.generateBrief(kind:"post",market:.CN,account:"test",boards:[],watch:["sh600017"],daily:false,useModel:false,planDay:nil)
        XCTAssertNil(store.error)
        let item = try XCTUnwrap(store.briefs.first)
        XCTAssertEqual(item.kind,"post")
        await store.openBrief(id:item.id,account:"test")
        XCTAssertNil(store.error)
        let report = try XCTUnwrap(store.briefDetail)
        XCTAssertEqual(report.observations.first?.aligned,false)
        XCTAssertEqual(report.comparison?.status,"missing_plan")
        XCTAssertNil(report.conditions)
        await store.loadBriefs(market:.CN,account:"other")
        XCTAssertTrue(store.briefs.isEmpty)
        XCTAssertNil(store.briefDetail)
        await store.openBrief(id:item.id,account:"other")
        XCTAssertNotNil(store.error)
        XCTAssertNil(store.briefDetail)
    }

    func testPlanComparisonAndPrivacy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        try WorkspaceDatabase.prepare(in:folder)
        let db = try WorkspaceDatabase(file:folder.appendingPathComponent("tracking.sqlite3"),write:true)
        let scope = [UUID().uuidString.lowercased(),"test"]
        let morning = try Date("2026-06-10T08:00:00+08:00",strategy:.iso8601)
        let evening = morning.addingTimeInterval(8*3600)
        let id = "sh600017", other = "sz000001"
        func make(_ kind:String) throws -> NativeBrief {
            try NativeBrief(.object(["market":.text("CN"),"watch":.array([.text(id)]),"kind":.text(kind)]),now:morning)
        }
        let pre = try make("pre"), post = try make("post")
        XCTAssertEqual(pre.target,"2026-06-10")
        let initial = try pre.snapshot(db,scope:scope,day:nil)
        let old: NativeBrief.Row = ["date":.text("2026-06-09"),"close":.number(10),"range_high":.number(11),
                                    "range_low":.number(8),"volume_threshold":.number(200)]
        let plan = try pre.compile(initial,metrics:[pre.anchor:old,id:old],now:morning)
        let stored = try pre.save(.object(plan),against:initial,db:db,scope:scope)
        func decode(_ row:JSONValue) throws -> BriefDetailDTO {
            try JSONDecoder().decode(BriefDetailDTO.self,from:JSONEncoder().encode(row))
        }
        XCTAssertEqual(try decode(stored).conditions?.first?.threshold?.double,11)
        let snapshot = try post.snapshot(db,scope:scope,day:pre.target)
        XCTAssertEqual(snapshot["plan"]?["id"],stored["id"])
        let current: NativeBrief.Row = ["date":.text("2026-06-10"),"close":.number(12),"volume":.number(200)]
        let report = try post.compile(snapshot,metrics:[pre.anchor:current,id:current],now:evening)
        let checks = try XCTUnwrap(decode(.object(report)).comparison?.checks)
        XCTAssertEqual(checks.map(\.status),["triggered","follow","triggered"])
        for scheme in [ColorScheme.light,.dark] {
            let view = NSHostingView(rootView: ConditionsTableView(conditions:checks).environment(\.colorScheme,scheme))
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(view.fittingSize.height,100)
        }
        let missing = try post.compile(snapshot,metrics:[pre.anchor:current,id:old],now:evening)
        XCTAssertEqual(try decode(.object(missing)).comparison?.checks.map(\.status),Array(repeating:"unverified",count:3))
        var privateInput = try XCTUnwrap(snapshot.objectValue)
        privateInput["wallets"] = .array([.object(["currency":.text("CNY"),"cash":.number(15432),"net_contributions":.number(30000)])])
        privateInput["positions"] = .array([.object(["symbol":.text(other),"quantity":.number(2),"basis":.number(3000)])])
        let partial = try post.compile(.object(privateInput),metrics:[post.anchor:current,id:current],now:evening)
        XCTAssertEqual(partial["wallets"]?.arrayValue?.first?["equity"],.null)
        let full = try post.compile(.object(privateInput),metrics:[post.anchor:current,id:current,other:current],now:evening)
        let material = try XCTUnwrap(post.publicMaterial(full))
        XCTAssertEqual(material["market"]?.arrayValue?.count,1)
        XCTAssertNil(material["market"]?.arrayValue?.first?["held"])
        XCTAssertFalse(String(decoding:try JSONEncoder().encode(material),as:UTF8.self).contains(other))
        XCTAssertThrowsError(try post.save(.object(full),against:.object(privateInput),db:db,scope:scope))
    }

    func testScheduleRunsOnceAndRejectsLateOrDisabledJobs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        try WorkspaceDatabase.prepare(in:folder)
        let workspace = NativeWorkspace(database:folder.appendingPathComponent("tracking.sqlite3"))
        let worker = NativeStation(workspace:workspace,feed:NativeFeed(workspace:workspace))
        let db = try WorkspaceDatabase(file:workspace.database,write:true)
        let scope = [UUID().uuidString.lowercased(),"test"]
        let morning = try Date("2026-06-10T08:45:00+08:00",strategy:.iso8601)
        func schedule(_ enabled: Bool) throws {
            _ = try NativeSchedule.station(.object(["enabled":.bool(enabled),"pre":.text("08:45"),"post":.text("15:30")]),
                                           db:db,scope:scope,now:morning)
        }
        try schedule(true)
        XCTAssertNil(try worker.claim(at:morning.addingTimeInterval(-1)))
        let first = try XCTUnwrap(worker.claim(at:morning))
        XCTAssertNil(try worker.claim(at:morning))
        let next = try XCTUnwrap(worker.claim(at:morning.addingTimeInterval(120)))
        let metrics: [String:NativeBrief.Row] = [first.brief.anchor:["date":.text("2026-06-09")]]
        XCTAssertFalse(try worker.finish(first,metrics:metrics,at:morning.addingTimeInterval(121)))
        XCTAssertTrue(try worker.finish(next,metrics:metrics,at:morning.addingTimeInterval(121)))
        XCTAssertFalse(try worker.finish(next,metrics:metrics,at:morning.addingTimeInterval(122)))
        XCTAssertNil(try worker.claim(at:morning.addingTimeInterval(240)))
        let afternoon = morning.addingTimeInterval(7*3600)
        let stale = try XCTUnwrap(worker.claim(at:afternoon))
        XCTAssertFalse(try worker.finish(stale,metrics:metrics,at:afternoon))
        let retry = try XCTUnwrap(worker.claim(at:afternoon.addingTimeInterval(91)))
        try schedule(false)
        XCTAssertFalse(try worker.finish(retry,metrics:[first.brief.anchor:["date":.text("2026-06-10")]],at:afternoon.addingTimeInterval(92)))
        let reports = try db.rows("SELECT kind,origin FROM station_reports")
        XCTAssertEqual(reports,[["kind":.text("pre"),"origin":.text("scheduled")]])
    }
}
