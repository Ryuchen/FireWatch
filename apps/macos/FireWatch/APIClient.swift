import Foundation
import os

enum APIError: Error, Equatable {
    case offline
    case unauthorized
    case http(status: Int, detail: String?)
    case invalidResponse

    var message: String {
        switch self {
        case .offline: return "暂时无法取得所需数据，请检查网络和本机数据。"
        case .unauthorized: return "登录已失效，请重新登录。"
        case .http(let status, let detail):
            if let detail, !detail.isEmpty { return detail }
            switch status {
            case 400: return "请求内容无效，请检查后重试。"
            case 403: return "当前账户没有执行此操作的权限。"
            case 404: return "没有找到对应的数据或记录。"
            case 409: return "当前数据已有更新，请刷新后重试。"
            case 422: return "提交内容未通过校验，请检查输入。"
            case 429: return "请求过于频繁，请稍后重试。"
            default: return "暂时无法完成操作，请稍后重试。"
            }
        case .invalidResponse: return "收到无法识别的数据，请检查数据格式和版本。"
        }
    }
}

actor APIClient {
    private(set) var workspace: NativeWorkspace?

    var nativeFeed: NativeFeed? { feed }
    private var feed: NativeFeed?
    private var experiments = [String:(id:UUID,job:EvolutionJob,task:Task<JSONValue,Error>)]()
    private(set) var reports: NativeReports?

    func useWorkspace(_ workspace: NativeWorkspace, reports: NativeReports? = nil, feed: NativeFeed? = nil) {
        if let current = self.workspace, current.database != workspace.database { cancelExperiments(); localToken = nil }
        self.feed = feed
        self.workspace = workspace
        self.reports = reports
    }

    func searchReports(query: String, institution: String, limit: Int, offset: Int) async throws -> JSONValue {
        if let reports {
            return try await reports.search(query: query, institution: institution, limit: limit, offset: offset)
        }
        throw APIError.http(status: 503, detail: "研报索引尚未载入。")
    }

    private(set) var clientID: String
    final class Session: Sendable {
        fileprivate let token = OSAllocatedUnfairLock<String?>(initialState: nil)
    }
    private let session: Session
    private var localToken: String? {
        get { session.token.withLock { $0 } }
        set { session.token.withLock { $0 = newValue } }
    }
    typealias Handler = @Sendable (String, String, JSONValue?, String?) async throws -> Data
    private let handler: Handler?

    init(clientID: String, session: Session = Session(), handler: Handler? = nil) {
        self.clientID = clientID
        self.session = session
        self.handler = handler
    }

    func cachedQuotes(_ symbols: Set<String>) throws -> [Quote] {
        try workspace?.cachedQuotes(symbols) ?? []
    }

    func updateClientID(_ value: String) {
        if value != clientID { cancelExperiments() }
        clientID = value
    }

    func request(_ path: String, method: String = "GET", body: JSONValue? = nil,
                 account: String? = nil) async throws -> JSONValue {
        let data = try await execute(path, method: method, body: body, account: account)
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw APIError.invalidResponse
        }
    }

    func requestCodable<T: Decodable>(_ path: String, method: String = "GET", body: JSONValue? = nil,
                                       account: String? = nil) async throws -> T {
        let data = try await execute(path, method: method, body: body, account: account)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.invalidResponse
        }
    }

    private func execute(_ path: String, method: String, body: JSONValue?, account: String?) async throws -> Data {
        if let handler { return try await handler(path, method, body, account) }
        if method == "POST", path == "/api/identity/logout" { cancelExperiments() }
        let rotate = method == "PUT" && path == "/api/identity/password"
        if let workspace, rotate || (method == "POST" && ["/api/identity/login", "/api/identity/register"].contains(path)) {
            if rotate { cancelExperiments() }
            let register = path == "/api/identity/register"
            let owner = clientID, previous = localToken
            let token = try await Task.detached(priority: .userInitiated) {
                if rotate { return try workspace.changePassword(body, client: owner, token: previous) }
                return try workspace.authenticate(body, register: register)
            }.value
            guard owner == clientID, localToken == previous, self.workspace?.database == workspace.database else {
                throw APIError.unauthorized
            }
            localToken = token
            return try JSONEncoder().encode(JSONValue.object(["ok": .bool(true), "session": .text(token)]))
        }
        if path == "/api/research/screening",method == "POST", let body,let question = body["question"]?.stringValue {
            let origin = clientID,token = localToken
            let refs = try await reports?.references(question) ?? []
            guard origin == clientID,token == localToken else { throw APIError.unauthorized }
            return try JSONEncoder().encode(ResearchDataset.evaluate(body,refs:refs))
        }
        if let reports, path == "/api/research-index/resolve", method == "POST" {
            return try await JSONEncoder().encode(reports.resolve(body))
        }
        if let workspace, path == "/api/agent/runtime", method == "GET" {
            let owner = try workspace.execute(.preferences,method:"GET",body:nil,account:nil,client:clientID,token:localToken)
            let models = try NativeModels(directory:workspace.database.deletingLastPathComponent(),owner:owner.stringValue)
            let agent = try workspace.execute(.agent(.read),method:"GET",body:nil,account:nil,client:clientID,token:localToken)
            let info = try models.summary()
            guard let item = info["providers"]?.arrayValue?.first(where:{ $0["id"] == info["active"] }),
                  let name = item["name"], let id = item["id"], let base = item["saved_url"] else { throw APIError.invalidResponse }
            guard let agentName = agent["name"],let revision = agent["revision"] else { throw APIError.invalidResponse }
            let snapshot = JSONValue.object(["name":agentName,"revision":revision])
            let route = models.current?.route(revision:models.current?.model.isEmpty == false ? revision:.null) ??
                .object(["provider":id,"model":.text(""),"base_url":base,"agent_revision":.null])
            return try JSONEncoder().encode(JSONValue.object(["agent":snapshot,"route":route,"provider_name":name]))
        }
        if let workspace, path == "/api/model-settings/models", method == "POST" {
            let owner = try workspace.execute(.preferences, method: "GET", body: nil, account: nil,
                                              client: clientID, token: localToken)
            let models = try NativeModels(directory: workspace.database.deletingLastPathComponent(), owner: owner.stringValue)
            return try await JSONEncoder().encode(models.discover(body))
        }
        if let workspace, (path == "/api/agent/skills" && method == "POST" ||
                           path.hasPrefix("/api/agent/skills/") && method == "PUT") {
            let origin = clientID, token = localToken
            guard body?.objectValue?.count == 1 else { throw NativeSkills.invalid }
            let action: NativeSkills
            if method == "PUT" {
                guard let id = path.split(separator: "/").last, case .bool(let enabled) = body?["enabled"] else {
                    throw NativeSkills.invalid
                }
                action = .enable(String(id), enabled)
            } else if let text = body?["text"]?.stringValue {
                action = .add(text, nil)
            } else if let link = body?["url"]?.stringValue {
                let (text, source) = try await NativeSkills.remote(link)
                guard clientID == origin, localToken == token else { throw APIError.unauthorized }
                action = .add(text, source)
            } else { throw NativeSkills.invalid }
            try Task.checkCancellation()
            return try JSONEncoder().encode(workspace.execute(.skills(action), method: method, body: nil,
                                                              account: account, client: origin, token: token))
        }
        if let workspace, method == "GET", path.hasPrefix("/api/research/backtest?") {
            return try JSONEncoder().encode(workspace.breakout(path))
        }
        if let workspace, method == "POST", path == "/api/research/quant/kronos-forecast" {
            let origin = clientID, token = localToken
            _ = try workspace.execute(.preferences, method: "GET", body: nil, account: nil, client: origin, token: token)
            let result = try await NativeKronos.shared.forecast(body)
            try Task.checkCancellation()
            guard clientID == origin, localToken == token, self.workspace?.database == workspace.database else {
                throw APIError.unauthorized
            }
            return try JSONEncoder().encode(result)
        }
        if workspace != nil, method == "POST", ["/api/research/quant/qtmath-risk", "/api/research/quant/qtmath-check"].contains(path) {
            return try JSONEncoder().encode(NativePerformance.risk(body, quick: path.hasSuffix("-check")))
        }
        if let workspace, method == "GET", path.hasPrefix("/api/market/calendar/") {
            return try JSONEncoder().encode(workspace.tradingCalendar(path))
        }
        if method == "GET", let feed {
            if let data = try await feed.marketInfo(path) { return try JSONEncoder().encode(data) }
        }
        if let feed, path.hasPrefix("/api/market/assets/") {
            let owner = clientID
            let result = try await feed.assets(path,method:method,body:body)
            try Task.checkCancellation()
            guard owner == clientID else { throw APIError.unauthorized }
            return try JSONEncoder().encode(result)
        }
        if let feed, let request = NativeObservatory(path,method:method) {
            let owner = clientID
            let result = try await feed.observe(request,body:body)
            try Task.checkCancellation()
            guard owner == clientID else { throw APIError.unauthorized }
            return try JSONEncoder().encode(result)
        }
        if method == "GET", let feed, let query = CompanyQuery(path) {
            if query.intel && !query.cn { throw APIError.http(status:422,detail:"扩展资讯当前仅支持 A 股。") }
            let value = try await feed.company(query)
            try Task.checkCancellation()
            return try JSONEncoder().encode(value)
        }
        if method == "GET", let workspace, let series = NativeSeries(path) {
            if let feed, series.address != nil || series.yahooAddress != nil {
                do {
                    let value = try await feed.series(series)
                    try Task.checkCancellation()
                    return try JSONEncoder().encode(value)
                } catch let error as APIError {
                    if case .http = error { throw error }
                } catch is URLError {
                    try Task.checkCancellation()
                } catch is DecodingError {
                    try Task.checkCancellation()
                }
            }
            if let cache = try series.cached(workspace, cutoff: Date()) {
                return try JSONEncoder().encode(cache)
            }
        }
        if let workspace, path == "/api/market/warehouse", method == "GET" {
            return try JSONEncoder().encode(workspace.warehouse())
        }
        if let workspace, path.hasPrefix("/api/research/portfolio-optimization/") {
            let input = body ?? .object([:])
            switch (method, String(path.dropFirst("/api/research/portfolio-optimization/".count))) {
            case ("GET","models"): return try JSONEncoder().encode(NativeWorkspace.resource("AllocationCatalog"))
            case ("POST","optimize"):
                let owner = clientID, token = localToken
                do {
                    let result = try await AllocationModel.optimize(input, workspace: workspace, feed: feed)
                    try Task.checkCancellation()
                    guard clientID == owner, token == localToken, self.workspace?.database == workspace.database else {
                        throw APIError.unauthorized
                    }
                    return try JSONEncoder().encode(result)
                } catch PortfolioHistory.Missing.market {
                    throw APIError.http(status: 400, detail: "缺少组合标的的前复权日线")
                }
            case ("POST","rebalance"):
                let target = try AllocationModel.weights(input["target_weights"])
                return try JSONEncoder().encode(AllocationModel.rebalance(input, target: target))
            case ("POST","stress"):
                let weights = try AllocationModel.weights(input["weights"], signed: true)
                return try JSONEncoder().encode(["results": AllocationModel.stress(weights, input["scenarios"])])
            default: break
            }
        }
        if let workspace, method == "POST", let request = PortfolioRequest(path) {
            let origin = clientID, token = localToken
            do {
                let (response, save) = try await request.execute(workspace, client: origin, account: account,
                    token: token, body: body ?? .object([:]), feed: feed)
                try Task.checkCancellation()
                guard clientID == origin, localToken == token, self.workspace?.database == workspace.database else {
                    throw APIError.unauthorized
                }
                if let save {
                    let stored = try workspace.execute(.portfolio(save), method: method, body: nil, account: account,
                                                       client: origin, token: token)
                    if case .saveStudy = save { return try JSONEncoder().encode(stored) }
                }
                return response
            } catch let missing as PortfolioHistory.Missing {
                try Task.checkCancellation()
                throw APIError.http(status: 422, detail: missing == .calendar ? "该年份没有交易日历" : "历史行情或基准数据不足")
            }
        }
        if let workspace, path == "/api/station/briefs", method == "POST", let body, body["market"]?.stringValue != nil {
            do {
                return try await brief(NativeBrief(body),workspace:workspace,account:account,expected:body["expected_runtime"])
            } catch PortfolioHistory.Missing.calendar {
                throw APIError.http(status:422,detail:"缺少已核验的交易日历。")
            }
        }
        var operation = workspace == nil ? nil : NativeWorkspace.Operation(path, method: method)
        if let workspace, case .strategy(.prepare(let strategy)) = operation {
            let origin = clientID, token = localToken
            do {
                let input = try workspace.execute(.strategy(.prepare(strategy)),method:"GET",body:nil,account:account,client:origin,token:token)
                if let existing = input["existing"] { return try JSONEncoder().encode(existing) }
                let payload = try await PaperStrategies.generate(input,workspace:workspace,feed:feed,partialPlan:true)
                try Task.checkCancellation()
                guard clientID == origin, localToken == token, self.workspace?.database == workspace.database else { throw APIError.unauthorized }
                operation = .strategy(.savePlan(strategy,input,payload))
            } catch let missing as PortfolioHistory.Missing {
                try Task.checkCancellation()
                guard clientID == origin, localToken == token, self.workspace?.database == workspace.database else { throw APIError.unauthorized }
                if missing == .market { operation = .strategy(.enqueue(strategy)) }
                else { throw APIError.http(status:422,detail:"缺少已核验的交易日历") }
            }
        }
        if let workspace, case .strategy(.quoteScope(let strategy,let id,let preview)) = operation {
            let origin = clientID, token = localToken
            let query = try workspace.execute(.strategy(.quoteScope(strategy,id,preview)), method: "GET", body: body,
                                              account: account, client: origin, token: token)
            guard let items = query.arrayValue else { return try JSONEncoder().encode(query) }
            var quotes = [String:Quote]()
            if let feed, !items.isEmpty {
                let pool = Set(items.compactMap(\.stringValue))
                do {
                    for quote in try await feed.quotes(pool) { quotes[quote.symbol] = quote }
                } catch {
                    try Task.checkCancellation()
                    throw APIError.http(status: 502, detail: "开盘行情暂不可用，请在执行窗口内重试。")
                }
            }
            try Task.checkCancellation()
            guard clientID == origin, localToken == token, self.workspace?.database == workspace.database else {
                throw APIError.unauthorized
            }
            let action = PaperStrategies.Action.match(strategy,id,preview,quotes)
            return try JSONEncoder().encode(workspace.execute(.strategy(action), method: preview ? "GET" : "POST",
                                                              body: body, account: account, client: origin, token: token))
        }
        if case .ledger(let request, _) = operation, case .audit = request.action, let workspace {
            let origin = clientID, token = localToken
            do {
                let audit = try LedgerAudit()
                let snapshot = try workspace.execute(.ledger(request,[:]), method: "GET", body:nil, account:account, client:origin, token:token)
                let bars = try await audit.bars(snapshot, workspace:workspace, feed:feed)
                try Task.checkCancellation()
                guard origin == clientID, token == localToken, workspace.database == self.workspace?.database else { throw APIError.unauthorized }
                let save = NativeLedger.Request(account:request.account,action:.save(audit,snapshot,bars))
                return try JSONEncoder().encode(workspace.execute(.ledger(save,[:]),method:"POST",body:nil,account:account,client:origin,token:token))
            } catch PortfolioHistory.Missing.calendar {
                throw APIError.http(status:422,detail:"缺少已核验的交易日历。")
            }
        }
        if case .decisions(let preview,_,_) = operation, method == "POST", let workspace {
            let origin = clientID, token = localToken
            var reports = [String:String]()
            if !preview, let request = try? body?.decoded(DecisionRequest.self), case .review(let ref,_) = request.operation {
                let runs = try workspace.execute(.reviewRuns(ref,request.request),method:"GET",body:nil,account:account,client:origin,token:token)
                for id in runs.arrayValue?.compactMap(\.stringValue) ?? [] {
                    try Task.checkCancellation()
                    reports[id] = try await DecisionComparison.replay(id,workspace:workspace,account:account,client:origin,token:token)
                }
            }
            let quotes = await feed?.recentQuotes(at:Date()) ?? [:]
            guard origin == clientID, token == localToken, workspace.database == self.workspace?.database else { throw APIError.unauthorized }
            try Task.checkCancellation()
            operation = .decisions(preview:preview,quotes:quotes,reports:reports)
        }
        if case .ledger(let request, _) = operation, let feed {
            let origin = clientID, token = localToken
            let quotes = await feed.recentQuotes(at: Date())
            guard origin == clientID, token == localToken else { throw APIError.unauthorized }
            operation = .ledger(request, quotes)
        }
        if let workspace, method == "POST", path.hasPrefix("/api/evolution/campaigns"),
           let response = try await experiment(path,body:body,account:account,workspace:workspace) {
            return try JSONEncoder().encode(response)
        }
        if let source = body?["quote_as_of"], source != .null, case .paper(.fill) = operation, workspace != nil {
            let symbol = try MarketSymbol.normalize(body?["symbol"]?.stringValue ?? "")
            let origin = clientID, token = localToken
            let quote = await feed?.reference(symbol, stamp: source.stringValue ?? "")
            guard clientID == origin, localToken == token else { throw APIError.unauthorized }
            operation = .paper(.fill(quote))
        }
        if let workspace, let action = operation {
            let result = try workspace.execute(action, method: method, body: body, account: account,
                                               client: clientID, token: localToken)
            if path == "/api/identity/logout" || (path == "/api/identity/session" && result["user"] == .null) {
                localToken = nil
            }
            return try JSONEncoder().encode(result)
        }
        guard workspace != nil else { throw APIError.offline }
        throw APIError.http(status: 501, detail: "本机暂未支持此操作。")
    }

    func array(_ path: String, account: String? = nil) async throws -> [JSONValue] {
        try await request(path, account: account).arrayValue ?? []
    }

    private func brief(_ brief: NativeBrief, workspace: NativeWorkspace, account: String?, expected: JSONValue?) async throws -> Data {
        let origin = clientID, token = localToken
        func verify() throws {
            try Task.checkCancellation()
            guard clientID == origin, localToken == token, self.workspace?.database == workspace.database else { throw APIError.unauthorized }
        }
        let route = try brief.model ? researchRoute() : nil
        if let expected, expected != .null, route?.route != expected { throw APIError.http(status:409,detail:"模型或助手配置已变更。") }
        func input(_ day: String?) throws -> JSONValue {
            try workspace.execute(.history(.briefInput(brief,day)),method:"GET",body:nil,account:account,client:origin,token:token)
        }
        _ = try input(nil)
        let anchor = try await brief.read(brief.anchor,feed:feed)
        try verify()
        let snapshot = try input(brief.target ?? anchor["date"]?.stringValue)
        let metrics = try await brief.collect(snapshot,index:anchor,feed:feed)
        try verify()
        var report = try brief.compile(snapshot,metrics:metrics,now:Date())
        if brief.model {
            if let route, let active = try researchRoute() {
                guard route.viewer == active.viewer, route.route == active.route, route.profile.key == active.profile.key else {
                    throw APIError.http(status:409,detail:"模型或助手配置已变更。")
                }
                let agent = try workspace.execute(.agent(.read),method:"GET",body:nil,account:nil,client:origin,token:token)
                guard active.route["agent_revision"] == agent["revision"] else { throw APIError.invalidResponse }
                if let publicRows = brief.publicMaterial(report) {
                    report["model"] = try await NativeBrief.summarize(publicRows,profile:active.profile,agent:agent)
                } else { report["model"] = .object(["status":.text("no_data")]) }
            } else { report["model"] = .object(["status":.text("unconfigured")]) }
        }
        try verify()
        report["generated_at"] = .text(Date().ISO8601Format(PortfolioHistory.stampFormat))
        let save = ResearchHistory.saveBrief(brief,snapshot,.object(report))
        return try JSONEncoder().encode(workspace.execute(.history(save),method:"POST",body:nil,account:account,client:origin,token:token))
    }

    func research(_ question: String, symbols: [String], history: [JSONValue], effort: String?,
                  deep:Bool = false, attachment:Data? = nil, snapshot:ResearchSnapshot? = nil,
                  challenge: DecisionChallenge? = nil, receive: @MainActor @Sendable (String) -> Void) async throws -> [JSONValue] {
        guard let workspace else { throw APIError.offline }
        let client = clientID, token = localToken
        func read(_ operation: NativeWorkspace.Operation) throws -> JSONValue {
            try workspace.execute(operation, method: "GET", body: nil, account: nil, client: client, token: token)
        }
        func checkSession() throws {
            try Task.checkCancellation()
            guard client == clientID, token == localToken, self.workspace?.database == workspace.database else {
                throw APIError.unauthorized
            }
            _ = try read(.preferences)
        }
        try checkSession()
        if let challenge {
            guard history.isEmpty, !deep, attachment == nil, snapshot == nil,
                  let route = try researchRoute(), route.route == challenge.route else {
                throw APIError.http(status: 409, detail: "研究范围或模型已变化，请重新核对后发送。")
            }
            let plan = try workspace.execute(.decisionVersion(challenge.ref), method: "GET", body: nil, account: challenge.account,
                                             client: client, token: token).decoded(DecisionPlan.self)
            let frame = try challenge.frame(plan: plan, agent: read(.agent(.read)))
            try Task.checkCancellation()
            do { try await route.profile.stream(frame, effort: effort, receive: receive) }
            catch {
                try Task.checkCancellation()
                if case APIError.http = error { throw error }
                throw APIError.http(status: 502, detail: "复核中断，已收到的内容不能作为依据。")
            }
            try checkSession()
            return challenge.records(plan)
        }
        guard let feed else { throw APIError.offline }
        let refs = try await reports?.references(question) ?? []
        try checkSession()
        let citations = NativeReports.citations(refs)
        if let attachment {
            guard snapshot == nil else { throw ResearchDataset.invalid }
            guard attachment.count <= 32*1024*1024,let file = try? JSONDecoder().decode(JSONValue.self,from:attachment) else {
                throw ResearchDataset.invalid
            }
            let payload:JSONValue = .object(["dataset":file,"question":.text(question),"plan":.object(["depth":.text(deep ? "deep":"standard")])])
            let result = try ResearchDataset.evaluate(payload,refs:refs)
            guard let report = result["report"]?.stringValue,let records = result["records"]?.arrayValue else { throw APIError.invalidResponse }
            try checkSession()
            await receive(report)
            return records + citations + ChatMessage.trackingRecord(result["artifact"], version: result["skill"]?["version"], question: question)
        }
        let request = try NativeResearch(question, selected: symbols, hasReports: !refs.isEmpty) { try read(.skills(.read($0))) }
        if let snapshot, request.symbols != snapshot.symbols || request.skill != nil {
            throw APIError.http(status:422,detail:"附件与研究范围不一致，请移除附件或恢复原标的。")
        }
        let route = try request.local ? nil : researchRoute()
        guard request.local || route != nil else {
            throw APIError.http(status: 422, detail: "请先在设置中配置大模型 API。")
        }
        let plan = try NativeStrategy.plan(deep ? .object(["depth":.text("deep")]):nil)
        guard var options = try NativeWorkspace.resource("ResearchCatalog")["research"]?["sources"]?.objectValue else {
            throw APIError.invalidResponse
        }
        if deep { options["intraday"] = .bool(true) }
        else if request.local { options["intraday"] = .bool(request.skill?["channels"]?.arrayValue?.contains(.text("A 股分钟 K 线")) == true) }
        let collector = NativeTracking(workspace: workspace, feed: feed)
        var (rows, records) = try await collector.collect(request.symbols, sources: .object(options), plan: plan, detailed: true)
        if let snapshot {
            rows.append(["attached_context":snapshot.value])
            records.append(.object(["title":.text(snapshot.title),"status":.text("available"),"provider":.text("workspace"),
                                   "channel":.text(snapshot.value["layers"] == nil ? "page":"chart"),"snapshot":snapshot.value]))
        }
        try checkSession()
        if request.local {
            let text = try request.report(rows, plan: plan) + NativeReports.bibliography(refs)
            await receive(text)
            if request.skill?["accepts_dataset"] == .bool(true) {
                let snapshot = NativeTracking.snapshot(rows, plan: plan, stamp: Date())
                records += ChatMessage.trackingRecord(snapshot, version: request.skill?["version"], question: question)
            }
        } else {
            guard let route, let current = try researchRoute(), current.viewer == route.viewer, current.route == route.route,
                  current.profile.key == route.profile.key else {
                throw APIError.http(status: 409, detail: "助手或连接已变化，请核对后重试。")
            }
            if let skill = request.skill, let id = skill["id"]?.stringValue, try read(.skills(.read(id))) != skill {
                throw APIError.http(status: 409, detail: "研究技能已更改，请重新选择。")
            }
            let agent = try read(.agent(.read))
            guard current.route["agent_revision"] == agent["revision"] else { throw APIError.invalidResponse }
            var frame = try request.frame(rows: rows, history: history, references: refs, agent: agent)
            if deep {
                let tools = NativeAgentTools { [weak self] _,input,strength in
                    guard let self,try await self.matches(client,token,workspace,route.route,route.profile.key) else { throw APIError.unauthorized }
                    return try await current.profile.structured(input,effort:strength)
                }
                frame = try await NativeResearch.review(frame,evidence:rows,records:records,citations:citations,tools:tools,effort:effort)
                guard try matches(client,token,workspace,route.route,route.profile.key) else { throw APIError.unauthorized }
                if let skill = request.skill,let id = skill["id"]?.stringValue,try read(.skills(.read(id))) != skill {
                    throw APIError.http(status:409,detail:"复核期间研究技能已变化。")
                }
            }
            try Task.checkCancellation()
            do { try await current.profile.stream(frame, effort: effort, receive: receive) }
            catch {
                try Task.checkCancellation()
                throw APIError.http(status: 502, detail: "模型请求失败或中断，请检查连接，已收到的回复可能不完整。")
            }
            try checkSession()
            if let suffix = frame["suffix"]?.stringValue, !suffix.isEmpty { await receive(suffix) }
        }
        return records + citations
    }

    func reviewRoute() throws -> JSONValue? { try researchRoute()?.route }

    func researchRoute() throws -> (viewer: String, route: JSONValue, profile: NativeModels.Profile)? {
        guard let workspace else { return nil }
        let owner = try workspace.execute(.preferences, method: "GET", body: nil, account: nil, client: clientID, token: localToken)
        let models = try NativeModels(directory: workspace.database.deletingLastPathComponent(), owner: owner.stringValue)
        guard let profile = models.current, !profile.model.isEmpty else { return nil }
        let agent = try workspace.execute(.agent(.read), method: "GET", body: nil, account: nil, client: clientID, token: localToken)
        guard let revision = agent["revision"] else { throw APIError.invalidResponse }
        return (owner.stringValue.map { "user:" + $0 } ?? "local-workspace", profile.route(revision: revision), profile)
    }
}


extension APIClient {
    private func cancelExperiments() {
        for entry in experiments.values {
            entry.task.cancel()
            do { _ = try entry.job.change(.pause) }
            catch { NSLog("进化会话失效，保留原计划状态。") }
        }
        experiments.removeAll()
    }

    private func experiment(_ path:String,body:JSONValue?,account:String?,workspace:NativeWorkspace) async throws -> JSONValue? {
        let components = path.split(separator:"/").map(String.init)
        let create = components.count == 3 && components[2] == "campaigns" && body?["auto_start"] == .bool(true)
        guard create || components.count == 5 && components[2] == "campaigns" && ["start","pause","sync-paper"].contains(components[4]) else { return nil }
        guard let account else { throw APIError.http(status:422,detail:"缺少证券账户") }
        let origin = clientID, token = localToken
        if !create && components[4] == "pause" {
            let id = components[3]
            _ = try workspace.execute(.evolution(.job(id,.pause)),method:"POST",body:nil,account:account,client:origin,token:token)
            experiments.removeValue(forKey:id)?.task.cancel()
            return try workspace.execute(.evolution(.detail(id)),method:"GET",body:nil,account:account,client:origin,token:token)
        }
        guard let route = try researchRoute() else { throw APIError.http(status:422,detail:"请先配置大模型，或关闭自动启动后保存计划。") }
        let id:String
        if create {
            var draft = body?.objectValue ?? [:]
            draft["auto_start"] = .bool(false)
            let result = try workspace.execute(.evolution(.create),method:"POST",body:.object(draft),account:account,client:origin,token:token)
            guard let key = result["campaign"]?["id"]?.stringValue else { throw APIError.invalidResponse }
            id = key
        } else { id = components[3] }
        let model = JSONValue.object(["provider":.text(route.profile.provider),"model":.text(route.profile.model)])
        let tools = NativeAgentTools { [weak self] _,frame,effort in
            guard let self, try await self.matches(origin,token,workspace,route.route,route.profile.key) else { throw APIError.unauthorized }
            let response = try await route.profile.structured(frame,effort:effort)
            guard try await self.matches(origin,token,workspace,route.route,route.profile.key) else { throw APIError.unauthorized }
            return response
        }
        let job = EvolutionJob(workspace:workspace,client:origin,token:token,account:account,id:id,feed:feed,model:model,tools:tools)
        if !create, components[4] == "sync-paper" { return try await job.syncPaper() }
        if !create {
            let existing = try job.detail()
            if existing["campaign"]?["status"] == .text("completed") { return existing }
            if let same = experiments[id],same.job.account == account,same.job.client == origin,same.job.token == token {
                if body?["wait"] == .bool(true) { return try await same.task.value }
                return existing
            }
        }
        guard let lease = try job.change(.start).stringValue else { throw APIError.invalidResponse }
        let key = UUID()
        let task = Task {
            defer { if experiments[id]?.id == key { experiments.removeValue(forKey:id) } }
            return try await job.run(lease:lease)
        }
        experiments[id] = (key,job,task)
        if body?["wait"] == .bool(true) { return try await task.value }
        return try job.detail()
    }

    private func matches(_ origin:String,_ token:String?,_ workspace:NativeWorkspace,_ route:JSONValue,_ key:String) throws -> Bool {
        try Task.checkCancellation()
        guard clientID == origin, localToken == token, self.workspace?.database == workspace.database,
              let current = try researchRoute() else { return false }
        return current.route == route && current.profile.key == key
    }
}

extension APIClient {
    func checkDecision(_ ref: DecisionRef, account: String, force: Bool) async throws -> Bool {
        guard let workspace else { throw APIError.offline }
        let client = clientID, token = localToken
        func execute(_ action: DecisionScan) throws -> JSONValue {
            try workspace.execute(.decisionScan(action), method: "POST", body: nil, account: account, client: client, token: token)
        }
        let raw = try execute(.claim(ref,force:force))
        guard raw != .null else { return false }
        let claim = try raw.decoded(DecisionClaim.self)
        let calendar = try DecisionDay()
        var series = [String:DecisionPrices]()
        var symbols = Set(claim.balances.values.flatMap { $0.positions.keys })
        if !claim.plan.closeAbove.isEmpty || claim.plan.volumeBreakout { symbols.insert(claim.plan.symbol) }
        if !claim.days.isEmpty {
            for symbol in symbols.sorted() {
                try Task.checkCancellation()
                var days = Set(claim.days)
                if symbol == claim.plan.symbol && claim.plan.volumeBreakout {
                    for day in claim.days { days.formUnion(calendar.previous20(day)) }
                }
                series[symbol] = try await DecisionPrices.load(symbol:symbol,feed:feed,workspace:workspace,now:Date(),days:days)
            }
        }
        var filings: JSONValue?
        if claim.disclosures, let query = CompanyQuery("/api/market/disclosures?symbol=" + claim.plan.symbol) {
            do { filings = try await feed?.company(query) }
            catch { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        guard client == clientID, token == localToken, self.workspace?.database == workspace.database else { throw APIError.unauthorized }
        let results = claim.evaluate(series,calendar:calendar,filings:filings)
        return try execute(.finish(claim,results)) == .bool(true)
    }
}

extension APIClient {
    func evaluateExperiment(_ id: UUID, account: String) async throws -> DecisionExperiment.Result {
        guard let workspace else { throw APIError.offline }
        let owner = clientID, token = localToken
        func execute(_ action: DecisionExperiment.Action, write: Bool = false) throws -> JSONValue {
            try Task.checkCancellation()
            guard owner == clientID, token == localToken, self.workspace?.database == workspace.database else { throw APIError.unauthorized }
            return try workspace.execute(.trial(action),method:write ? "POST" : "GET",body:nil,account:account,client:owner,token:token)
        }
        do {
            let data = try execute(.prepare(id))
            guard let lock = try data["lock"]?.decoded(DecisionExperiment.Lock.self) else { throw APIError.invalidResponse }
            if let history = data["history"], let archived = try data["result"]?.decoded(DecisionExperiment.Result.self) {
                var replay = try DecisionExperiment.evaluate(history,lock:lock)
                replay.independent = archived.independent
                guard replay == archived else { throw APIError.http(status:409,detail:"冻结输入复跑不一致，请保留原始记录。") }
                return archived
            }
            guard let header = data["header"] else { throw APIError.invalidResponse }
            let history = try await PortfolioHistory.load(header,dataset:nil,workspace:workspace,feed:feed)
            let result = try DecisionExperiment.evaluate(history,lock:lock)
            let packed = try PortfolioHistory.pack(PortfolioHistory.encoded(history))
            return try execute(.finish(id,result,packed),write:true).decoded(DecisionExperiment.Result.self)
        } catch is CancellationError { throw CancellationError() }
        catch {
            let message: String
            switch error {
            case PortfolioHistory.Missing.market: message = "缺少完整的原始、前复权或基准行情，需要补足预热区间和检验交易日。"
            case PortfolioHistory.Missing.calendar: message = "交易日历未覆盖检验区间。"
            default: message = error.fireWatchMessage
            }
            _ = try execute(.failed(id,message),write:true)
            throw APIError.http(status:422,detail:message)
        }
    }
}
