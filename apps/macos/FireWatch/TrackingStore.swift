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

    func loadTasks(account: String) async {
        loading = true; error = nil
        do {
            tasks = try await apiProvider().requestCodable("/api/tracking/tasks", account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func toggleTask(id: String, enabled: Bool, account: String) async {
        do {
            _ = try await apiProvider().request("/api/tracking/tasks/\(id)", method: "PATCH", body: .object(["enabled": .boolean(enabled)]), account: account)
            await loadTasks(account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func runTask(id: String, account: String) async {
        do {
            _ = try await apiProvider().request("/api/tracking/tasks/\(id)/runs", method: "POST", body: .object([:]), account: account)
            status = "任务已触发运行。"
            await loadTasks(account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func saveTask(id: String, frequency: String, time: String, weekday: Int?, account: String) async {
        do {
            var body: [String: JSONValue] = ["frequency": .text(frequency), "time": .text(time)]
            if let weekday { body["weekday"] = .number(Double(weekday)) }
            _ = try await apiProvider().request("/api/tracking/tasks/\(id)", method: "PATCH", body: .object(body), account: account)
            status = "任务已更新。"
            await loadTasks(account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func loadRuns(taskID: String, before: Int?, account: String) async {
        loading = true; error = nil
        do {
            var path = "/api/tracking/tasks/\(taskID)/runs"
            if let before { path += "?before=\(before)" }
            let payload: TrackingRunsDTO = try await apiProvider().requestCodable(path, account: account)
            runs = payload.runs
            runsBefore = payload.before?.value
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func loadRunResult(taskID: String, runID: Int, account: String) async {
        do {
            let payload: TrackingRunResultDTO = try await apiProvider().requestCodable("/api/tracking/tasks/\(taskID)/runs/\(runID)", account: account)
            runResult = payload.result
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}