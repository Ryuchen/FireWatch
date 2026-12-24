import Foundation
import Combine

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: Codable { case user, assistant }
    let id: UUID
    let role: Role
    var text: String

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
    @Published var selected: WorkspaceSection = .overview
    @Published var settingsInitialTab = "model"
    @Published var assistantOpen = false
    @Published var detailSymbol: String?
    @Published var assetRoute: AssetRoute?
    @Published var market: Market = .CN
    @Published var accounts: [BrokerAccount] = []
    @Published var activeAccountID = "default"
    @Published var quotes: [String: Quote] = [:]
    @Published var connected = false
    @Published var loading = true
    @Published var errorMessage: String?
    @Published var messages: [ChatMessage] = [] { didSet { scheduleResearchSave() } }
    @Published var mindNotesRevision: Int = 0
    @Published var researchBusy = false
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
    let marketStore: MarketStore
    let paperStore: PaperStore
    let backtestStore: BacktestStore
    let trackingStore: TrackingStore
    let researchDataStore: ResearchDataStore
    let settingsStore: SettingsStore
    let evolutionStore: EvolutionStore
    private let clientID: String
    private(set) var backendLauncher: BackendLauncher?
    private var tickTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var researchTask: URLSessionWebSocketTask?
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
        let environment = ProcessInfo.processInfo.environment
        let fallback = "http://127.0.0.1:\(environment["FIREWATCH_PORT"] ?? "8765")"
        let url = URL(string: environment["FIREWATCH_URL"] ?? fallback) ?? URL(string: "http://127.0.0.1:8765")!
        self.clientID = clientID.lowercased()
        let box = APIBox(APIClient(baseURL: url, clientID: self.clientID))
        apiBox = box
        marketStore = MarketStore(apiProvider: { box.api })
        paperStore = PaperStore(apiProvider: { box.api })
        backtestStore = BacktestStore(apiProvider: { box.api })
        trackingStore = TrackingStore(apiProvider: { box.api })
        researchDataStore = ResearchDataStore(apiProvider: { box.api })
        settingsStore = SettingsStore(apiProvider: { box.api })
        evolutionStore = EvolutionStore(apiProvider: { box.api })
        let weakBox = WeakModelBox()
        if let workspaceSync {
            self.workspaceSync = workspaceSync
        } else {
            self.workspaceSync = WorkspaceSyncCoordinator(request: { path, method, body, account in
                guard let model = weakBox.model else { throw APIError.offline }
                return try await model.api.request(path, method: method, body: body, account: account)
            })
        }
        weakBox.model = self
        self.workspaceSync.onRemoteApplied = { [weak self] key, value in
            self?.applyRemoteWorkspaceDoc(key: key, value: value)
        }
        AnnotationStore.shared.onLocalChange = { [weak self] account, symbol, period, adjustment, annotations in
            guard let self else { return }
            Task { await self.workspaceSync.scheduleAnnotationUpload(account: account, symbol: symbol, period: period, adjustment: adjustment, annotations: annotations) }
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
        _ = try? await api.request("/api/identity/logout", method: "POST", body: .object([:]))
        UserDefaults.standard.removeObject(forKey: "native-auth-preference")
        await logout()
        authMode = .login
    }

    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static func shouldProbeLoopbackDevBackend(environment: [String: String], debugBuild: Bool = isDebugBuild) -> Bool {
        environment["FIREWATCH_URL"] == nil && debugBuild
    }

    func bootstrapBackend() async {
        let environment = ProcessInfo.processInfo.environment
        if environment["FIREWATCH_URL"] != nil { return }
        if Self.shouldProbeLoopbackDevBackend(environment: environment), (try? await api.request("/health")) != nil { return }
        let launcher = BackendLauncher()
        if let url = await launcher.start() {
            backendLauncher = launcher
            api = APIClient(baseURL: url, clientID: clientID)
            Task { await self.workspaceSync.pullAndMigrate(account: self.activeAccountID) }
        }
    }

    func stopBackend() {
        backendLauncher?.stop()
        backendLauncher = nil
    }

    func refreshSession() async {
        loading = true
        errorMessage = nil
        do {
            let data = try await api.request("/api/identity/session")
            if let id = data["user"]?["id"]?.stringValue {
                userID = id
                userName = data["user"]?["username"]?.stringValue ?? id
                await api.updateClientID("user:\(id)")
                accounts = data["accounts"]?.arrayValue?.compactMap(Self.account(from:)) ?? []
                if accounts.isEmpty { accounts = [.local] }
            } else {
                if userID != nil { await api.updateClientID(UUID().uuidString.lowercased()) }
                userID = nil
                userName = ""
                accounts = [BrokerAccount(id: "default", name: "我的研究", broker: "本机工作区", stocks: Self.localStocks())]
            }
            if !accounts.contains(where: { $0.id == activeAccountID }) {
                activeAccountID = accounts[0].id
            }
        } catch {
            if userID != nil { await api.updateClientID(UUID().uuidString.lowercased()) }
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
            Task { await workspaceSync.scheduleUpload(key: WorkspaceSyncCoordinator.watchlistDocKey, value: value, account: "default") }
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
        researchAccountID = activeAccountID
        let data = UserDefaults.standard.dictionary(forKey: "native-research-history")?[activeAccountID] as? Data
        messages = data.flatMap { try? JSONDecoder().decode([ChatMessage].self, from: $0) } ?? []
        researchEvidence = []
    }

    func scheduleResearchSave() {
        if suppressNextResearchUpload {
            suppressNextResearchUpload = false
            writeResearchCache()
            return
        }
        guard researchAccountID == activeAccountID else { return }
        researchSaveTask?.cancel()
        researchSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, let data = try? JSONEncoder().encode(self.messages) else { return }
            var all = UserDefaults.standard.dictionary(forKey: "native-research-history") ?? [:]
            all[self.activeAccountID] = data
            UserDefaults.standard.set(all, forKey: "native-research-history")
            if let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
                await self.workspaceSync.scheduleUpload(key: WorkspaceSyncCoordinator.researchDocKey, value: value, account: self.activeAccountID)
            }
        }
    }

    private func writeResearchCache() {
        guard let data = try? JSONEncoder().encode(messages) else { return }
        var all = UserDefaults.standard.dictionary(forKey: "native-research-history") ?? [:]
        all[activeAccountID] = data
        UserDefaults.standard.set(all, forKey: "native-research-history")
    }

    func scheduleMindNotesUpload(_ notes: [MindNote]) {
        guard let data = try? JSONEncoder().encode(notes),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        Task { await workspaceSync.scheduleUpload(key: WorkspaceSyncCoordinator.mindNotesDocKey, value: value, account: activeAccountID) }
    }

    func applyRemoteWorkspaceDoc(key: String, value: JSONValue) {
        switch key {
        case WorkspaceSyncCoordinator.researchDocKey:
            guard let data = try? JSONEncoder().encode(value),
                  let remote = try? JSONDecoder().decode([ChatMessage].self, from: data) else { return }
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

    func logout() async {
        userID = nil
        userName = ""
        await api.updateClientID(UUID().uuidString.lowercased())
        accounts = [.local]
        activeAccountID = "default"
        messages = []
        researchEvidence = []
        researchAccountID = nil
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

    func startTicks() {
        receiveTask?.cancel()
        tickTask?.cancel()
        let socket = api.webSocket("/ws/ticks")
        tickTask = socket
        socket.resume()
        subscribe()
        receiveTask = Task { [weak self] in
            guard let self else { return }
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    if case .string(let text) = message {
                        self.handleTick(text)
                    }
                }
            } catch {
                if !Task.isCancelled { self.connected = false }
            }
        }
    }

    func subscribe() {
        let symbols = Set(market.indices + account.stocks.map(\.symbol) + (focusedSymbol.map { [$0] } ?? []))
        guard !symbols.isEmpty, let tickTask else { return }
        let payload: JSONValue = .object([
            "type": .text("subscribe"),
            "symbols": .array(symbols.sorted().map(JSONValue.text)),
            "sources": .object(["provider": .text("tencent"), "quotes": .boolean(true),
                                "daily": .boolean(true), "intraday": .boolean(true), "interval": .number(1)]),
        ])
        tickTask.send(.string(Self.json(payload))) { _ in }
    }

    private static func json(_ value: JSONValue) -> String {
        guard let data = try? JSONEncoder().encode(value), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    private func handleTick(_ text: String) {
        guard let data = text.data(using: .utf8), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        connected = true
        for item in value["quotes"]?.arrayValue ?? [] {
            if let quote = Quote(value: item) { quotes[quote.symbol] = quote }
        }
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
        stopResearch()
        activeAccountID = id
        quotes.removeAll()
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

    func askResearch(symbols: [String]? = nil, reasoningEffort: String? = nil) async {
        let question = messages.last?.role == .user ? messages.last!.text : ""
        guard !question.isEmpty, !researchBusy else { return }
        researchBusy = true
        errorMessage = nil
        messages.append(ChatMessage(role: .assistant, text: ""))
        let id = UUID().uuidString
        let socket = api.webSocket("/ws/chat")
        researchTask = socket
        socket.resume()
        let history = messages.suffix(8).map { message in
            JSONValue.object(["role": .text(message.role == .user ? "user" : "assistant"), "content": .text(message.text)])
        }
        let scopeSymbols = symbols ?? account.stocks.map { $0.symbol }
        var fields: [String: JSONValue] = [
            "type": .text("ask"), "id": .text(id), "message": .text(question), "locale": .text("zh"),
            "symbols": .array(scopeSymbols.map { .text($0) }),
            "history": .array(history), "events": .boolean(true), "artifacts": .boolean(true),
        ]
        if let reasoningEffort, !reasoningEffort.isEmpty {
            fields["reasoning_effort"] = .text(reasoningEffort)
        }
        let payload = JSONValue.object(fields)
        socket.send(.string(Self.json(payload))) { _ in }
        do {
            while !Task.isCancelled {
                let event = try await socket.receive()
                guard case .string(let text) = event,
                      let data = text.data(using: .utf8),
                      let frame = try? JSONDecoder().decode(JSONValue.self, from: data),
                      frame["id"]?.stringValue == id else { continue }
                let type = frame["type"]?.stringValue
                if type == "delta", let index = messages.indices.last {
                    messages[index].text += frame["text"]?.stringValue ?? ""
                } else if type == "evidence" {
                    researchEvidence = frame["records"]?.arrayValue ?? []
                } else if type == "error" {
                    errorMessage = frame["error"]?.stringValue ?? "研究请求失败。"
                    break
                } else if type == "done" {
                    break
                }
            }
        } catch {
            if !Task.isCancelled { errorMessage = (error as? APIError)?.message ?? error.localizedDescription }
        }
        researchTask?.cancel()
        researchTask = nil
        researchBusy = false
    }

    func stopResearch() {
        researchTask?.cancel()
        researchTask = nil
        researchBusy = false
        if messages.last?.role == .assistant, messages.last?.text.isEmpty == true {
            messages.removeLast()
        }
    }
}
