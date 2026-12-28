import Foundation
import Combine

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: Codable { case user, assistant }
    let id: UUID
    let role: Role
    var text: String
    var localOnly: Bool?
    var completed: String?
    var citations: [DecisionEvidence]?
    var reportListing: Bool?
    var tracker: JSONValue?
    var decision: DecisionRef?

    init(id: UUID = UUID(), role: Role, text: String) {
        self.id = id
        self.role = role
        self.text = text
    }
}

enum AuthMode {
    case loading, login, ready
}

struct AssetRoute: Equatable, Identifiable {
    let symbol: String
    let assetClass: String
    var id: String { symbol }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var authMode: AuthMode = .loading
    @Published var selected: WorkspaceSection = .today
    var sourceTarget: (kind: DecisionLink.Kind, key: String)?
    var strategyTarget: (strategy: String, plan: String?)?
    @Published var settingsInitialTab = "model"
    @Published var assistantOpen = false
    @Published var focusMessage: UUID?
    @Published var focusMindNode: String?
    @Published var detailSymbol: String?
    @Published var assetRoute: AssetRoute?
    @Published var market: Market = .CN
    @Published var accounts: [BrokerAccount] = []
    @Published var activeAccountID = "default" {
        didSet {
            if oldValue != activeAccountID { resetAccountViews() }
        }
    }
    @Published var quotes: [String: Quote] = [:]
    @Published private(set) var localWorkspaceReady = false
    @Published var loading = true
    @Published var errorMessage: String?
    @Published var messages: [ChatMessage] = [] { didSet { scheduleResearchSave() } }
    @Published var mindNotesRevision: Int = 0
    @Published var researchBusy = false
    @Published var researchSnapshot:ResearchSnapshot?
    @Published var researchError: String?
    @Published var researchEvidence: [JSONValue] = []
    @Published var providers: [Provider] = []
    @Published var providersLoading = false
    @Published private(set) var userID: String?
    @Published private(set) var userName = ""

    private final class APIBox {
        var api: APIClient
        init(_ api: APIClient) { self.api = api }
    }

    private let apiBox: APIBox
    var api: APIClient {
        get { apiBox.api }
        set { apiBox.api = newValue }
    }
    private(set) var marketStore: MarketStore
    private(set) var paperStore: PaperStore
    private(set) var backtestStore: BacktestStore
    let trackingStore: TrackingStore
    private(set) var researchDataStore: ResearchDataStore
    private(set) var settingsStore: SettingsStore
    private(set) var evolutionStore: EvolutionStore
    let decisionStore: DecisionStore
    private var startup: Task<Void, Never>?
    private var nativeFeed: NativeFeed?
    private var trackingWorker: Task<Void, Never>?
    private var polling: Task<Void, Never>?
    private var pollingSymbols = Set<String>()
    private var completionTask: Task<Void, Error>?
    private var guestID: String?
    private var started = false
    private var focusedSymbol: String?
    var researchAccountID: String?
    private var researchSaveTask: Task<Void, Never>?
    var suppressNextResearchUpload = false
    let workspaceSync: WorkspaceSyncCoordinator

    var account: BrokerAccount {
        accounts.first(where: { $0.id == activeAccountID }) ?? .local
    }

    private final class WeakModelBox { weak var model: AppModel? }

    init(clientID: String = UUID().uuidString.lowercased(), workspaceSync: WorkspaceSyncCoordinator? = nil) {
        let box = APIBox(APIClient(clientID: clientID.lowercased()))
        apiBox = box
        marketStore = MarketStore(apiProvider: { box.api })
        paperStore = PaperStore(apiProvider: { box.api })
        backtestStore = BacktestStore(apiProvider: { box.api })
        trackingStore = TrackingStore(apiProvider: { box.api })
        researchDataStore = ResearchDataStore(apiProvider: { box.api })
        settingsStore = SettingsStore(apiProvider: { box.api })
        evolutionStore = EvolutionStore(apiProvider: { box.api })
        decisionStore = DecisionStore(apiProvider: { box.api })
        let weakBox = WeakModelBox()
        if let workspaceSync {
            self.workspaceSync = workspaceSync
        } else {
            self.workspaceSync = WorkspaceSyncCoordinator(request: { path, method, body, account in
                guard let model = weakBox.model else { throw APIError.offline }
                guard model.accounts.contains(where: { $0.id == account }) else { throw APIError.unauthorized }
                return try await model.api.request(path, method: method, body: body, account: account)
            })
        }
        weakBox.model = self
        self.workspaceSync.onRemoteApplied = { [weak self] account, key, value in
            guard let self, self.activeAccountID == account else { return }
            self.applyRemoteWorkspaceDoc(key: key, value: value)
        }
        AnnotationStore.shared.onLocalChange = { [weak self] account, symbol, period, adjustment, annotations in
            guard let self else { return }
            self.workspaceSync.scheduleAnnotationUpload(account: account, symbol: symbol, period: period, adjustment: adjustment, annotations: annotations)
        }
        AnnotationStore.shared.attachRemoteLoader { [weak self] account, symbol, period, adjustment in
            guard let self else { return [] }
            let docKey = WorkspaceSyncCoordinator.annotationDocKey(account: account, symbol: symbol, period: period, adjustment: adjustment)
            guard !self.workspaceSync.isPending(docKey, account: account) else { return nil }
            return try? await self.workspaceSync.pullAnnotation(account: account, symbol: symbol, period: period, adjustment: adjustment)
        }
    }

    func start() async {
        guard !started else { return }
        started = true
        if UserDefaults.standard.string(forKey: "native-auth-preference") == "localWorkspace" {
            await refreshSession()
            authMode = .ready
            startTicks()
            return
        }
        do {
            let data = try await api.request("/api/identity/session")
            if data["user"]?["id"]?.stringValue != nil {
                await refreshSession()
                authMode = .ready
                startTicks()
                return
            }
        } catch {
            // fall through to login screen
        }
        loading = false
        authMode = .login
    }

    func login(username: String, password: String) async throws {
        let body = JSONValue.object(["username": .text(username), "password": .text(password)])
        _ = try await api.request("/api/identity/login", method: "POST", body: body)
        await refreshSession()
        UserDefaults.standard.set("loggedIn", forKey: "native-auth-preference")
        authMode = .ready
        startTicks()
    }

    func register(username: String, password: String, broker: String, accountName: String) async throws {
        var obj: [String: JSONValue] = ["username": .text(username), "password": .text(password), "broker": .text(broker)]
        let trimmedName = accountName.trimmingCharacters(in: .whitespaces)
        if !trimmedName.isEmpty { obj["name"] = .text(trimmedName) }
        _ = try await api.request("/api/identity/register", method: "POST", body: .object(obj))
        await refreshSession()
        UserDefaults.standard.set("loggedIn", forKey: "native-auth-preference")
        authMode = .ready
        startTicks()
    }

    func enterLocalWorkspace() async {
        UserDefaults.standard.set("localWorkspace", forKey: "native-auth-preference")
        await refreshSession()
        authMode = .ready
        startTicks()
    }

    func requestLogin() {
        authMode = .login
    }

    func signOut() async {
        do {
            _ = try await api.request("/api/identity/logout", method: "POST", body: .object([:]))
        } catch {
            errorMessage = error.fireWatchMessage
            return
        }
        UserDefaults.standard.removeObject(forKey: "native-auth-preference")
        await logout()
        authMode = .login
    }

    func bootstrapWorkspace() async {
        if let startup { return await startup.value }
        let task = Task {
            guard !Task.isCancelled else { return }
            guestID = Self.localClientID(in: .standard)
            if let guestID { await api.updateClientID(guestID) }
            let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            await openWorkspace(at: root.appendingPathComponent("FireWatch/data", isDirectory: true), nativeMarket: true)
        }
        startup = task
        await task.value
    }

    static func localClientID(in defaults: UserDefaults) -> String {
        let key = "native-guest-id"
        if let id = defaults.string(forKey: key), id.wholeMatch(of: NativeWorkspace.uuidV4) != nil { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: key)
        return id
    }

    func openWorkspace(at directory: URL, nativeMarket: Bool = false) async {
        localWorkspaceReady = false
        do {
            try await Task.detached {
                try WorkspaceDatabase.prepare(in: directory,upgrade:true)
            }.value
        } catch {
            errorMessage = error.fireWatchMessage
            return
        }
        guard !Task.isCancelled else { return }
        let workspace = NativeWorkspace(database: directory.appendingPathComponent("tracking.sqlite3"))
        nativeFeed = nativeMarket ? NativeFeed(workspace: workspace) : nil
        let reports = Bundle.main.resourceURL.map {
            NativeReports(bundle: $0.appendingPathComponent("reports.json"),
                          cache: directory.appendingPathComponent("research-index-cache.json"))
        }
        await api.useWorkspace(workspace, reports: reports, feed: nativeFeed)
        do { try ExchangeCalendar.restore(from:directory) }
        catch { errorMessage = "缓存的休市安排不完整，联网后会重新获取。未核实的年份暂停计算。" }
        localWorkspaceReady = true
        trackingWorker?.cancel()
        if let nativeFeed, CommandLine.arguments.dropFirst().first != "--verify-workspace" {
            let worker = NativeTracking(workspace: workspace, feed: nativeFeed)
            let station = NativeStation(workspace: workspace, feed: nativeFeed)
            trackingWorker = Task {
                async let tracking: Void = worker.run()
                async let reporting: Void = station.run()
                async let paper: Void = PaperQueue(workspace: workspace, feed: nativeFeed).run()
                async let warehouse: Void = nativeFeed.maintainHistory()
                _ = await (tracking, reporting, paper, warehouse)
            }
        }
    }

    func closeWorkspace() {
        localWorkspaceReady = false
        trackingWorker?.cancel()
        trackingWorker = nil
        startup?.cancel()
        startup = nil
        stopTicks()
        stopResearch()
        flushResearch()
        nativeFeed = nil
    }

    func refreshSession() async {
        loading = true
        errorMessage = nil
        do {
            let data = try await api.request("/api/identity/session")
            let nextID = data["user"]?["id"]?.stringValue
            if nextID != userID { endWorkspaceSession() }
            if let id = nextID {
                userID = id
                userName = data["user"]?["username"]?.stringValue ?? id
                await api.updateClientID("user:\(id)")
                accounts = data["accounts"]?.arrayValue?.compactMap(Self.account(from:)) ?? []
                if accounts.isEmpty { accounts = [.local] }
            } else {
                if userID != nil { await api.updateClientID(guestID ?? UUID().uuidString.lowercased()) }
                userID = nil
                userName = ""
                accounts = [BrokerAccount(id: "default", name: "我的研究", broker: "本机工作区", stocks: Self.localStocks())]
            }
            if !accounts.contains(where: { $0.id == activeAccountID }) {
                activeAccountID = accounts[0].id
            }
        } catch {
            if !accounts.isEmpty {
                loading = false
                errorMessage = error.fireWatchMessage
                return
            }
            userID = nil
            userName = ""
            accounts = [BrokerAccount(id: "default", name: "我的研究", broker: "本机工作区", stocks: Self.localStocks())]
            activeAccountID = "default"
            errorMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
        restoreResearch()
        subscribe()
        Task { await self.workspaceSync.pullAndMigrate(account: self.activeAccountID) }
    }

    static func localStocks() -> [WatchStock] {
        guard let data = UserDefaults.standard.data(forKey: "native-local-watchlist") else { return [] }
        return (try? JSONDecoder().decode([WatchStock].self, from: data)) ?? []
    }

    func saveLocalStocks() {
        guard userID == nil, let data = try? JSONEncoder().encode(account.stocks) else { return }
        UserDefaults.standard.set(data, forKey: "native-local-watchlist")
        if let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
            workspaceSync.scheduleUpload(key: WorkspaceSyncCoordinator.watchlistDocKey, value: value, account: "default")
        }
    }

    func addWatch(symbol: String, name: String, sector: String) async {
        guard !account.stocks.contains(where: { $0.symbol == symbol }) else { return }
        errorMessage = nil
        do {
            if userID != nil {
                let body = JSONValue.object(["name": .text(name), "sector": .text(sector)])
                _ = try await api.request("/api/identity/accounts/\(activeAccountID)/watch/\(symbol)", method: "PUT", body: body)
                await refreshSession()
            } else if let index = accounts.firstIndex(where: { $0.id == activeAccountID }) {
                accounts[index].stocks.append(WatchStock(symbol: symbol, name: name, sector: sector))
                saveLocalStocks()
            }
            subscribe()
        } catch { errorMessage = error.fireWatchMessage }
    }

    func removeWatch(symbol: String) async {
        errorMessage = nil
        do {
            if userID != nil {
                _ = try await api.request("/api/identity/accounts/\(activeAccountID)/watch/\(symbol)", method: "DELETE", body: .object([:]))
                await refreshSession()
            } else if let index = accounts.firstIndex(where: { $0.id == activeAccountID }) {
                accounts[index].stocks.removeAll { $0.symbol == symbol }
                saveLocalStocks()
            }
            subscribe()
        } catch { errorMessage = error.fireWatchMessage }
    }

    func restoreResearch() {
        guard researchAccountID != activeAccountID else { return }
        flushResearch()
        researchSnapshot = nil
        researchAccountID = activeAccountID
        researchError = nil
        suppressNextResearchUpload = true
        let data = UserDefaults.standard.dictionary(forKey: "native-research-history")?[activeAccountID] as? Data
        messages = data.flatMap { try? JSONDecoder().decode([ChatMessage].self, from: $0) } ?? []
        researchEvidence = []
    }

    func scheduleResearchSave() {
        if suppressNextResearchUpload {
            suppressNextResearchUpload = false
            return
        }
        guard researchAccountID == activeAccountID else { return }
        workspaceSync.invalidateRead(key: WorkspaceSyncCoordinator.researchDocKey, account: activeAccountID)
        researchSaveTask?.cancel()
        researchSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.flushResearch()
        }
    }

    func flushResearch() {
        guard let task = researchSaveTask, let account = researchAccountID else { return }
        task.cancel()
        researchSaveTask = nil
        guard let data = try? JSONEncoder().encode(messages),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        writeResearchCache(account: account, data: data)
        workspaceSync.scheduleUpload(key: WorkspaceSyncCoordinator.researchDocKey, value: value, account: account)
    }

    private func writeResearchCache(account: String, data: Data) {
        var all = UserDefaults.standard.dictionary(forKey: "native-research-history") ?? [:]
        all[account] = data
        UserDefaults.standard.set(all, forKey: "native-research-history")
    }

    func scheduleMindNotesUpload(_ notes: [MindNote]) {
        guard let data = try? JSONEncoder().encode(notes),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        workspaceSync.scheduleUpload(key: WorkspaceSyncCoordinator.mindNotesDocKey, value: value, account: activeAccountID)
    }

    func applyRemoteWorkspaceDoc(key: String, value: JSONValue) {
        switch key {
        case WorkspaceSyncCoordinator.researchDocKey:
            guard let data = try? JSONEncoder().encode(value),
                  let remote = try? JSONDecoder().decode([ChatMessage].self, from: data) else { return }
            guard researchSaveTask == nil else { return }
            writeResearchCache(account: activeAccountID, data: data)
            suppressNextResearchUpload = true
            messages = remote
            researchAccountID = activeAccountID
        case WorkspaceSyncCoordinator.mindNotesDocKey:
            mindNotesRevision &+= 1
        case WorkspaceSyncCoordinator.watchlistDocKey:
            guard let data = try? JSONEncoder().encode(value),
                  let stocks = try? JSONDecoder().decode([WatchStock].self, from: data),
                  let index = accounts.firstIndex(where: { $0.id == "default" }) else { return }
            accounts[index].stocks = stocks
        default:
            break
        }
    }

    static func account(from value: JSONValue) -> BrokerAccount? {
        guard let id = value["id"]?.stringValue else { return nil }
        let stocks = value["stocks"]?.arrayValue?.compactMap { stock -> WatchStock? in
            guard let symbol = stock["symbol"]?.stringValue else { return nil }
            return WatchStock(symbol: symbol, name: stock["name"]?.stringValue ?? symbol,
                              sector: stock["sector"]?.stringValue ?? "")
        } ?? []
        return BrokerAccount(id: id, name: value["name"]?.stringValue ?? id,
                             broker: value["broker"]?.stringValue ?? "", stocks: stocks,
                             buyBps: value["buy_bps"]?.doubleValue, sellBps: value["sell_bps"]?.doubleValue,
                             minimumCents: value["minimum"]?.intValue ?? value["minimum"]?.doubleValue.map(Int.init))
    }

    private func resetAccountViews() {
        stopResearch()
        flushResearch()
        researchAccountID = nil
        researchError = nil
        researchSnapshot = nil
        messages = []
        researchEvidence = []
        assistantOpen = false
        detailSymbol = nil
        assetRoute = nil
        focusedSymbol = nil
        quotes.removeAll()
        // Requests already in flight can finish only on the previous account's stores.
        evolutionStore.stopPolling()
        let box = apiBox
        marketStore = MarketStore(apiProvider: { box.api })
        paperStore = PaperStore(apiProvider: { box.api })
        backtestStore = BacktestStore(apiProvider: { box.api })
        researchDataStore = ResearchDataStore(apiProvider: { box.api })
        settingsStore = SettingsStore(apiProvider: { box.api })
        evolutionStore = EvolutionStore(apiProvider: { box.api })
        decisionStore.reset(activeAccountID)
        trackingStore.reset(activeAccountID)
        sourceTarget = nil
        strategyTarget = nil
        focusMessage = nil
        focusMindNode = nil
    }

    private func endWorkspaceSession() {
        resetAccountViews()
        workspaceSync.discardRequests()
    }

    func logout() async {
        endWorkspaceSession()
        userID = nil
        userName = ""
        await api.updateClientID(guestID ?? UUID().uuidString.lowercased())
        accounts = [.local]
        activeAccountID = "default"
        restoreResearch()
        startTicks()
        Task { await self.workspaceSync.pullAndMigrate(account: "default") }
    }

    func authenticateIdentity(action: String, username: String, password: String, broker: String) async throws {
        _ = try await api.request("/api/identity/\(action)", method: "POST",
                                  body: .object(["username": .text(username), "password": .text(password), "broker": .text(broker)]))
    }

    func logoutIdentity() async throws {
        _ = try await api.request("/api/identity/logout", method: "POST", body: .object([:]))
        await logout()
    }

    private func stopTicks() {
        polling?.cancel()
        polling = nil
        pollingSymbols.removeAll()
        markDisconnected()
    }

    private func markDisconnected() {
        for symbol in Array(quotes.keys) { quotes[symbol]?.stale = true }
    }

    func startTicks() {
        stopTicks()
        if nativeFeed != nil { subscribe() }
    }

    private var quoteSymbols: Set<String> {
        var symbols = Set(market.indices + account.stocks.map(\.symbol) + (focusedSymbol.map { [$0] } ?? []))
        if selected == .today {
            for file in decisionStore.files where file.archived == nil && NativeFeed.domestic(file.symbol) {
                if let plan = file.current?.document, plan.action != .pass,
                   plan.expires.isEmpty || plan.expires >= plan.day(Date()) { symbols.insert(file.symbol) }
            }
        }
        return symbols
    }

    func subscribe() {
        let symbols = quoteSymbols
        guard !symbols.isEmpty else { return }
        let feedAtRequest = nativeFeed
        let missing = symbols.subtracting(quotes.keys)
        if !missing.isEmpty {
            Task {
                do {
                    let cached = try await api.cachedQuotes(missing)
                    guard self.nativeFeed === feedAtRequest else { return }
                    let current = quoteSymbols
                    for quote in cached where current.contains(quote.symbol) && quotes[quote.symbol] == nil {
                        quotes[quote.symbol] = quote
                    }
                } catch {
                    if self.nativeFeed === feedAtRequest && errorMessage == nil { errorMessage = error.fireWatchMessage }
                }
            }
        }
        guard let feed = nativeFeed, pollingSymbols != symbols else { return }
        polling?.cancel()
        pollingSymbols = symbols
        polling = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await feed.retain(symbols)
            while !Task.isCancelled {
                let batch = await feed.pollQuotes(symbols)
                guard !Task.isCancelled, let self, self.pollingSymbols == symbols else { return }
                _ = self.applyFeed(batch, requested: symbols)
                do { try await Task.sleep(for: .seconds(batch.isEmpty ? 5 : 1)) } catch { return }
            }
        }
    }

    func applyFeed(_ batch: [Quote], requested: Set<String>, now: Date = Date()) -> Set<String> {
        var missing = requested
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NativeStrategy.zone
        let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        let trading = !calendar.isDateInWeekend(now) && ((570..<690).contains(minute) || (780..<900).contains(minute))
        for quote in batch where requested.contains(quote.symbol) {
            guard let incoming = try? Date(quote.asOf, strategy: .iso8601) else { continue }
            let age = now.timeIntervalSince(incoming)
            guard age >= -10 else { continue }
            if let prior = quotes[quote.symbol], let previous = try? Date(prior.asOf, strategy: .iso8601), previous > incoming { continue }
            if !NativeFeed.domestic(quote.symbol) || !trading || age <= 60 { missing.remove(quote.symbol) }
            quotes[quote.symbol] = quote
        }
        for symbol in missing {
            if let stamp = quotes[symbol]?.asOf, let date = try? Date(stamp, strategy: .iso8601),
               now.timeIntervalSince(date) > 12 { quotes[symbol]?.stale = true }
        }
        return missing
    }

    func focus(on symbol: String) {
        focusedSymbol = symbol
        subscribe()
    }

    func changeMarket(_ value: Market) {
        market = value
        quotes.removeAll()
        subscribe()
    }

    func changeAccount(_ id: String) {
        guard id != activeAccountID else { return }
        activeAccountID = id
        restoreResearch()
        subscribe()
        Task { await self.workspaceSync.pullAndMigrate(account: id) }
    }

    func bars(for symbol: String, period: String = "day", adjustment: String = "qfq") async throws -> [Bar] {
        let value = try await api.request("/api/market/series?symbol=\(symbol)&period=\(period)&adjustment=\(adjustment)")
        return value["rows"]?.arrayValue?.compactMap(Bar.init(value:)) ?? []
    }

    func loadProviders() async {
        providersLoading = true
        errorMessage = nil
        do {
            let value = try await api.request("/api/market/providers")
            providers = value["providers"]?.arrayValue?.compactMap(Provider.init(value:)) ?? []
        } catch {
            errorMessage = error.fireWatchMessage
        }
        providersLoading = false
    }

    func askResearch(symbols: [String]? = nil, reasoningEffort: String? = nil,deep:Bool = false,attachment:Data? = nil,
                     snapshot:ResearchSnapshot? = nil, challenge: DecisionChallenge? = nil) async {
        guard !researchBusy, let message = messages.last, message.role == .user else { return }
        let session = decisionStore.session
        let question = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        researchBusy = true
        researchError = nil
        errorMessage = nil
        do {
            if challenge == nil, let reports = await api.reports, let answer = try await reports.answer(question) {
                guard session == decisionStore.session, researchBusy, messages.last?.id == message.id else { return }
                researchEvidence = answer.citations
                var reply = ChatMessage(role: .assistant, text: answer.text)
                reply.reportListing = true
                reply.complete(with: answer.citations)
                messages.append(reply)
                researchBusy = false
                return
            }
        } catch {
            guard session == decisionStore.session, researchBusy, messages.last?.id == message.id else { return }
            researchBusy = false
            researchError = error.fireWatchMessage
            return
        }
        let history: [JSONValue] = challenge != nil ? [] : messages.filter { $0.localOnly != true && $0.completed != "" }.suffix(8).map { message in
            JSONValue.object(["role": .text(message.role == .user ? "user" : "assistant"), "content": .text(message.text)])
        }
        let scopeSymbols = symbols ?? account.stocks.map { $0.symbol }
        guard session == decisionStore.session, researchBusy, messages.last?.id == message.id else { return }
        var reply = ChatMessage(role: .assistant, text: "")
        reply.completed = ""
        if attachment != nil || challenge != nil { reply.localOnly = true }
        reply.decision = challenge?.ref
        messages.append(reply)
        researchEvidence = []
        let task = Task {
            let records = try await api.research(question, symbols: scopeSymbols, history: history, effort: reasoningEffort,
                                                 deep:deep,attachment:attachment,snapshot:snapshot,challenge:challenge) { [weak self] piece in
                guard let self, !Task.isCancelled, session == self.decisionStore.session, self.researchBusy, self.messages.last?.id == reply.id else { return }
                self.messages[self.messages.count - 1].text += piece
            }
            guard session == decisionStore.session, researchBusy, messages.last?.id == reply.id else { return }
            messages[messages.count - 1].complete(with: records)
            researchEvidence = records.filter { $0["tracker"] == nil }
        }
        completionTask = task
        do { try await task.value }
        catch {
            guard session == decisionStore.session, researchBusy, messages.last?.id == reply.id else { return }
            if !task.isCancelled { researchError = error.fireWatchMessage }
        }
        guard session == decisionStore.session, messages.last?.id == reply.id else { return }
        if !assistantOpen, let researchError { errorMessage = researchError }
        stopResearch()
    }

    func stopResearch() {
        completionTask?.cancel()
        completionTask = nil
        researchBusy = false
        if messages.last?.role == .assistant, messages.last?.text.isEmpty == true {
            messages.removeLast()
        }
    }
}
