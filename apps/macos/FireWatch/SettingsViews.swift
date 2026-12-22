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
    @State private var providers: [JSONValue] = []
    @State private var active = ""
    @State private var provider = "ollama"
    @State private var baseURL = ""
    @State private var modelID = ""
    @State private var label = ""
    @State private var key = ""
    @State private var clearKey = false
    @State private var hasKey = false
    @State private var requiresKey = false
    @State private var models: [String] = []
    @State private var loading = true
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    var current: JSONValue? { providers.first { $0["id"]?.stringValue == provider } }

    private var activeProviderName: String {
        current?["name"]?.stringValue ?? current?["id"]?.stringValue ?? provider
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            if let error { ErrorBanner(text: error) { Task { await load() } } }
            if let status { StatusMessage(text: status) }

            if loading {
                GlassPanel { LoadingBlock(rows: 4) }
            } else {
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        HStack(alignment: .center, spacing: FWSpacing.sm) {
                            FWIcon("lucide-server", size: 15)
                                .foregroundStyle(FWColors.accent)
                            SectionHeader(title: "研究模型连接", subtitle: "当前使用：\(activeProviderName)")
                        }

                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            FWFormRow(label: "服务商") {
                                FWDropdown(
                                    selection: Binding(
                                        get: { provider },
                                        set: { newValue in
                                            provider = newValue
                                            selectProvider()
                                        }
                                    ),
                                    options: providers.map {
                                        FWDropdownOption(
                                            value: $0["id"]?.stringValue ?? "",
                                            label: $0["name"]?.stringValue ?? $0["id"]?.stringValue ?? ""
                                        )
                                    },
                                    minWidth: 240
                                )
                            }

                            if provider.hasPrefix("custom") {
                                FWFormRow(label: "连接名称") {
                                    TextField("自定义连接名称", text: $label)
                                        .textFieldStyle(GlassTextFieldStyle())
                                }
                            }

                            FWFormRow(label: "接口根地址") {
                                TextField("https://…/v1", text: $baseURL)
                                    .textFieldStyle(GlassTextFieldStyle())
                            }

                            FWFormRow(label: "API 密钥") {
                                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                    SecureField(hasKey ? "已保存，留空继续使用" : "按需填写", text: $key)
                                        .textFieldStyle(GlassTextFieldStyle())
                                    if hasKey && !requiresKey {
                                        Toggle("清除已保存的密钥", isOn: $clearKey)
                                            .font(FWTypography.caption)
                                            .foregroundStyle(FWColors.muted)
                                    }
                                }
                            }

                            FWFormRow(label: "模型 ID") {
                                HStack(spacing: FWSpacing.sm) {
                                    TextField("例如 qwen3:latest", text: $modelID)
                                        .textFieldStyle(GlassTextFieldStyle())
                                    if !models.isEmpty {
                                        FWDropdown(
                                            selection: $modelID,
                                            options: models.map { FWDropdownOption(value: $0, label: $0) },
                                            placeholder: "选择已发现模型",
                                            minWidth: 180
                                        )
                                    }
                                }
                            }
                        }

                        Divider().overlay(FWColors.navLine)

                        HStack(spacing: FWSpacing.sm) {
                            HStack(spacing: FWSpacing.xs) {
                                FWIcon("lucide-key-round", size: 12)
                                Text("密钥仅提交至本机后端保存，界面不会读取或回显。")
                                    .font(FWTypography.caption)
                            }
                            .foregroundStyle(FWColors.quiet)
                            Spacer()
                            if busy { ProgressView().controlSize(.small) }
                            Button("拉取模型") { Task { await discover() } }
                                .buttonStyle(FWSecondaryButtonStyle())
                                .disabled(busy || baseURL.isEmpty)
                            Button("保存并使用") { Task { await save() } }
                                .buttonStyle(FWPrimaryButtonStyle())
                                .disabled(busy || modelID.isEmpty || baseURL.isEmpty)
                        }
                    }
                }
            }
        }
        .task { await load() }
    }

    func load() async {
        loading = true; error = nil
        do {
            let value = try await model.api.request("/api/model-settings")
            providers = value["providers"]?.arrayValue ?? []; active = value["active"]?.stringValue ?? "ollama"
            provider = providers.contains { $0["id"]?.stringValue == active } ? active : providers.first?["id"]?.stringValue ?? "ollama"
            selectProvider()
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }
    func selectProvider() {
        baseURL = current?["saved_url"]?.stringValue ?? current?["base_url"]?.stringValue ?? ""
        modelID = current?["model"]?.stringValue ?? ""; label = current?["label"]?.stringValue ?? ""
        hasKey = current?["has_key"]?.boolValue ?? false; requiresKey = current?["requires_key"]?.boolValue ?? false
        key = ""; clearKey = false; models = []
    }
    func draftBody() -> JSONValue {
        var fields: [String: JSONValue] = ["provider": .text(provider), "base_url": .text(baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
            "model": .text(modelID.trimmingCharacters(in: .whitespacesAndNewlines)), "api_key": .text(key), "clear_key": .boolean(clearKey)]
        if provider.hasPrefix("custom") { fields["label"] = .text(label) }
        return .object(fields)
    }
    func discover() async {
        busy = true; error = nil; status = nil
        do {
            let value = try await model.api.request("/api/model-settings/models", method: "POST", body: draftBody())
            models = value["models"]?.arrayValue?.compactMap(\.stringValue) ?? []
            if models.count == 1 { modelID = models[0] }
            status = models.isEmpty ? "服务商未返回模型，可手动填写模型 ID。" : "已取得 \(models.count) 个模型。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func save() async {
        busy = true; error = nil; status = nil
        do {
            let value = try await model.api.request("/api/model-settings", method: "PUT", body: draftBody())
            providers = value["providers"]?.arrayValue ?? []; active = value["active"]?.stringValue ?? provider
            provider = active; selectProvider(); status = "模型设置已保存，研究请求将使用当前连接。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
}

struct AgentSettingsView: View {
    @ObservedObject var model: AppModel
    @State private var revision = 0
    @State private var name = "FireWatch Agent"
    @State private var prompt: [String: [String: String]] = [:]
    @State private var blocks: [JSONValue] = []
    @State private var loading = true
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            if let error { ErrorBanner(text: error) { Task { await load() } } }
            if let status { StatusMessage(text: status) }

            if loading {
                GlassPanel { LoadingBlock(rows: 6) }
            } else {
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        HStack(spacing: FWSpacing.sm) {
                            Text("Agent 基本配置").font(FWTypography.sectionTitle).foregroundStyle(FWColors.ink)
                            Badge(text: "V\(revision)", tone: FWColors.accent)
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
                            .buttonStyle(FWSecondaryButtonStyle())
                            Button {
                                exportFile()
                            } label: {
                                HStack(spacing: FWSpacing.xs) {
                                    FWIcon("lucide-download", size: 13)
                                    Text("导出 Agent.json")
                                }
                            }
                            .buttonStyle(FWSecondaryButtonStyle())
                        }

                        FWFormRow(label: "Agent 名称") {
                            TextField("FireWatch Agent", text: $name)
                                .textFieldStyle(GlassTextFieldStyle())
                        }

                        Text("BROKE 配置只接受纯文本段落。修改会影响后续研究，请保持数据时点与证据边界清晰。")
                            .font(FWTypography.caption)
                            .foregroundStyle(FWColors.muted)
                    }
                }

                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        SectionHeader(title: "BROKE 提示词段落", subtitle: "共 \(blocks.count) 个模块")
                        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                            let group = block["id"]?.stringValue ?? ""
                            let fields = block["fields"]?.arrayValue ?? []
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                                    ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                                        let key = field["id"]?.stringValue ?? ""
                                        let binding = Binding<String>(
                                            get: { prompt[group]?[key] ?? "" },
                                            set: { prompt[group, default: [:]][key] = $0 }
                                        )
                                        VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                            HStack {
                                                Text(field["label"]?.stringValue ?? key)
                                                    .font(FWTypography.bodySemibold)
                                                    .foregroundStyle(FWColors.ink)
                                                Spacer()
                                                Text("\(binding.wrappedValue.count) / 520")
                                                    .font(FWTypography.caption)
                                                    .foregroundStyle(binding.wrappedValue.count > 520 ? FWColors.up : FWColors.quiet)
                                            }
                                            TextEditor(text: binding)
                                                .font(FWTypography.body)
                                                .scrollContentBackground(.hidden)
                                                .padding(FWSpacing.sm)
                                                .frame(minHeight: 88)
                                                .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.control))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: FWRadius.control)
                                                        .stroke(FWColors.lighterBorder, lineWidth: 1)
                                                )
                                        }
                                    }
                                }
                                .padding(.top, FWSpacing.md)
                            } label: {
                                HStack(spacing: FWSpacing.sm) {
                                    Text(block["letter"]?.stringValue ?? "")
                                        .font(FWTypography.bodySemibold)
                                        .foregroundStyle(FWColors.accent)
                                        .frame(width: 24, height: 24)
                                        .background(FWColors.accentDim, in: RoundedRectangle(cornerRadius: FWRadius.pill))
                                    Text(block["label"]?.stringValue ?? "")
                                        .font(FWTypography.bodySemibold)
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
                            .font(FWTypography.caption)
                    }
                    .foregroundStyle(valid ? FWColors.muted : FWColors.warning)
                    Spacer()
                    Button("恢复默认") { Task { await restoreDefault() } }
                        .buttonStyle(FWSecondaryButtonStyle())
                        .disabled(busy)
                    Button("保存 Agent") { Task { await save() } }
                        .buttonStyle(FWPrimaryButtonStyle())
                        .disabled(busy || !valid)
                }
            }
        }
        .task { await load() }
    }

    var valid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && prompt.values.allSatisfy { $0.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 520 } } }
    func apply(_ value: JSONValue) {
        revision = value["revision"]?.intValue ?? 0; name = value["name"]?.stringValue ?? "FireWatch Agent"; blocks = value["blocks"]?.arrayValue ?? []
        prompt = value["prompt"]?.objectValue?.mapValues { $0.objectValue?.compactMapValues(\.stringValue) ?? [:] } ?? [:]
    }
    func load() async {
        loading = true; error = nil
        do { apply(try await model.api.request("/api/agent/prompt")) } catch { self.error = error.fireWatchMessage }
        loading = false
    }
    func save() async {
        busy = true; error = nil
        do {
            let value = JSONValue.object(prompt.mapValues { .object($0.mapValues(JSONValue.text)) })
            apply(try await model.api.request("/api/agent/prompt", method: "PUT", body: .object(["revision": .number(Double(revision)), "name": .text(name), "prompt": value])))
            status = "Agent 已保存为 V\(revision)。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func restoreDefault() async {
        guard let value = try? await model.api.request("/api/agent/prompt"), let defaults = value["default"]?.objectValue else { return }
        prompt = defaults.mapValues { $0.objectValue?.compactMapValues(\.stringValue) ?? [:] }
        status = "已载入默认内容，点击保存后生效。"
    }
    func importFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json, UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url, let document = try? String(contentsOf: url, encoding: .utf8) else { return }
        Task {
            busy = true; error = nil
            do {
                let value = try await model.api.request("/api/agent/prompt/import", method: "POST", body: .object(["document": .text(document)]))
                name = value["name"]?.stringValue ?? name
                prompt = value["prompt"]?.objectValue?.mapValues { $0.objectValue?.compactMapValues(\.stringValue) ?? [:] } ?? [:]
                status = "文件已校验，点击保存后生效。"
            } catch { self.error = error.fireWatchMessage }
            busy = false
        }
    }
    func exportFile() {
        Task {
            do {
                let value = try await model.api.request("/api/agent/Agent.json")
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
    @State private var chain: JSONValue?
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

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            if let error { ErrorBanner(text: error) }
            if let status { StatusMessage(text: status) }

            if model.userID == nil {
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "登录或创建本机账户", subtitle: "用于跨会话保留你的账户与研究设置")
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            FWFormRow(label: "用户名") {
                                TextField("1–48 个字符", text: $username).textFieldStyle(GlassTextFieldStyle())
                            }
                            FWFormRow(label: "密码") {
                                SecureField("8–128 个字符", text: $password).textFieldStyle(GlassTextFieldStyle())
                            }
                            FWFormRow(label: "首个证券公司") {
                                TextField("例如：模拟证券", text: $broker).textFieldStyle(GlassTextFieldStyle())
                            }
                        }
                        Divider().overlay(FWColors.navLine)
                        HStack(spacing: FWSpacing.sm) {
                            Spacer()
                            if busy { ProgressView().controlSize(.small) }
                            Button("注册新账户") { Task { await authenticate("register") } }
                                .buttonStyle(FWSecondaryButtonStyle())
                                .disabled(busy || password.count < 8 || broker.isEmpty)
                            Button("登录") { Task { await authenticate("login") } }
                                .buttonStyle(FWPrimaryButtonStyle())
                                .disabled(busy || password.count < 8)
                        }
                    }
                }
            } else {
                GlassPanel {
                    HStack(spacing: FWSpacing.md) {
                        FWIcon("lucide-user", size: 18)
                            .foregroundStyle(FWColors.accent)
                            .frame(width: 40, height: 40)
                            .background(FWColors.accentDim, in: Circle())
                        VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                            Text("已登录账户").font(FWTypography.cardTitle).foregroundStyle(FWColors.ink)
                            Text(model.userName).font(FWTypography.caption).foregroundStyle(FWColors.muted)
                        }
                        Spacer()
                        Button("退出登录") { Task { await logout() } }
                            .buttonStyle(FWSecondaryButtonStyle())
                            .disabled(busy)
                    }
                }
            }

            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    SectionHeader(title: "当前证券账户", subtitle: model.account.id)
                    if model.userID != nil {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            FWFormRow(label: "账户名称") {
                                TextField("账户名称", text: $name).textFieldStyle(GlassTextFieldStyle())
                            }
                            FWFormRow(label: "证券公司") {
                                TextField("证券公司", text: $broker).textFieldStyle(GlassTextFieldStyle())
                            }
                        }
                        HStack {
                            Spacer()
                            Button("保存账户资料") { Task { await saveAccount() } }
                                .buttonStyle(FWPrimaryButtonStyle())
                                .disabled(busy || name.isEmpty || broker.isEmpty)
                        }
                        Divider().overlay(FWColors.navLine)
                    }

                    SectionHeader(title: "模拟交易费率", subtitle: "仅作用于本地模拟撮合，不涉及真实交易")
                    if model.userID != nil {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: FWSpacing.md) {
                                FWField("买入费率（基点）") { TextField("2.5", text: $buy).textFieldStyle(GlassTextFieldStyle()) }
                                FWField("卖出费率（基点）") { TextField("2.5", text: $sell).textFieldStyle(GlassTextFieldStyle()) }
                                FWField("最低费用（元）") { TextField("5.00", text: $minimum).textFieldStyle(GlassTextFieldStyle()) }
                            }
                            Text("1 基点 = 0.01%。费率修改仅影响之后提交的模拟成交。")
                                .font(FWTypography.caption)
                                .foregroundStyle(FWColors.quiet)
                        }
                        HStack {
                            Spacer()
                            Button("保存模拟费率") { Task { await saveFees() } }
                                .buttonStyle(FWPrimaryButtonStyle())
                                .disabled(busy || !validFees)
                        }
                    } else {
                        Text("本机研究账户的费用在录入模拟成交时填写。登录后可按证券账户保存统一费率。")
                            .font(FWTypography.caption)
                            .foregroundStyle(FWColors.muted)
                    }
                }
            }
        }
        .task(id: model.activeAccountID) { await load() }
    }

    var validFees: Bool { Double(buy) != nil && Double(sell) != nil && Money.cents(from: minimum) != nil }
    func load() async {
        name = model.account.name; broker = model.account.broker; error = nil
        guard model.userID != nil else { return }
        do {
            chain = try await model.api.request("/api/paper/chain", account: model.activeAccountID)
            let broker = chain?["broker"]
            buy = broker?["buy_bps"]?.displayText ?? "2.5"; sell = broker?["sell_bps"]?.displayText ?? "2.5"
            if let cents = broker?["minimum"]?.intValue { minimum = String(format: "%.2f", Double(cents) / 100) }
        } catch { self.error = error.fireWatchMessage }
    }
    func saveFees() async {
        guard let buy = Double(buy), let sell = Double(sell), let minimum = Money.cents(from: minimum) else { return }
        busy = true; error = nil
        do {
            _ = try await model.api.request("/api/identity/accounts/\(model.activeAccountID)/fees", method: "PUT",
                body: .object(["buy_bps": .number(buy), "sell_bps": .number(sell), "minimum": .number(Double(minimum))]), account: model.activeAccountID)
            status = "模拟费率已保存，后续登录账户成交将按此计算。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func saveAccount() async {
        busy = true; error = nil
        do {
            _ = try await model.api.request("/api/identity/accounts/\(model.activeAccountID)", method: "PUT",
                body: .object(["name": .text(name), "broker": .text(broker)]), account: model.activeAccountID)
            await model.refreshSession(); status = "账户资料已保存。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func authenticate(_ action: String) async {
        busy = true; error = nil; password = password.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await model.api.request("/api/identity/\(action)", method: "POST", body: .object(["username": .text(username), "password": .text(password), "broker": .text(broker)]))
            await model.refreshSession(); await load(); password = ""; status = action == "login" ? "登录成功。" : "本机账户已创建。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func logout() async {
        busy = true
        do { _ = try await model.api.request("/api/identity/logout", method: "POST", body: .object([:])); await model.logout(); status = "已退出登录。" }
        catch { self.error = error.fireWatchMessage }
        busy = false
    }
}

struct DataSourcesSettingsView: View {
    @ObservedObject var model: AppModel
    @State private var catalog: JSONValue?
    @State private var error: String?

    private var sources: [JSONValue] { catalog?["source_profiles"]?.arrayValue ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            if let error { ErrorBanner(text: error) { Task { await load() } } }

            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    SectionHeader(title: "行情与研究来源", subtitle: "价格保留交易日、时间戳、币种、复权方式与来源")
                    if catalog == nil {
                        LoadingBlock(rows: 3)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                            ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                                let mode = source["mode"]?.stringValue ?? ""
                                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                    HStack(alignment: .top, spacing: FWSpacing.sm) {
                                        Text(source["name"]?.stringValue ?? "")
                                            .font(FWTypography.cardTitle)
                                            .foregroundStyle(FWColors.ink)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: FWSpacing.xs)
                                        if !mode.isEmpty { Badge(text: mode, tone: FWColors.accent) }
                                    }
                                    Text(source["coverage"]?.stringValue ?? "")
                                        .font(FWTypography.caption)
                                        .foregroundStyle(FWColors.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(FWSpacing.md)
                                .frame(maxWidth: .infinity, minHeight: 92, maxHeight: .infinity, alignment: .topLeading)
                                .glassInset()
                            }
                        }
                    }
                }
            }

            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "数据口径与边界")
                    SettingsPolicyRow(icon: "lucide-shield-check", text: "行情缺失或过期时显示为不可用，不以 0 代替。")
                    SettingsPolicyRow(icon: "lucide-info", text: "研究索引只保存研报元数据，原文始终链接到发布机构。")
                    Divider().overlay(FWColors.navLine)
                    HStack {
                        Text(sources.isEmpty ? "正在读取来源档案…" : "已列出 \(sources.count) 个来源档案")
                            .font(FWTypography.caption)
                            .foregroundStyle(FWColors.quiet)
                        Spacer()
                        Link("查看市场数据口径", destination: URL(string: "https://github.com/Ryuchen/FireWatch/blob/main/docs/market-data.md")!)
                            .font(FWTypography.captionMedium)
                            .foregroundStyle(FWColors.accent)
                    }
                }
            }
        }
        .task { await load() }
    }

    func load() async {
        do { catalog = try await model.api.request("/api/research-catalog") } catch { self.error = error.fireWatchMessage }
    }
}

private struct SettingsPolicyRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: FWSpacing.sm) {
            FWIcon(icon, size: 14)
                .foregroundStyle(FWColors.accent)
                .padding(.top, 2)
            Text(text)
                .font(FWTypography.body)
                .foregroundStyle(FWColors.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AppearanceSettingsView: View {
    @AppStorage("fw-theme") private var themeMode = "system"

    private let lightSwatches: [(String, String)] = [
        ("画布", "#ffffff"), ("侧栏", "#fafafa"), ("嵌入层", "#f5f5f5"), ("边框", "#e5e5e5"),
        ("主色", "#0062c7"), ("正文", "#0a0a0a"), ("次文本", "#525252"), ("涨/跌", "#d93a55"),
    ]
    private let darkSwatches: [(String, String)] = [
        ("画布", "#0a0a0a"), ("面板/侧栏", "#171717"), ("嵌入层", "#262626"), ("边框", "#2b2b2b"),
        ("主色", "#51a2ff"), ("正文", "#fafafa"), ("次文本", "#a1a1a1"), ("涨", "#ff7d8c"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    SectionHeader(title: "界面外观", subtitle: "参考 shadcn/ui neutral 色阶：品牌蓝主色，A 股红涨绿跌")
                    FWSegmentedControl(
                        options: [
                            FWSegmentedOption(value: "light", label: "浅色"),
                            FWSegmentedOption(value: "dark", label: "深色"),
                            FWSegmentedOption(value: "system", label: "跟随系统"),
                        ],
                        selection: $themeMode
                    )
                    .frame(maxWidth: 420)
                    Text("当前选择：\(FWTheme.label(themeMode))。切换后立即作用于整个工作台与登录界面，并自动保存。")
                        .font(FWTypography.body)
                        .foregroundStyle(FWColors.muted)
                }
            }

            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    SectionHeader(title: "两套色板对照", subtitle: "左/上为浅色 Light，下为深色 Dark；卡片背景随当前主题实时呈现")
                    paletteRow(title: "浅色 Light · shadcn neutral", swatches: lightSwatches)
                    Divider().overlay(FWColors.navLine)
                    paletteRow(title: "深色 Dark · shadcn neutral dark", swatches: darkSwatches)
                }
            }

            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "实时语义 token 预览", subtitle: "以下色块直接读取当前生效的动态 FWColors")
                    HStack(spacing: FWSpacing.md) {
                        liveSwatch("画布 canvas", FWColors.canvas)
                        liveSwatch("面板 panel", FWColors.panel)
                        liveSwatch("嵌入 inset", FWColors.inset)
                        liveSwatch("强调 accent", FWColors.accent)
                        liveSwatch("浅强调", FWColors.accentDim)
                    }
                }
            }
        }
    }

    private func paletteRow(title: String, swatches: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            Text(title).font(FWTypography.cardTitle).foregroundStyle(FWColors.ink)
            HStack(spacing: FWSpacing.sm) {
                ForEach(Array(swatches.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 4) {
                        RoundedRectangle(cornerRadius: FWRadius.pill, style: .continuous)
                            .fill(Color(hex: item.1))
                            .frame(height: 40)
                            .overlay(RoundedRectangle(cornerRadius: FWRadius.pill).stroke(FWColors.border, lineWidth: 1))
                        Text(item.0).font(FWTypography.captionMedium).foregroundStyle(FWColors.ink)
                        Text(item.1).font(.system(size: 10, design: .monospaced)).foregroundStyle(FWColors.quiet)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func liveSwatch(_ label: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: FWRadius.pill, style: .continuous)
                .fill(color)
                .frame(height: 36)
                .overlay(RoundedRectangle(cornerRadius: FWRadius.pill).stroke(FWColors.border, lineWidth: 1))
            Text(label).font(FWTypography.caption).foregroundStyle(FWColors.muted)
        }
        .frame(maxWidth: .infinity)
    }
}
