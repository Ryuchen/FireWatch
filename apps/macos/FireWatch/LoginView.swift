import SwiftUI

struct LoginView: View {
    @ObservedObject var model: AppModel
    @State private var mode = 0 // 0 login, 1 register
    @State private var username = ""
    @State private var password = ""
    @State private var broker = ""
    @State private var accountName = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            HStack(spacing: FWSpacing.sm) {
                Image("BrandLogo", bundle: .fireWatch).resizable().frame(width: 24, height: 24)
                Text("FireWatch").fwText(.sectionTitle)
                Spacer()
                FWThemePicker()
            }
            FWDivider()
            PageHeader(title: mode == 0 ? "登录吹哨人" : "创建本机账户",
                       subtitle: "用本机账户管理自选、模拟盘和研究记录。")

            FWSegmentedControl(
                options: [
                    FWSegmentedOption(value: 0, label: "登录"),
                    FWSegmentedOption(value: 1, label: "注册新用户"),
                ],
                selection: $mode
            )
            .disabled(busy)
            .onChange(of: mode) { error = nil }

            VStack(alignment: .leading, spacing: FWSpacing.md) {
                FWField("用户名") {
                    fwInput("1–48 个字符", text: $username)
                        .textFieldStyle(FWTextFieldStyle())
                }
                FWField("密码") {
                    fwSecret(mode == 0 ? "8 位以上密码" : "8 至 128 个字符", text: $password)
                        .textFieldStyle(FWTextFieldStyle())
                }
                if mode == 1 {
                    FWField("首个证券公司名称") {
                        fwInput("例如：长城证券", text: $broker)
                            .textFieldStyle(FWTextFieldStyle())
                    }
                    FWField("账户名称（可选）") {
                        fwInput("默认使用证券公司名称", text: $accountName)
                            .textFieldStyle(FWTextFieldStyle())
                    }
                }
            }

            if let error {
                Text(error)
                    .fwText(.detail)
                    .foregroundStyle(FWColors.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: submit) {
                HStack {
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Text(mode == 0 ? "登录" : "注册并进入工作台")
                    Spacer()
                }
            }
            .buttonStyle(.fwPrimary)
            .keyboardShortcut(.defaultAction)
            .disabled(!canSubmit || busy)

            Button(action: enterLocal) {
                Text("进入本机工作区（无需登录）").frame(maxWidth: .infinity)
            }
            .buttonStyle(.fwSecondary)
            .disabled(busy)
        }
        .frame(width: 380)
        .padding(FWSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FWColors.canvas)
    }

    private var canSubmit: Bool {
        let nameOK = !username.trimmingCharacters(in: .whitespaces).isEmpty
        let pwOK = password.count >= 8
        if mode == 1 {
            return nameOK && pwOK && !broker.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return nameOK && pwOK
    }

    private func submit() {
        error = nil
        busy = true
        Task {
            do {
                if mode == 0 {
                    try await model.login(username: username, password: password)
                } else {
                    try await model.register(username: username, password: password, broker: broker, accountName: accountName)
                }
            } catch {
                self.error = (error as? APIError)?.message ?? error.localizedDescription
            }
            busy = false
        }
    }

    private func enterLocal() {
        busy = true
        Task {
            await model.enterLocalWorkspace()
            busy = false
        }
    }
}
