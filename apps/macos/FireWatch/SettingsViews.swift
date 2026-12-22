import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var section = "model"

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: "设置", subtitle: "本机研究环境 · 密钥不会回显")
            Picker("设置分类", selection: $section) {
                Text("模型").tag("model"); Text("Agent").tag("agent"); Text("账户").tag("account"); Text("数据源").tag("sources")
            }.pickerStyle(.segmented)
            switch section {
            case "model": ModelSettingsView(model: model)
            case "agent": AgentSettingsView(model: model)
            case "account": AccountSettingsView(model: model)
            default: DataSourcesSettingsView(model: model)
            }
        }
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
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "研究模型连接")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: FWSpacing.lg)], spacing: FWSpacing.lg) {
                            LabeledContent("服务商") {
                                Picker("服务商", selection: $provider) {
                                    ForEach(Array(providers.enumerated()), id: \.offset) { _, item in Text(item["name"]?.stringValue ?? item["id"]?.stringValue ?? "").tag(item["id"]?.stringValue ?? "") }
                                }
                                .labelsHidden()
                                .onChange(of: provider) { _, _ in selectProvider() }
                            }
                            if provider.hasPrefix("custom") {
                                LabeledContent("连接名称") { TextField("连接名称", text: $label).textFieldStyle(GlassTextFieldStyle()) }
                            }
                        }
                        LabeledContent("接口根地址") { TextField("https://…/v1", text: $baseURL).textFieldStyle(GlassTextFieldStyle()) }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: FWSpacing.lg)], spacing: FWSpacing.lg) {
                            LabeledContent("API 密钥") { SecureField(hasKey ? "已保存，留空继续使用" : "按需填写", text: $key).textFieldStyle(GlassTextFieldStyle()) }
                            if hasKey && !requiresKey { Toggle("清除已保存的密钥", isOn: $clearKey) }
                        }
                        LabeledContent("模型 ID") {
                            HStack { TextField("例如 qwen3:latest", text: $modelID).textFieldStyle(GlassTextFieldStyle())
                                if !models.isEmpty { Picker("已发现模型", selection: $modelID) { ForEach(models, id: \.self) { Text($0).tag($0) } }.labelsHidden().frame(maxWidth: 200) } }
                        }
                        Text("密钥仅提交至本机后端保存；界面不会读取或展示已保存的密钥。").font(.caption).foregroundStyle(.secondary)
                        HStack { Button("拉取模型") { Task { await discover() } }.disabled(busy || baseURL.isEmpty)
                            Button("保存并使用") { Task { await save() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(busy || modelID.isEmpty || baseURL.isEmpty)
                            if busy { ProgressView().controlSize(.small) } }
                    }
                }
                if loading { GlassPanel { LoadingBlock(rows: 3) } }
            }
        }.task { await load() }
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
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                HStack { Spacer(); Button("导入 Agent 文件", action: importFile); Button("导出 Agent.json", action: exportFile) }
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                if loading { GlassPanel { LoadingBlock(rows: 7) } } else {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            LabeledContent("Agent 名称") { TextField("FireWatch Agent", text: $name).textFieldStyle(GlassTextFieldStyle()) }
                            Text("BROKE 配置只接受纯文本段落。修改会影响后续研究，请保持数据时点与证据边界清晰。")
                                .font(.callout).foregroundStyle(.secondary)
                            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                                let group = block["id"]?.stringValue ?? ""
                                DisclosureGroup("\(block["letter"]?.stringValue ?? "") · \(block["label"]?.stringValue ?? "")") {
                                    VStack(spacing: FWSpacing.lg) {
                                        ForEach(Array((block["fields"]?.arrayValue ?? []).enumerated()), id: \.offset) { _, field in
                                            let key = field["id"]?.stringValue ?? ""
                                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                                Text(field["label"]?.stringValue ?? key).font(.headline)
                                                TextEditor(text: Binding(get: { prompt[group]?[key] ?? "" }, set: { prompt[group, default: [:]][key] = $0 }))
                                                    .frame(minHeight: 76).border(.quaternary)
                                            }
                                        }
                                    }.padding(.top, FWSpacing.md)
                                }
                            }
                            HStack { Spacer(); Button("恢复默认") { Task { await restoreDefault() } }; Button("保存 Agent") { Task { await save() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(busy || !valid) }
                        }
                    }
                }
            }
        }.task { await load() }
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
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                if let error { ErrorBanner(text: error) }
                if let status { StatusMessage(text: status) }
                if model.userID == nil {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            SectionHeader(title: "登录或创建本机账户", subtitle: "用于跨会话保留你的账户与研究设置")
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: FWSpacing.lg)], spacing: FWSpacing.lg) {
                                LabeledContent("用户名") { TextField("1–48 个字符", text: $username).textFieldStyle(GlassTextFieldStyle()) }
                                LabeledContent("密码") { SecureField("8–128 个字符", text: $password).textFieldStyle(GlassTextFieldStyle()) }
                                LabeledContent("首个证券公司") { TextField("例如：模拟证券", text: $broker).textFieldStyle(GlassTextFieldStyle()) }
                            }
                            HStack { Button("登录") { Task { await authenticate("login") } }.buttonStyle(FWPrimaryButtonStyle()).disabled(busy || password.count < 8)
                                Button("注册") { Task { await authenticate("register") } }.disabled(busy || password.count < 8 || broker.isEmpty) }
                        }
                    }
                } else {
                    GlassPanel {
                        HStack { VStack(alignment: .leading) { Text("已登录").font(.headline); Text(model.userName).foregroundStyle(.secondary) }
                            Spacer(); Button("退出登录") { Task { await logout() } }.disabled(busy) }
                    }
                }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "当前证券账户", subtitle: model.account.id)
                        if model.userID != nil {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: FWSpacing.lg) {
                                LabeledContent("账户名称") { TextField("账户名称", text: $name).textFieldStyle(GlassTextFieldStyle()) }
                                LabeledContent("证券公司") { TextField("证券公司", text: $broker).textFieldStyle(GlassTextFieldStyle()) }
                            }
                            Button("保存账户资料") { Task { await saveAccount() } }.disabled(busy || name.isEmpty || broker.isEmpty)
                            Divider()
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: FWSpacing.lg) {
                                LabeledContent("买入费率（基点）") { TextField("2.5", text: $buy).textFieldStyle(GlassTextFieldStyle()) }
                                LabeledContent("卖出费率（基点）") { TextField("2.5", text: $sell).textFieldStyle(GlassTextFieldStyle()) }
                                LabeledContent("最低费用（元）") { TextField("5.00", text: $minimum).textFieldStyle(GlassTextFieldStyle()) }
                            }
                            Button("保存模拟费率") { Task { await saveFees() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(busy || !validFees)
                        } else { Text("本机研究账户的费用在录入模拟成交时填写。登录后可按证券账户保存统一费率。").foregroundStyle(.secondary) }
                    }
                }
            }
        }.task(id: model.activeAccountID) { await load() }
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "行情与研究来源", subtitle: "价格保留交易日、时间戳、币种、复权方式与来源")
                        let sources = catalog?["source_profiles"]?.arrayValue ?? []
                        if sources.isEmpty { LoadingBlock(rows: 3) } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                                ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                        HStack { Text(source["name"]?.stringValue ?? "").font(.headline); Spacer(); Text(source["mode"]?.stringValue ?? "").font(FWTypography.caption).foregroundStyle(.secondary) }
                                        Text(source["coverage"]?.stringValue ?? "").font(.callout).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                    .glassInset()
                                }
                            }
                        }
                    }
                }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        SectionHeader(title: "通道状态")
                        RecordInspector(value: catalog?["sources"])
                        Text("行情缺失或过期时显示为不可用，不以 0 代替。研究索引只保存研报元数据，原文始终链接到发布机构。")
                            .font(.callout).foregroundStyle(.secondary)
                        Link("查看市场数据口径", destination: URL(string: "https://github.com/Ryuchen/FireWatch/blob/main/docs/market-data.md")!)
                    }
                }
            }
        }.task { await load() }
    }
    func load() async {
        do { catalog = try await model.api.request("/api/research-catalog") } catch { self.error = error.fireWatchMessage }
    }
}
