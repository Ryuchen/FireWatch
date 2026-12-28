import Foundation

@MainActor
final class TrackingStore: ObservableObject {
    @Published var tasks: [TrackingTaskDTO] = []
    @Published var runs: [TrackingRunDTO] = []
    @Published var runsBefore: Int?
    @Published var runResult: TrackingResultBodyDTO?
    @Published var loading = false
    @Published var error: String?
    @Published var status: String?

    private let apiProvider: @MainActor () -> APIClient

    init(apiProvider: @escaping @MainActor () -> APIClient) {
        self.apiProvider = apiProvider
    }

    private var session = UUID()
    private var historyRequest = UUID()
    private var resultRequest = UUID()
    private var scope: String?
    func reset(_ account: String) {
        session = UUID()
        scope = account
        tasks = []
        runs = []
        runsBefore = nil
        runResult = nil
        status = nil
        error = nil
        loading = false
    }

    func loadTasks(account: String) async {
        if scope != account { reset(account) }
        loading = true; error = nil
        let token = session
        do {
            let result: [TrackingTaskDTO] = try await apiProvider().requestCodable("/api/tracking/tasks", account: account)
            guard token == session else { return }
            tasks = result
        } catch {
            guard token == session else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func toggleTask(id: String, enabled: Bool, account: String) async {
        let token = session
        do {
            _ = try await apiProvider().request("/api/tracking/tasks/\(id)", method: "PATCH", body: .object(["enabled": .boolean(enabled)]), account: account)
            guard token == session else { return }
            await loadTasks(account: account)
        } catch {
            guard token == session else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func runTask(id: String, account: String) async {
        let token = session
        do {
            _ = try await apiProvider().request("/api/tracking/tasks/\(id)/runs", method: "POST", body: .object([:]), account: account)
            guard token == session else { return }
            status = "任务已触发运行。"
            await loadTasks(account: account)
        } catch {
            guard token == session else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func saveTask(id: String, frequency: String, time: String, weekday: Int?, account: String) async {
        let token = session
        do {
            var body: [String: JSONValue] = ["frequency": .text(frequency), "time": .text(time)]
            if let weekday { body["weekday"] = .number(Double(weekday)) }
            _ = try await apiProvider().request("/api/tracking/tasks/\(id)", method: "PATCH", body: .object(body), account: account)
            guard token == session else { return }
            status = "任务已更新。"
            await loadTasks(account: account)
        } catch {
            guard token == session else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func loadRuns(taskID: String, before: Int?, account: String) async {
        if before == nil {
            runs = []
            runsBefore = nil
            runResult = nil
            resultRequest = UUID()
        }
        loading = true; error = nil
        let token = session
        let request = UUID()
        historyRequest = request
        do {
            var path = "/api/tracking/tasks/\(taskID)/runs"
            if let before { path += "?before=\(before)" }
            let payload: TrackingRunsDTO = try await apiProvider().requestCodable(path, account: account)
            guard token == session, request == historyRequest else { return }
            runs += payload.runs
            runsBefore = payload.before?.value
        } catch {
            guard token == session, request == historyRequest else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func loadRunResult(taskID: String, runID: Int, account: String) async {
        let token = session
        let request = UUID()
        resultRequest = request
        runResult = nil
        error = nil
        do {
            let payload: TrackingRunResultDTO = try await apiProvider().requestCodable("/api/tracking/tasks/\(taskID)/runs/\(runID)", account: account)
            guard token == session, request == resultRequest else { return }
            runResult = payload.result
        } catch {
            guard token == session, request == resultRequest else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}
