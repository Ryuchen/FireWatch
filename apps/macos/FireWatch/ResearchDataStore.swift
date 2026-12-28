import Foundation

@MainActor
final class ResearchDataStore: ObservableObject {
    @Published var briefs: [BriefListItemDTO] = []
    @Published var briefDetail: BriefDetailDTO?
    @Published var schedule: StationScheduleDTO?
    @Published var portfolios: [PortfolioDTO] = []
    @Published var modelSettings: ModelSettingsDTO?
    @Published var researchReports: [ResearchReport] = []
    @Published var researchTotal = 0
    @Published var researchInstitutions: [String] = []
    @Published var skills: [Skill] = []
    @Published var catalog: CatalogDTO?
    @Published var loading = false
    @Published var busy = false
    @Published var error: String?
    @Published var status: String?

    private let apiProvider: @MainActor () -> APIClient

    init(apiProvider: @escaping @MainActor () -> APIClient) {
        self.apiProvider = apiProvider
    }

    private var briefScope = ""
    private var opening: Int?

    func loadBriefs(market: Market, account: String) async {
        let scope = market.rawValue + ":" + account
        if scope != briefScope {
            briefScope = scope
            briefs = []
            briefDetail = nil
            opening = nil
            schedule = nil
            status = nil
        }
        loading = true; error = nil
        do {
            let page: BriefListResponseDTO = try await apiProvider().requestCodable("/api/station/briefs?market=\(market.rawValue)", account: account)
            let catalog: CatalogDTO = try await apiProvider().requestCodable("/api/research-catalog")
            let schedule: StationScheduleDTO? = market == .CN
                ? try await apiProvider().requestCodable("/api/station/schedule", account: account) : nil
            guard scope == briefScope else { return }
            briefs = page.reports
            self.catalog = catalog
            self.schedule = schedule
        } catch {
            guard scope == briefScope else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func openBrief(id: Int, account: String) async {
        opening = id
        briefDetail = nil
        error = nil
        do {
            let detail: BriefDetailDTO = try await apiProvider().requestCodable("/api/station/briefs/\(id)", account: account)
            guard opening == id else { return }
            briefDetail = detail
        } catch {
            guard opening == id else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func generateBrief(kind: String, market: Market, account: String, boards: [String], watch: [String], daily: Bool, useModel: Bool, planDay: String?) async {
        let initial = briefScope
        defer { busy = false }
        busy = true; error = nil; status = nil
        do {
            var fields: [String: JSONValue] = ["kind": .text(kind), "boards": .array(boards.map(JSONValue.text)),
                "watch": .array(watch.map(JSONValue.text)), "daily": .boolean(daily), "model": .boolean(useModel),
                "market": .text(market.rawValue)]
            if kind == "pre", market != .CN, let planDay, !planDay.isEmpty { fields["plan_day"] = .text(planDay) }
            let created: BriefCreateDTO = try await apiProvider().requestCodable("/api/station/briefs", method: "POST", body: .object(fields), account: account)
            guard initial == briefScope else { return }
            status = "报告已保存到当前账户（编号 \(created.id)）。"
            await loadBriefs(market: market, account: account)
        } catch {
            guard initial == briefScope else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func saveSchedule(enabled: Bool, pre: String, post: String, boards: [String], watch: [String], daily: Bool, account: String) async {
        let initial = briefScope
        defer { busy = false }
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/station/schedule", method: "PUT",
                body: .object(["enabled": .boolean(enabled), "pre": .text(pre), "post": .text(post),
                    "boards": .array(boards.map(JSONValue.text)), "watch": .array(watch.map(JSONValue.text)), "daily": .boolean(daily)]), account: account)
            guard initial == briefScope else { return }
            status = "交易日定时已保存。"
            await loadBriefs(market: .CN, account: account)
        } catch {
            guard initial == briefScope else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func loadPortfolios(account: String) async {
        do {
            let portfoliosPayload: PortfoliosDTO = try await apiProvider().requestCodable("/api/identity/portfolios", account: account)
            portfolios = portfoliosPayload.portfolios
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func loadModelSettings() async {
        do {
            modelSettings = try await apiProvider().requestCodable("/api/model-settings")
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func switchModel(id: String) async {
        busy = true; error = nil; status = nil
        do {
            _ = try await apiProvider().request("/api/model-settings/active/\(id)", method: "PUT", body: .object([:]))
            status = "模型已切换。"
            await loadModelSettings()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }

    func searchResearch(query: String, institution: String, limit: Int, offset: Int) async {
        loading = true; error = nil
        do {
            let payload = try await apiProvider().searchReports(query: query, institution: institution, limit: limit, offset: offset)
            researchReports = payload["items"]?.arrayValue?.compactMap(ResearchReport.init(value:)) ?? []
            researchTotal = payload["total"]?.intValue ?? researchReports.count
            researchInstitutions = payload["institutions"]?.arrayValue?.compactMap(\.stringValue) ?? []
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func loadSkills(account: String) async {
        loading = true; error = nil
        do {
            let payload = try await apiProvider().request("/api/agent/skills", account: account)
            skills = payload.arrayValue?.compactMap(Skill.init(value:)) ?? []
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func toggleSkill(id: String, enabled: Bool, account: String) async {
        do {
            _ = try await apiProvider().request("/api/agent/skills/\(id)", method: "PUT", body: .object(["enabled": .boolean(enabled)]), account: account)
            await loadSkills(account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func removeSkill(id: String, account: String) async {
        do {
            _ = try await apiProvider().request("/api/agent/skills/\(id)", method: "DELETE", body: .object([:]), account: account)
            await loadSkills(account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func importSkill(url: String?, text: String?, account: String) async {
        busy = true; error = nil; status = nil
        do {
            var body: [String: JSONValue] = [:]
            if let url, !url.isEmpty { body["url"] = .text(url) }
            if let text, !text.isEmpty { body["text"] = .text(text) }
            _ = try await apiProvider().request("/api/agent/skills", method: "POST", body: .object(body), account: account)
            status = "技能已导入。"
            await loadSkills(account: account)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        busy = false
    }
}
