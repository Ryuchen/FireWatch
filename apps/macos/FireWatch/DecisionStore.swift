import Foundation
import Combine

@MainActor
final class DecisionStore: ObservableObject {
    @Published private(set) var files: [DecisionFile] = []
    @Published private(set) var error: String?
    @Published private(set) var scanError: String?
    @Published private(set) var checking = false
    @Published var selection: DecisionRef?
    @Published var filter = ""
    @Published var researchQuery = ""
    @Published var reviewQuery = ""
    @Published var reviewInterval = "全部"
    @Published var reviewOffset = 0
    @Published var reviewAction: DecisionAction?
    @Published var showArchived = false
    private let apiProvider: @MainActor () -> APIClient
    private(set) var account = "default"
    private(set) var session = UUID()
    private var read = UUID()

    init(apiProvider: @escaping @MainActor () -> APIClient) { self.apiProvider = apiProvider }

    func reset(_ account: String) {
        self.account = account
        session = UUID()
        read = UUID()
        selection = nil
        error = nil
        checking = false
        scanError = nil
        files = []
        filter = ""
        researchQuery = ""
        reviewQuery = ""
        reviewInterval = "全部"
        reviewOffset = 0
        reviewAction = nil
        showArchived = false
    }

    func load() async {
        let token = UUID()
        read = token
        do {
            let list: [DecisionFile] = try await apiProvider().requestCodable("/api/decisions", account: account)
            guard read == token, !Task.isCancelled else { return }
            files = list
            error = nil
        } catch {
            guard read == token, !Task.isCancelled else { return }
            self.error = error.fireWatchMessage
        }
    }

    func watch() async {
        let token = session
        while token == session && !Task.isCancelled {
            await load()
            guard token == session, !Task.isCancelled else { return }
            await scan()
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }

    func scan(force: Bool = false) async {
        guard !checking else { return }
        let token = session
        checking = true
        scanError = nil
        var changed = false
        defer { if token == session { checking = false } }
        for file in files where file.archived == nil && file.revision > 0 {
            guard token == session, !Task.isCancelled else { return }
            guard let plan = file.current?.document else { continue }
            if !plan.monitorsMarket {
                let today = plan.day(Date())
                let done = Set(file.checks.filter { $0.revision == file.revision }.map(\.rule))
                let due = !plan.due.isEmpty && plan.due <= today && !done.contains("due")
                let expired = !plan.expires.isEmpty && plan.expires < today && !done.contains("expiry")
                if !due && !expired { continue }
            }
            do {
                if try await apiProvider().checkDecision(file.ref, account: account, force: force) { changed = true }
            } catch {
                guard token == session, !Task.isCancelled else { return }
                scanError = file.symbol + " · " + error.fireWatchMessage
            }
        }
        if changed && token == session && !Task.isCancelled { await load() }
    }

    @discardableResult
    func submit(_ operation: DecisionEdit, request: UUID = UUID()) async throws -> DecisionRef {
        let token = session
        let body = try JSONValue.encoding(DecisionRequest(request: request, operation: operation))
        let result: DecisionRef
        do {
            result = try await apiProvider().requestCodable("/api/decisions", method: "POST", body: body, account: account)
        } catch {
            guard token == session else { throw CancellationError() }
            if case APIError.http(status: 409, detail: _) = error { await load() }
            throw error
        }
        guard token == session else { throw CancellationError() }
        await load()
        guard token == session else { throw CancellationError() }
        return result
    }

    func select(_ ref: DecisionRef) {
        showArchived = files.first { $0.id == ref.id }?.archived != nil
        filter = ""
        selection = ref
    }

    func choices(symbols: [String], side: String? = nil, currentOnly: Bool = false) -> [FWDropdownOption<DecisionRef?>] {
        let allowed = Set(symbols)
        return files.filter { (!currentOnly || $0.archived == nil) && (allowed.isEmpty || allowed.contains($0.symbol)) }.flatMap { file in
            file.versions.compactMap { version -> FWDropdownOption<DecisionRef?>? in
                let plan = version.document
                guard (!currentOnly || version.revision == file.revision),
                      side == nil || plan.action.side == side else { return nil }
                let ref = DecisionRef(id: file.id, revision: version.revision)
                return FWDropdownOption(value: ref, label: "\(file.symbol) · \(ref.title) \(plan.action.rawValue) · \(plan.thesis.prefix(18)) · \(file.id.prefix(6))")
            }
        }
    }
}

extension AppModel {
    func openStrategy(_ strategy: String, plan: String? = nil) {
        strategyTarget = (strategy,plan)
        selected = .paper
    }

    func openSource(_ kind: DecisionLink.Kind, _ key: String) {
        sourceTarget = (kind,key)
        selected = switch kind {
        case .backtest: .portfolio
        case .brief: .briefs
        case .campaign: .evolution
        case .tracking: .tracking
        case .ledger: .statements
        case .paper,.order: .paper
        }
    }

    func takeSource(_ kind: DecisionLink.Kind) -> String? {
        guard let target = sourceTarget, target.kind == kind else { return nil }
        sourceTarget = nil
        return target.key
    }

    func openDecision(_ ref: DecisionRef) {
        decisionStore.select(ref)
        assistantOpen = false
        detailSymbol = nil
        assetRoute = nil
        selected = .decisions
    }
}
