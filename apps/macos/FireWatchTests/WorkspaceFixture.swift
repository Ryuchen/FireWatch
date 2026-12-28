import XCTest
@testable import FireWatch

extension XCTestCase {
    func fixture() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: XCTUnwrap(Bundle.module.url(forResource:"Fixtures",withExtension:nil)), to: home)
        addTeardownBlock { try FileManager.default.removeItem(at: home) }
        try WorkspaceDatabase.prepare(in: home)
        for name in ["market","tracking"] {
            let db = try WorkspaceDatabase(file: home.appendingPathComponent(name+".sqlite3"),write: true)
            let sql = try String(contentsOf: home.appendingPathComponent(name+".sql"),encoding: .utf8)
            for line in sql.split(separator:"\n") { try db.rows(String(line)) }
        }
        return home
    }

    @MainActor func clients() async throws -> (APIClient,APIClient,URL) {
        let home = try fixture()
        let (first,second) = await windows(home)
        return (first,second,home)
    }

    @MainActor func windows(_ home: URL, id: String = UUID().uuidString.lowercased()) async -> (APIClient,APIClient) {
        let session = APIClient.Session()
        let first = APIClient(clientID:id,session:session)
        let second = APIClient(clientID:id,session:session)
        for window in [first,second] {
            let reports = NativeReports(bundle:home.appendingPathComponent("reports.json"),
                                        cache:home.appendingPathComponent("cache.json")) { throw APIError.offline }
            await window.useWorkspace(NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3")),reports:reports)
        }
        return (first,second)
    }
}
