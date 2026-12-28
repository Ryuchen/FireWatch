import Foundation

enum DecisionScan: Sendable {
    case claim(DecisionRef, force: Bool)
    case finish(DecisionClaim, [DecisionObservation])
}

extension NativeDecision {
    func scan(_ action: DecisionScan) throws -> JSONValue {
        let seconds = Int(now.timeIntervalSince1970)
        switch action {
        case .claim(let ref, let force):
            let args = scope + [ref.id,String(ref.revision)]
            guard let version = try db.rows("""
                SELECT published FROM decision_versions v JOIN decisions d USING(client,account,id,revision)
                WHERE client=? AND account=? AND id=? AND revision=? AND archived IS NULL
                """,args).first, let publication = try? ResearchDataset.time(version["published"]) else { return .null }
            let lease = UUID().uuidString
            guard let row = try db.rows("""
                UPDATE decision_scans SET lease=?,retry_at=?
                WHERE client=? AND account=? AND id=? AND revision=? AND (retry_at<=? OR (lease='' AND ?='1'))
                RETURNING cursor
                """,[lease,String(seconds+180)] + args + [String(seconds),force ? "1" : "0"]).first else { return .null }
            let plan = try document(ref)
            let start = plan.day(publication), today = plan.day(now)
            let end = plan.expires.isEmpty ? plan.due : plan.expires
            var dates = Set<String>(), gaps = Set<String>()
            var cursor = row["cursor"]?.stringValue
            if plan.monitorsMarket {
                let calendar = try DecisionDay()
                if !plan.closeAbove.isEmpty || plan.volumeBreakout || plan.weightLimit != nil {
                    var close = try PortfolioHistory.parseDay(cursor ?? start).addingTimeInterval(54000)
                    if cursor != nil || close <= publication { close.addTimeInterval(86400) }
                    while close <= now && dates.count < 45 {
                        let day = plan.day(close)
                        guard day <= end else { break }
                        let phase = calendar.phase(close)
                        if phase == .unknown { gaps.insert(day); break }
                        if phase == .post { dates.insert(day) }
                        cursor = day
                        close.addTimeInterval(86400)
                    }
                }
                for item in try db.rows("""
                    SELECT day,rule FROM decision_checks WHERE client=? AND account=? AND id=? AND revision=? AND status=?
                    """,args + [DecisionCheck.Status.unknown.rawValue]) {
                    guard let day = item["day"]?.stringValue else { continue }
                    if item["rule"] == .text("calendar") { gaps.insert(day) }
                    else if item["rule"] != .text("disclosure") { dates.insert(day) }
                }
            }
            var balances = [String:DecisionBalance]()
            if plan.weightLimit != nil {
                for day in dates { balances[day] = try balance(at: day + "T15:00:00+08:00") }
            }
            var disclosures = plan.announcements
            if disclosures && today > end,
               let final = try db.rows("""
                   SELECT checked FROM decision_checks WHERE client=? AND account=? AND id=? AND revision=?
                     AND rule='disclosure' AND status=?
                   """,args + [DecisionCheck.Status.clear.rawValue]).first,
               let time = try? ResearchDataset.time(final["checked"]), plan.day(time) > end {
                disclosures = false
            }
            let claim = DecisionClaim(ref: ref,lease: lease,plan: plan,start: start,cursor: cursor,days: dates.sorted(),
                gaps: gaps.sorted(),balances: balances,due: !plan.due.isEmpty && plan.due <= today,
                expired: !plan.expires.isEmpty && plan.expires < today,
                disclosures: disclosures)
            return try .encoding(claim)
        case .finish(let claim, let observations):
            let args = scope + [claim.ref.id,String(claim.ref.revision)]
            let plan = claim.plan
            let today = plan.day(now)
            let end = plan.expires.isEmpty ? plan.due : plan.expires
            let next = claim.days.count >= 45 && claim.cursor != nil && (claim.cursor ?? "") < min(today,end) ? 30 : 900
            try db.rows("""
                UPDATE decision_scans SET lease='',retry_at=?,cursor=NULLIF(?,'')
                WHERE client=? AND account=? AND id=? AND revision=? AND lease=? AND retry_at>? AND EXISTS(
                    SELECT 1 FROM decisions d WHERE (d.client,d.account,d.id,d.revision)=
                    (decision_scans.client,decision_scans.account,decision_scans.id,decision_scans.revision) AND d.archived IS NULL)
                """,[String(seconds+next),claim.cursor ?? ""] + args + [claim.lease,String(seconds)])
            guard db.changes == 1 else { return .bool(false) }
            var changed = false
            for result in observations {
                try db.rows("""
                    INSERT INTO decision_checks(client,account,id,revision,rule,day,status,detail,first_at,checked)
                    VALUES(?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(client,account,id,revision,rule,day) DO UPDATE SET
                    status=excluded.status,detail=excluded.detail,checked=excluded.checked,acknowledged=NULL,snooze=NULL,
                    history=json_insert(history,'$[#]',json_object('at',checked,'action',status,'detail',detail))
                    WHERE (status=? OR rule='disclosure') AND status!=excluded.status
                    """,args + [result.rule,result.day,result.status.rawValue,result.detail,stamp,stamp,DecisionCheck.Status.unknown.rawValue])
                if db.changes > 0 { changed = true }
                else if result.rule == "disclosure" || result.status == .unknown {
                    try db.rows("""
                        UPDATE decision_checks SET checked=?,detail=?
                        WHERE client=? AND account=? AND id=? AND revision=? AND rule=? AND day=? AND status=?
                        """,[stamp,result.detail] + args + [result.rule,result.day,result.status.rawValue])
                    if db.changes > 0 { changed = true }
                }
            }
            return .bool(changed)
        }
    }

    private func balance(at cutoff: String) throws -> DecisionBalance? {
        // Roll back later cash flows and fills from the same snapshot, including any post-close changes.
        let args = scope + [cutoff]
        let rows = try db.rows("""
            SELECT cash - coalesce((SELECT sum(delta) FROM paper_transfers
               WHERE client=?1 AND account=?2 AND currency='CNY' AND julianday(created_at)>julianday(?3)),0)
               - coalesce((SELECT sum(CASE side WHEN 'buy' THEN -amount ELSE amount END - fee) FROM paper_fills
               WHERE client=?1 AND account=?2 AND currency='CNY' AND julianday(filled_at)>julianday(?3)),0) AS cash
            FROM paper_wallets WHERE client=?1 AND account=?2 AND currency='CNY'
            AND NOT EXISTS(SELECT 1 FROM paper_fills WHERE client=?1 AND account=?2 AND currency='CNY' AND julianday(filled_at) IS NULL)
            AND NOT EXISTS(SELECT 1 FROM paper_transfers WHERE client=?1 AND account=?2 AND currency='CNY' AND julianday(created_at) IS NULL)
            """,args)
        guard let cash = rows.first?["cash"]?.intValue, cash >= 0 else { return nil }
        var positions = [String:Int]()
        for row in try db.rows("""
            SELECT symbol,sum(quantity) AS quantity FROM (
              SELECT symbol,quantity FROM paper_positions WHERE client=?1 AND account=?2 AND currency='CNY'
              UNION ALL
              SELECT symbol,CASE side WHEN 'buy' THEN -quantity ELSE quantity END FROM paper_fills
                WHERE client=?1 AND account=?2 AND currency='CNY' AND julianday(filled_at)>julianday(?3))
            GROUP BY symbol HAVING sum(quantity)<>0
            """,args) {
            guard let symbol = row["symbol"]?.stringValue, let quantity = row["quantity"]?.intValue, quantity > 0 else { return nil }
            positions[symbol] = quantity
        }
        return DecisionBalance(cash:cash, positions:positions)
    }
}
