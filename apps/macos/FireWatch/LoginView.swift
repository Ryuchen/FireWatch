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
        ZStack {
            FWColors.canvas.ignoresSafeArea()
            HStack(spacing: 0) {
                brandPanel
                formPanel
            }
            .frame(width: 920, height: 580)
            .background(FWColors.panel)
            .clipShape(RoundedRectangle(cornerRadius: FWRadius.sheet, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.sheet).stroke(FWColors.border, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.08), radius: 30, x: 0, y: 16)
        }
    }

    private var brandPanel: some View {
        ZStack {
            LinearGradient(colors: [FWColors.brandBlue, FWColors.brandInk], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                HStack(spacing: FWSpacing.md) {
                    Image("BrandLogo").resizable().renderingMode(.original).aspectRatio(contentMode: .fit)
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("吹哨人").font(.title2.weight(.semibold))
                        Text("FIREWATCHER").font(.caption).tracking(1.5)
                    }
                }
                Spacer()
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    Text("量化研究\n与资产管理\n工作台")
                        .font(.system(size: 34, weight: .bold))
                        .lineSpacing(4)
                    Text("行情、因子、回测、模拟盘与组合优化，一站式本地投研工具。")
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .foregroundStyle(.white)
            }
            .padding(40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 380)
        .foregroundStyle(.white)
    }

    private var formPanel: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                Text(mode == 0 ? "登录工作台" : "创建本机账户")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(FWColors.ink)
                Text("使用本机用户管理证券账户、自选和研究记录。")
                    .font(FWTypography.body)
                    .foregroundStyle(FWColors.muted)
            }

            FWSegmentedControl(
                options: [
                    FWSegmentedOption(value: 0, label: "登录"),
                    FWSegmentedOption(value: 1, label: "注册新用户"),
                ],
                selection: $mode
            )

            VStack(alignment: .leading, spacing: FWSpacing.md) {
                field(title: "用户名") {
                    TextField("1–48 个字符", text: $username)
                        .textFieldStyle(GlassTextFieldStyle())
                }
                field(title: "密码") {
                    SecureField(mode == 0 ? "8 位以上密码" : "8 至 128 个字符", text: $password)
                        .textFieldStyle(GlassTextFieldStyle())
                }
                if mode == 1 {
                    field(title: "首个证券公司名称") {
                        TextField("例如：长城证券", text: $broker)
                            .textFieldStyle(GlassTextFieldStyle())
                    }
                    field(title: "账户名称（可选）") {
                        TextField("默认使用证券公司名称", text: $accountName)
                            .textFieldStyle(GlassTextFieldStyle())
                    }
                }
            }

            if let error {
                Text(error)
                    .font(FWTypography.caption)
                    .foregroundStyle(FWColors.upText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: submit) {
                HStack {
                    Spacer()
                    if busy { ProgressView().scaleEffect(0.7) }
                    Text(mode == 0 ? "登录" : "注册并进入工作台")
                    Spacer()
                }
            }
            .buttonStyle(FWPrimaryButtonStyle())
            .controlSize(.large)
            .disabled(!canSubmit || busy)

            Button(action: enterLocal) {
                Text("进入原本机工作区（无需登录）")
                    .font(FWTypography.body)
                    .foregroundStyle(FWColors.muted)
                    .padding(.vertical, FWSpacing.sm)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()
        }
        .padding(40)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func field(title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            Text(title).font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
            content()
        }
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
        Task {
            await model.enterLocalWorkspace()
        }
    }
}
