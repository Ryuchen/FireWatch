import Foundation

struct NativeDecision {
    typealias Row = [String: JSONValue]
    let db: WorkspaceDatabase
    let scope: [String]
    var now = Date()
    var quotes: [String:Quote] = [:]
    var reports: [String:String] = [:]
    var stamp: String { now.ISO8601Format(.init(includingFractionalSeconds: true)) }
    static let invalid = APIError.http(status: 422, detail: "请核对档案版本、标的、来源和必填内容。")
    static let missing = APIError.http(status: 404, detail: "找不到本账户的档案或原记录。")
    static let conflict = APIError.http(status: 409, detail: "记录已变化，请核对当前版本后重试。")
    static func json(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    func execute(write: Bool, body: JSONValue?) throws -> JSONValue {
        if !write { return try list() }
        guard let body else { throw Self.invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(body)
        guard data.count <= 512_000, let request = try? JSONDecoder().decode(DecisionRequest.self, from: data),
              let digest = PortfolioHistory.digest(data).stringValue else { throw Self.invalid }
        let key = scope + [request.request.uuidString]
        if let receipt = try db.rows("SELECT digest,result FROM decision_receipts WHERE client=? AND account=? AND request=?", key).first {
            guard receipt["digest"] == .text(digest) else { throw Self.conflict }
            return try NativeWorkspace.decode(receipt["result"])
        }
        let result = try apply(request.operation)
        try db.rows("INSERT INTO decision_receipts VALUES(?,?,?,?,?)", key + [digest, try Self.json(result)])
        return try .encoding(result)
    }

    func document(_ ref: DecisionRef) throws -> DecisionPlan {
        guard let row = try db.rows("SELECT document FROM decision_versions WHERE client=? AND account=? AND id=? AND revision=?",
                                    scope + [ref.id,String(ref.revision)]).first else { throw Self.missing }
        return try NativeWorkspace.decode(row["document"]).decoded(DecisionPlan.self)
    }

    private func apply(_ edit: DecisionEdit) throws -> DecisionRef {
        switch edit {
        case .lock(let ref, let trial):
            try lock(ref,trial:trial)
            return ref
        case .save(let id, let edit, let base, var plan, let publish):
            guard id.wholeMatch(of: NativeWorkspace.uuidV4) != nil, (0...Int(Int32.max)).contains(edit),
                  (0...edit).contains(base) else { throw Self.invalid }
            plan.symbol = try MarketSymbol.normalize(plan.symbol)
            try plan.validate(publish: publish, previous: base, now: now)
            if publish && plan.action.needsBudget {
                let computed = try preview(plan)
                if let estimate = plan.projection, estimate != computed {
                    throw APIError.http(status:422,detail:"报价、预算或持仓已有变化，请重新预览。")
                }
                plan.projection = computed
            } else { plan.projection = nil }
            let args = scope + [id]
            let existing = try db.rows("SELECT symbol,edit,revision,archived,draft FROM decisions WHERE client=? AND account=? AND id=?", args).first
            if let existing {
                guard existing["symbol"] == .text(plan.symbol), existing["edit"]?.intValue == edit,
                      existing["revision"]?.intValue == base, existing["archived"] == .null else { throw Self.conflict }
            } else {
                guard edit == 0 && base == 0 else { throw Self.missing }
                try db.rows("INSERT INTO decisions(client,account,id,symbol,created,updated,edit) VALUES(?,?,?,?,?,?,0)",
                            args + [plan.symbol,stamp,stamp])
            }
            let ref = DecisionRef(id: id, revision: base + (publish ? 1 : 0))
            var previous = base == 0 ? [] : try document(DecisionRef(id: id, revision: base)).evidence
            if let raw = existing?["draft"], raw != .null {
                previous += try NativeWorkspace.decode(raw).decoded(DecisionPlan.self).evidence
            }
            for index in plan.evidence.indices {
                var item = plan.evidence[index]
                if !previous.contains(item) {
                    item.saved = stamp
                    try verifySource(&item, symbol: plan.symbol)
                }
                if item.source == .lesson {
                    guard let key = item.key,
                          let row = try db.rows("""
                            SELECT r.id,r.revision,r.document FROM decision_reviews r
                            WHERE r.client=? AND r.account=? AND r.review=? AND r.rowid=(
                              SELECT MAX(rowid) FROM decision_reviews WHERE client=r.client AND account=r.account
                                AND id=r.id AND revision=r.revision)
                            """,scope + [key]).first,
                          let file = row["id"]?.stringValue, let version = row["revision"]?.intValue,
                          let lesson = try NativeWorkspace.decode(row["document"]).decoded(DecisionReview.self)
                            .evidence(for: document(.init(id:file,revision:version))) else {
                        throw APIError.http(status:422,detail:"引用的经验已失效、已更新或不在本账户，请移除后重新选择。")
                    }
                    var original = lesson
                    original.saved = item.saved
                    guard original == item else { throw Self.invalid }
                }
                plan.evidence[index] = item
            }
            let value = try Self.json(plan)
            if publish {
                try db.rows("INSERT INTO decision_versions VALUES(?,?,?,?,?,?)",args + [String(ref.revision),stamp,value])
                for item in plan.evidence where item.source == .brief {
                    guard let report = item.key?.split(separator: "/").first else { throw Self.invalid }
                    try attach(ref,kind:.brief,target:String(report),origin:"condition")
                }
                try db.rows("INSERT INTO decision_scans(client,account,id,revision,lease,retry_at) VALUES(?,?,?,?,'',0)",args + [String(ref.revision)])
            }
            try db.rows("""
                UPDATE decisions SET edit=edit+1,updated=?,draft=NULLIF(?,''),revision=? WHERE client=? AND account=? AND id=?
                """, [stamp,publish ? "" : value,String(ref.revision)] + args)
            return ref
        case .archive(let id, let edit, let closed):
            let row = try db.rows("""
                UPDATE decisions SET archived=NULLIF(?,''),edit=edit+1,updated=?,
                    archive_events=json_insert(archive_events,'$[#]',json_object('at',?2,'revision',revision,
                        'text',CASE WHEN archived IS NULL THEN '归档' ELSE '重新研究' END))
                WHERE client=? AND account=? AND id=? AND edit=?
                    AND (archived IS NULL)=CAST(? AS INTEGER)
                RETURNING revision,draft
                """,
                [closed ? stamp : "",stamp] + scope + [id,String(edit),closed ? "1" : "0"])
            guard let revision = row.first?["revision"]?.intValue else { throw Self.conflict }
            let ref = DecisionRef(id:id,revision:revision)
            if !closed, revision > 0, row.first?["draft"] == .null {
                var draft = try document(ref)
                draft.change = ""
                draft.projection = nil
                try db.rows("UPDATE decisions SET draft=? WHERE client=? AND account=? AND id=?", [try Self.json(draft)] + scope + [id])
            }
            return ref
        case .review(let ref, var review):
            let plan = try document(ref)
            guard !review.result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  [review.result,review.difference,review.lesson,review.applies,review.exception,review.pending].allSatisfy({ $0.count <= 4000 }) else {
                throw APIError.http(status: 422, detail: "请填写复盘结果，每项最多 4000 字。")
            }
            let args = scope + [ref.id,String(ref.revision)]
            if let original = review.correction {
                guard try db.rows("SELECT review FROM decision_reviews WHERE client=? AND account=? AND id=? AND revision=? ORDER BY rowid DESC LIMIT 1",
                                  args).first?["review"] == .text(original.uuidString) else { throw Self.conflict }
            }
            review.created = stamp
            review.revision = ref.revision
            try recordComparison(ref, plan: plan, review: &review)
            try db.rows("INSERT INTO decision_reviews VALUES(?,?,?,?,?,?,?)",args + [review.id.uuidString,stamp,try Self.json(review)])
            return ref
        case .attach(let ref, let kind, let target):
            try attach(ref,kind: kind,target: target,origin: "manual")
            return ref
        case .detach(let ref, let seq, let reason):
            guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 500 else { throw Self.invalid }
            try db.rows("""
                UPDATE decision_links SET removed=?,reason=? WHERE client=? AND account=? AND id=? AND revision=? AND seq=? AND removed IS NULL
                """, [stamp,reason] + scope + [ref.id,String(ref.revision),String(seq)])
            guard db.changes == 1 else { throw Self.conflict }
            return ref
        case .reminder(let ref, let rule, let day, let checked, let later):
            try db.rows("""
                UPDATE decision_checks SET acknowledged=NULLIF(?,''),snooze=NULLIF(?, ''),
                    history=json_insert(history,'$[#]',json_object('at',?,'action',?))
                WHERE client=? AND account=? AND id=? AND revision=? AND rule=? AND day=? AND checked=?
                  AND acknowledged IS NULL AND status<>? AND EXISTS(
                    SELECT 1 FROM decisions d WHERE (d.client,d.account,d.id,d.revision)=
                    (decision_checks.client,decision_checks.account,decision_checks.id,decision_checks.revision) AND d.archived IS NULL)
                """, [later ? "" : stamp,later ? String(Int(now.timeIntervalSince1970)+3600) : "",stamp,later ? "稍后" : "确认"]
                    + scope + [ref.id,String(ref.revision),rule,day,checked,DecisionCheck.Status.clear.rawValue])
            guard db.changes == 1 else { throw Self.conflict }
            return ref
        }
    }

    private func list() throws -> JSONValue {
        var files = try db.rows("SELECT * FROM decisions WHERE client=? AND account=? ORDER BY updated DESC,rowid DESC",scope)
        let versions = try db.rows("SELECT * FROM decision_versions WHERE client=? AND account=? ORDER BY revision DESC",scope)
        let reviews = try db.rows("SELECT id,document FROM decision_reviews WHERE client=? AND account=? ORDER BY rowid DESC",scope)
        let checks = try db.rows("SELECT * FROM decision_checks WHERE client=? AND account=? ORDER BY day DESC,checked DESC",scope)
        let rows = try links()
        let trials = try experiments()
        func groups(_ rows: [Row]) -> [String:[Row]] { Dictionary(grouping: rows) { $0["id"]?.stringValue ?? "" } }
        let allVersions = groups(versions), allReviews = groups(reviews), allChecks = groups(checks), allLinks = groups(rows)
        for index in files.indices {
            guard let id = files[index]["id"]?.stringValue else { throw APIError.invalidResponse }
            files[index]["experiments"] = try .encoding(trials[id] ?? [])
            files[index]["archiveEvents"] = try NativeWorkspace.decode(files[index].removeValue(forKey:"archive_events"))
            if files[index]["draft"] != .null { files[index]["draft"] = try NativeWorkspace.decode(files[index]["draft"]) }
            files[index]["versions"] = .array(try (allVersions[id] ?? []).map { row in
                var version = row
                version["document"] = try NativeWorkspace.decode(row["document"])
                return .object(version)
            })
            files[index]["reviews"] = .array(try (allReviews[id] ?? []).map { try NativeWorkspace.decode($0["document"]) })
            files[index]["checks"] = .array((allChecks[id] ?? []).map(JSONValue.object))
            files[index]["links"] = .array((allLinks[id] ?? []).map(JSONValue.object))
        }
        return .array(files.map(JSONValue.object))
    }
}
