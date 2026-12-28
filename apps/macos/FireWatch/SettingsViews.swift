import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var model: AppModel
    let initialSection: String
    @State private var section: String

    init(model: AppModel, initialSection: String = "model") {
        self.model = model
        self.initialSection = initialSection
        _section = State(initialValue: initialSection)
    }

    var body: some View {
        FWPage(
            title: "设置",
            subtitle: "本机研究环境 · 模型连接、Agent 提示词、账户费率与数据口径",
            bar: {
                FWSegmentedControl(
                    options: [
                        FWSegmentedOption(value: "model", label: "模型连接"),
                        FWSegmentedOption(value: "agent", label: "Agent"),
                        FWSegmentedOption(value: "account", label: "账户与费率"),
                        FWSegmentedOption(value: "sources", label: "数据源口径"),
                        FWSegmentedOption(value: "appearance", label: "外观"),
                    ],
                    selection: $section
                )
                .frame(maxWidth: 680, alignment: .leading)
            },
            content: {
                switch section {
                case "model": ModelSettingsView(model: model)
                case "agent": AgentSettingsView(model: model)
                case "account": AccountSettingsView(model: model)
                case "appearance": AppearanceSettingsView()
                default: DataSourcesSettingsView(model: model)
                }
            }
        )
    }
}

struct ModelSettingsView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var settingsStore: SettingsStore
    @State private var provider = "ollama"
    @State private var baseURL = ""
    @State private var modelID = ""
    @State private var label = ""
    @State private var key = ""
    @State private var clearKey = false
    @State private var models: [String] = []

    private var providers: [ModelProviderDTO] { settingsStore.modelSettings?.providers ?? [] }
    private var active: String { settingsStore.modelSettings?.active ?? "ollama" }
    private var loading: Bool { settingsStore.loading }
    private var busy: Bool { settingsStore.busy }
    @State private var error: String?
    @State private var status: String?

    private var current: ModelProviderDTO? { providers.first { $0.id == provider } }

    private var activeProviderName: String {
        providers.first { $0.id == active }?.name ?? active
    }

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "研究模型连接", subtitle: "当前使用：\(activeProviderName)")
                if loading {
                    LoadingBlock(rows: 3)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 324), spacing: FWSpacing.lg, alignment: .topLeading)],
                              spacing: FWSpacing.lg) {
                        FWField("服务商") {
                            FWDropdown(
                                selection: Binding(get: { provider }, set: {
                                    provider = $0
                                    selectProvider()
                                }),
                                options: providers.map { FWDropdownOption(value: $0.id, label: $0.name ?? $0.id) },
                                fillWidth: true
                            )
                        }
                        FWField("接口根地址") {
                            fwInput("https://…/v1", text: $baseURL)
                                .textFieldStyle(FWTextFieldStyle())
                        }
                        FWField("模型 ID") {
                            HStack(spacing: FWSpacing.sm) {
                                fwInput("例如 qwen3:latest", text: $modelID)
                                    .textFieldStyle(FWTextFieldStyle())
                                if !models.isEmpty {
                                    FWDropdown(
                                        selection: $modelID,
                                        options: models.map { FWDropdownOption(value: $0, label: $0) },
                                        placeholder: "选择已发现模型",
                                        fillWidth: true
                                    )
                                }
                            }
                        }
                        FWField("API 密钥") {
                            fwSecret(hasKey ? "已保存，留空继续使用" : "按需填写", text: $key)
                                .textFieldStyle(FWTextFieldStyle())
                        }
                        if provider.hasPrefix("custom") {
                            FWField("连接名称") {
                                fwInput("自定义连接名称", text: $label)
                                    .textFieldStyle(FWTextFieldStyle())
                            }
                        }
                    }
                    .disabled(busy)
                    if hasKey && !requiresKey {
                        Toggle("清除已保存的密钥", isOn: $clearKey).disabled(busy)
                    }
                    if let error {
                        ErrorBanner(text: error, retry: providers.isEmpty ? { Task { await load() } } : nil)
                    } else if let status {
                        StatusMessage(text: status)
                    }
                    FWDivider()
                    HStack(spacing: FWSpacing.sm) {
                        FWIcon("lucide-key-round", size: 14)
                        Text("密钥保存后不会在界面回显。")
                            .fwText(.detail)
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                        Button("拉取模型") { Task { await discover() } }
                            .buttonStyle(.fwSecondary)
                            .disabled(busy || baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("保存并使用") { Task { await save() } }
                            .buttonStyle(.fwPrimary)
                            .disabled(busy || [modelID, baseURL].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                    }
                    .foregroundStyle(FWColors.quiet)
                }
            }
        }
        .frame(maxWidth: 960, alignment: .leading)
        .task { await load() }
    }

    private var hasKey: Bool { current?.hasKey ?? false }
    private var requiresKey: Bool { current?.requiresKey ?? false }

    func load() async {
        await settingsStore.loadModelSettings()
        error = settingsStore.error
        guard error == nil else { return }
        provider = providers.contains { $0.id == active } ? active : providers.first?.id ?? "ollama"
        selectProvider()
    }
    func selectProvider() {
        error = nil
        status = nil
        baseURL = current?.savedUrl ?? current?.baseUrl ?? ""
        modelID = current?.model ?? ""; label = current?.label ?? ""
        key = ""; clearKey = false; models = []
    }
    func discover() async {
        status = nil
        models = await settingsStore.discoverModels(provider: provider, baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: modelID.trimmingCharacters(in: .whitespacesAndNewlines), apiKey: key.isEmpty ? nil : key, clearKey: clearKey,
            label: provider.hasPrefix("custom") ? label : nil)
        error = settingsStore.error
        guard error == nil else { return }
        if models.count == 1 { modelID = models[0] }
        status = models.isEmpty ? "服务商未返回模型，可手动填写模型 ID。" : "已取得 \(models.count) 个模型。"
    }
    func save() async {
        status = nil
        await settingsStore.saveModel(provider: provider, baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: modelID.trimmingCharacters(in: .whitespacesAndNewlines), apiKey: key.isEmpty ? nil : key, clearKey: clearKey,
            label: provider.hasPrefix("custom") ? label : nil)
        error = settingsStore.error
        guard error == nil else { return }
        provider = active
        selectProvider()
        status = settingsStore.status
    }
}

struct AgentSettingsView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var settingsStore: SettingsStore
    @State private var name = "FireWatch Agent"
    @State private var prompt: [String: [String: String]] = [:]

    private var agentPrompt: AgentPromptDTO? { settingsStore.agentPrompt }
    private var blocks: [AgentPromptBlockDTO] { agentPrompt?.blocks ?? [] }
    private var revision: Int { agentPrompt?.revision?.int ?? 0 }
    private var loading: Bool { settingsStore.loading }
    private var busy: Bool { settingsStore.busy }
    @State private var error: String?
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            if let error { ErrorBanner(text: error) { Task { await load() } } }
            if let status { StatusMessage(text: status) }

            if loading {
                FWSection { LoadingBlock(rows: 6) }
            } else {
                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        HStack(spacing: FWSpacing.sm) {
                            Text("Agent 基本配置").fwText(.sectionTitle).foregroundStyle(FWColors.ink)
                            Badge(text: "V\(revision)")
                            Spacer()
                            if busy { ProgressView().controlSize(.small) }
                            Button {
                                importFile()
                            } label: {
                                HStack(spacing: FWSpacing.xs) {
                                    FWIcon("lucide-file-text", size: 13)
                                    Text("导入 Agent 文件")
                                }
                            }
                            .buttonStyle(.fwSecondary)
                            Button {
                                exportFile()
                            } label: {
                                HStack(spacing: FWSpacing.xs) {
                                    FWIcon("lucide-download", size: 13)
                                    Text("导出 Agent.json")
                                }
                            }
                            .buttonStyle(.fwSecondary)
                        }

                        FWField("Agent 名称") {
                            fwInput("FireWatch Agent", text: $name)
                                .textFieldStyle(FWTextFieldStyle())
                        }

                        Text("BROKE 配置只接受纯文本段落。修改会影响后续研究，请保持数据时点与证据边界清晰。")
                            .fwText(.detail)
                            .foregroundStyle(FWColors.quiet)
                    }
                }

                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        SectionHeader(title: "BROKE 提示词段落", subtitle: "共 \(blocks.count) 个模块")
                        ForEach(blocks) { block in
                            let group = block.id
                            let fields = block.fields
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                                    ForEach(fields) { field in
                                        let key = field.id
                                        let binding = Binding<String>(
                                            get: { prompt[group]?[key] ?? "" },
                                            set: { prompt[group, default: [:]][key] = $0 }
                                        )
                                        VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                            HStack {
                                                Text(field.label ?? key)
                                                    .fwText(.cardTitle)
                                                    .foregroundStyle(FWColors.ink)
                                                Spacer()
                                                Text("\(binding.wrappedValue.count) / 520")
                                                    .fwText(.caption)
                                                    .foregroundStyle(binding.wrappedValue.count > 520 ? FWColors.errorText : FWColors.quiet)
                                            }
                                            TextEditor(text: binding)
                                                .fwEditorBox()
                                        }
                                    }
                                }
                                .padding(.top, FWSpacing.md)
                            } label: {
                                HStack(spacing: FWSpacing.sm) {
                                    Text(block.letter ?? "")
                                        .fwText(.cardTitle)
                                        .foregroundStyle(FWColors.accentText)
                                        .frame(width: 24, height: 24)
                                        .background(FWColors.accentDim, in: RoundedRectangle(cornerRadius: FWRadius.pill))
                                    Text(block.label ?? "")
                                        .fwText(.cardTitle)
                                        .foregroundStyle(FWColors.ink)
                                }
                            }
                            .padding(FWSpacing.md)
                            .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                        }
                    }
                }

                HStack(spacing: FWSpacing.md) {
                    HStack(spacing: FWSpacing.xs) {
                        FWIcon(valid ? "lucide-circle-check" : "lucide-triangle-alert", size: 13)
                        Text(valid ? "所有段落非空且长度符合要求" : "段落不能为空，且单段长度不能超过 520 字")
                            .fwText(.detail)
                    }
                    .foregroundStyle(valid ? FWColors.muted : FWColors.warningText)
                    Spacer()
                    Button("恢复默认") { Task { await restoreDefault() } }
                        .buttonStyle(.fwSecondary)
                        .disabled(busy)
                    Button("保存 Agent") { Task { await save() } }
                        .buttonStyle(.fwPrimary)
                        .disabled(busy || !valid)
                }
            }
        }
        .task { await load() }
    }

    var valid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && prompt.values.allSatisfy { $0.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 520 } } }
    func apply(_ dto: AgentPromptDTO) {
        name = dto.name ?? "FireWatch Agent"; prompt = dto.prompt
    }
    func load() async {
        await settingsStore.loadAgentPrompt()
        error = settingsStore.error
        if error == nil, let dto = agentPrompt { apply(dto) }
    }
    func save() async {
        await settingsStore.saveAgentPrompt(revision: revision, name: name, prompt: prompt)
        error = settingsStore.error
        status = error == nil ? settingsStore.status : nil
    }
    func restoreDefault() async {
        guard let defaults = agentPrompt?.defaultPrompt else { return }
        prompt = defaults
        status = "已载入默认内容，点击保存后生效。"
    }
    func importFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json, UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url, let document = try? String(contentsOf: url, encoding: .utf8) else { return }
        Task {
            await settingsStore.importAgentPrompt(document: document)
            error = settingsStore.error
            status = error == nil ? settingsStore.status : nil
            if error == nil, let dto = agentPrompt { apply(dto) }
        }
    }
    func exportFile() {
        Task {
            do {
                let value: JSONValue = try await model.api.requestCodable("/api/agent/Agent.json")
                let data = try JSONEncoder().encode(value)
                let panel = NSSavePanel(); panel.nameFieldStringValue = "Agent.json"; panel.allowedContentTypes = [.json]
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try data.write(to: url); status = "Agent.json 已导出。"
            } catch { self.error = error.fireWatchMessage }
        }
    }
}

struct AccountSettingsView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var settingsStore: SettingsStore
    @State private var buy = "2.5"
    @State private var sell = "2.5"
    @State private var minimum = "5.00"
    @State private var name = ""
    @State private var broker = ""
    @State private var username = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?
    @State private var showCreateForm = false
    @State private var newBroker = ""
    @State private var newName = ""
    @State private var newBuy = "2.5"
    @State private var newSell = "2.5"
    @State private var newMinimum = "5.00"

    private var brokerInfo: BrokerInfoDTO? { settingsStore.brokerInfo }

    private var newFeeInput: AccountFeeInput? {
        AccountFeeInput.parse(buy: newBuy, sell: newSell, minimumYuan: newMinimum)
    }

    private var currentFeeInput: AccountFeeInput? {
        AccountFeeInput.parse(buy: buy, sell: sell, minimumYuan: minimum)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            if let error { ErrorBanner(text: error) }
            if let status { StatusMessage(text: status) }

            if model.userID == nil {
                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "登录或创建本机账户", subtitle: "登录后可在同一用户名下管理多家证券公司的账户与独立费率")
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            FWField("用户名") {
                                fwInput("1–48 个字符", text: $username).textFieldStyle(FWTextFieldStyle())
                            }
                            FWField("密码") {
                                fwSecret("8–128 个字符", text: $password).textFieldStyle(FWTextFieldStyle())
                            }
                            FWField("首个证券公司") {
                                fwInput("例如：模拟证券", text: $broker).textFieldStyle(FWTextFieldStyle())
                            }
                        }
                        Divider().overlay(FWColors.navLine)
                        HStack {
                            Spacer()
                            if busy { ProgressView().controlSize(.small) }
                            Button("注册新账户") { Task { await authenticate("register") } }
                                .buttonStyle(.fwSecondary)
                                .disabled(busy || password.count < 8 || broker.isEmpty)
                            Button("登录") { Task { await authenticate("login") } }
                                .buttonStyle(.fwPrimary)
                                .disabled(busy || password.count < 8 || username.isEmpty)
                        }
                    }
                }
            } else {
                FWSection {
                    HStack(spacing: FWSpacing.md) {
                        FWIcon("lucide-user", size: 18)
                            .foregroundStyle(FWColors.accentText)
                            .frame(width: 40, height: 40)
                            .background(FWColors.accentDim, in: Circle())
                        VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                            Text("已登录用户账户").fwText(.cardTitle).foregroundStyle(FWColors.ink)
                            Text(model.userName).fwText(.body).foregroundStyle(FWColors.ink)
                        }
                        Spacer()
                        Button("退出登录") { Task { await logout() } }
                            .buttonStyle(.fwSecondary)
                            .disabled(busy)
                    }
                }

                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        HStack {
                            SectionHeader(title: "我的证券公司账户", subtitle: "\(model.accounts.count) 个账户 · 每个账户独立费率")
                            Spacer()
                            Button(showCreateForm ? "收起新增" : "新增券商账户") { showCreateForm.toggle() }
                                .buttonStyle(.fwSecondary)
                                .disabled(busy)
                        }
                        if model.accounts.isEmpty {
                            Text("当前用户下暂无证券公司账户，点击下方「新增券商账户」添加。")
                                .fwText(.detail).foregroundStyle(FWColors.quiet)
                        } else {
                            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                ForEach(model.accounts) { item in
                                    Button { selectBrokerageAccount(item.id) } label: {
                                        HStack(spacing: FWSpacing.sm) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.shortLabel).fwText(.body).foregroundStyle(FWColors.ink)
                                                Text(item.feeSummaryText).fwText(.detail).foregroundStyle(FWColors.quiet)
                                            }
                                            Spacer()
                                            if item.id == model.activeAccountID {
                                                FWIcon("lucide-check", size: 14).foregroundStyle(FWColors.accentText)
                                            }
                                        }
                                        .padding(.horizontal, FWSpacing.md)
                                        .frame(minHeight: 44, alignment: .leading)
                                        .background(item.id == model.activeAccountID ? FWColors.accentDim : FWColors.inset,
                                                    in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if showCreateForm {
                            Divider().overlay(FWColors.navLine)
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                HStack(alignment: .top, spacing: FWSpacing.lg) {
                                    FWField("证券公司") {
                                        fwInput("例如：华泰证券", text: $newBroker).textFieldStyle(FWTextFieldStyle())
                                    }
                                    FWField("账户名称") {
                                        fwInput("例如：普通账户A（同一用户下名称唯一）", text: $newName).textFieldStyle(FWTextFieldStyle())
                                    }
                                }
                                feeFields(buy: $newBuy, sell: $newSell, minimum: $newMinimum)
                                HStack {
                                    Spacer()
                                    if busy { ProgressView().controlSize(.small) }
                                    Button("创建并设为当前账户") { Task { await createBrokerageAccount() } }
                                        .buttonStyle(.fwPrimary)
                                        .disabled(busy || newName.trimmingCharacters(in: .whitespaces).isEmpty || newBroker.trimmingCharacters(in: .whitespaces).isEmpty || newFeeInput == nil)
                                }
                            }
                        }
                    }
                }

                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "当前证券账户资料", subtitle: model.account.shortLabel)
                        if model.userID != nil {
                            HStack(alignment: .top, spacing: FWSpacing.lg) {
                                FWField("账户名称") {
                                    fwInput("账户名称", text: $name).textFieldStyle(FWTextFieldStyle())
                                }
                                FWField("证券公司") {
                                    fwInput("证券公司", text: $broker).textFieldStyle(FWTextFieldStyle())
                                }
                            }
                            HStack {
                                Spacer()
                                Button("保存账户资料") { Task { await saveAccount() } }
                                    .buttonStyle(.fwPrimary)
                                    .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty || broker.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }

                        Divider().overlay(FWColors.navLine)
                        SectionHeader(title: "当前券商账户模拟费率", subtitle: "仅作用于 \(model.account.broker) · \(model.account.name)，不影响其他券商账户")
                        if model.userID != nil {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                feeFields(buy: $buy, sell: $sell, minimum: $minimum)
                                Text("1 基点 = 0.01%（万分之一）。费率保存后仅对之后提交的模拟成交生效。")
                                    .fwText(.detail)
                                    .foregroundStyle(FWColors.quiet)
                            }
                            HStack {
                                Spacer()
                                if busy { ProgressView().controlSize(.small) }
                                Button("保存该账户费率") { Task { await saveFees() } }
                                    .buttonStyle(.fwPrimary)
                                    .disabled(busy || currentFeeInput == nil)
                            }
                        }
                    }
                }
                if model.userID != nil, model.accounts.contains(where: { $0.id == model.activeAccountID }) {
                    StatementView(account: model.activeAccountID, label: model.account.shortLabel, api: model.api)
                        .id(model.activeAccountID)
                }
            }
        }
        .task(id: model.activeAccountID) { load() }
        .onChange(of: model.accounts) { _, _ in load() }
    }

    func load() {
        guard model.userID != nil else { return }
        name = model.account.name
        broker = model.account.broker
        if let b = model.account.buyBps { buy = Self.formatNumber(b) }
        if let s = model.account.sellBps { sell = Self.formatNumber(s) }
        if let m = model.account.minimumCents { minimum = String(format: "%.2f", Double(m) / 100) }
    }

    static func formatNumber(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", value) : String(format: "%g", value)
    }

    func selectBrokerageAccount(_ id: String) {
        guard id != model.activeAccountID else { return }
        model.changeAccount(id)
        load()
    }

    func createBrokerageAccount() async {
        guard let fees = newFeeInput else { return }
        busy = true; error = nil; status = nil
        defer { busy = false }
        do {
            let created = try await settingsStore.createAccount(
                name: newName.trimmingCharacters(in: .whitespacesAndNewlines),
                broker: newBroker.trimmingCharacters(in: .whitespacesAndNewlines),
                buyBps: fees.buyBps, sellBps: fees.sellBps, minimumCents: fees.minimumCents
            )
            await model.refreshSession()
            model.changeAccount(created.id)
            newBroker = ""; newName = ""
            showCreateForm = false
            status = "已新增证券公司账户「\(created.broker) · \(created.name)」，并设为当前账户。"
            load()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
            await model.refreshSession()
        }
    }

    private func feeFields(buy: Binding<String>, sell: Binding<String>, minimum: Binding<String>) -> some View {
        let rateError = "请输入 0 至 10000，最多两位小数。"
        return HStack(alignment: .top, spacing: FWSpacing.lg) {
            FWField("买入费率（基点）", error: AccountFeeInput.rate(buy.wrappedValue) == nil ? rateError : nil) {
                fwInput("2.5", text: buy).textFieldStyle(FWTextFieldStyle())
            }
            FWField("卖出费率（基点）", error: AccountFeeInput.rate(sell.wrappedValue) == nil ? rateError : nil) {
                fwInput("2.5", text: sell).textFieldStyle(FWTextFieldStyle())
            }
            FWField("最低费用（元）", error: Money.cents(from: minimum.wrappedValue) == nil ? "请输入非负金额，最多两位小数。" : nil) {
                fwInput("5.00", text: minimum).textFieldStyle(FWTextFieldStyle())
            }
        }
    }

    func saveFees() async {
        guard let fees = currentFeeInput else { return }
        busy = true; error = nil; status = nil
        defer { busy = false }
        do {
            let updated = try await settingsStore.saveFees(
                accountID: model.activeAccountID, buyBps: fees.buyBps, sellBps: fees.sellBps, minimumCents: fees.minimumCents
            )
            await model.refreshSession()
            buy = Self.formatNumber(updated.buyBps?.double ?? fees.buyBps)
            sell = Self.formatNumber(updated.sellBps?.double ?? fees.sellBps)
            if let m = updated.minimum?.int { minimum = String(format: "%.2f", Double(m) / 100) }
            status = "已保存「\(model.account.broker) · \(model.account.name)」的买入、卖出与最低费率。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func saveAccount() async {
        busy = true; error = nil; status = nil
        defer { busy = false }
        do {
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanBroker = broker.trimmingCharacters(in: .whitespacesAndNewlines)
            try await settingsStore.saveAccount(accountID: model.activeAccountID, name: cleanName, broker: cleanBroker)
            await model.refreshSession()
            status = "账户资料已保存。"
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func authenticate(_ action: String) async {
        busy = true; error = nil; password = password.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await model.authenticateIdentity(action: action, username: username, password: password, broker: broker)
            await model.refreshSession(); status = action == "login" ? "登录成功。" : "本机账户已创建。"
            password = ""
        } catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
        busy = false
    }

    func logout() async {
        busy = true
        do { try await model.logoutIdentity(); status = "已退出登录。" }
        catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
        busy = false
    }
}

struct DataSourcesSettingsView: View {
    @ObservedObject var model: AppModel
    @State private var catalog: CatalogDTO?
    @State private var error: String?

    private var sources: [SourceProfileDTO] { catalog?.sourceProfiles ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            if let error { ErrorBanner(text: error) { Task { await load() } } }

            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    SectionHeader(title: "行情与研究来源", subtitle: "价格保留交易日、时间戳、币种、复权方式与来源")
                    if catalog == nil {
                        LoadingBlock(rows: 3)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                            ForEach(sources) { source in
                                let mode = source.mode ?? ""
                                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                    HStack(alignment: .top, spacing: FWSpacing.sm) {
                                        Text(source.name ?? "")
                                            .fwText(.cardTitle)
                                            .foregroundStyle(FWColors.ink)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: FWSpacing.xs)
                                        if !mode.isEmpty { Badge(text: mode) }
                                    }
                                    Text(source.coverage ?? "")
                                        .fwText(.detail)
                                        .foregroundStyle(FWColors.quiet)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(FWSpacing.md)
                                .frame(maxWidth: .infinity, minHeight: 92, maxHeight: .infinity, alignment: .topLeading)
                                .fwInset()
                            }
                        }
                    }
                }
            }

            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "数据口径与边界")
                    SettingsPolicyRow(icon: "lucide-shield-check", text: "行情缺失或过期时显示为不可用，不以 0 代替。")
                    SettingsPolicyRow(icon: "lucide-info", text: "研究索引只保存研报元数据，原文始终链接到发布机构。")
                    Divider().overlay(FWColors.navLine)
                    HStack {
                        Text(sources.isEmpty ? "正在读取来源档案…" : "已列出 \(sources.count) 个来源档案")
                            .fwText(.detail)
                            .foregroundStyle(FWColors.quiet)
                        Spacer()
                        Link("查看市场数据口径", destination: URL(string: "https://github.com/Ryuchen/FireWatch/blob/main/docs/market-data.md")!)
                            .fwText(.label)
                            .foregroundStyle(FWColors.accentText)
                    }
                }
            }
        }
        .task { await load() }
    }

    func load() async {
        do { catalog = try await model.api.requestCodable("/api/research-catalog") } catch { self.error = error.fireWatchMessage }
    }
}

private struct SettingsPolicyRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: FWSpacing.sm) {
            FWIcon(icon, size: 14)
                .foregroundStyle(FWColors.accentText)
                .padding(.top, 2)
            Text(text)
                .fwText(.detail)
                .foregroundStyle(FWColors.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AppearanceSettingsView: View {
    @AppStorage("fw-theme") private var themeMode = "system"

    private let swatches: [(String, Color)] = [
        ("工作区", FWColors.canvas), ("侧栏", FWColors.navSurface), ("浮层", FWColors.panel),
        ("边框", FWColors.border), ("主操作", FWColors.accent), ("正文", FWColors.ink),
        ("说明", FWColors.quiet), ("上涨", FWColors.upText), ("下跌", FWColors.downText)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xxl) {
            FWSection {
                HStack {
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        SectionHeader(title: "界面外观")
                        Text("当前为\(FWTheme.label(themeMode))，切换后立即应用到整个工作台。")
                            .fwText(.detail).foregroundStyle(FWColors.quiet)
                    }
                    Spacer()
                    FWSegmentedControl(
                        options: ["light", "dark", "system"].map { FWSegmentedOption(value: $0, label: FWTheme.label($0)) },
                        selection: $themeMode
                    )
                    .frame(width: 268)
                }
            }
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    SectionHeader(title: "配色对照", subtitle: "行情沿用红涨绿跌")
                    palette(title: "浅色", appearance: .aqua)
                    palette(title: "深色", appearance: .darkAqua)
                }
            }
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "当前配色")
                    HStack(spacing: FWSpacing.sm) {
                        ForEach(swatches, id: \.0) { name, color in
                            sample(name, color: color)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 960, alignment: .leading)
    }

    private func palette(title: String, appearance: NSAppearance.Name) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            Text(title).fwText(.cardTitle)
            HStack(spacing: FWSpacing.sm) {
                ForEach(swatches, id: \.0) { name, color in
                    let value = hex(color, appearance: appearance)
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        sample(name, color: Color(hex: value))
                        Text(value).fwText(.caption).monospacedDigit().foregroundStyle(FWColors.quiet)
                    }
                }
            }
        }
    }

    private func sample(_ name: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            RoundedRectangle(cornerRadius: FWRadius.control).fill(color).frame(height: 36)
                .overlay(RoundedRectangle(cornerRadius: FWRadius.control).strokeBorder(FWColors.border))
            Text(name).fwText(.label).foregroundStyle(FWColors.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hex(_ color: Color, appearance: NSAppearance.Name) -> String {
        var rgb: NSColor?
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            rgb = NSColor(color).usingColorSpace(.sRGB)
        }
        guard let rgb else { return "—" }
        return "#" + [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            .map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }
}
