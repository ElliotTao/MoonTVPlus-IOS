import SwiftUI

extension Color {
    static let moon = adaptive(0x148044, 0x4ade80)
    static let canvas = adaptive(0xf5f7f8, 0x0b1012)
    static let panel = adaptive(0xffffff, 0x171f22)
    static let onMoon = adaptive(0xffffff, 0x082014)
    private static func adaptive(_ day: Int, _ night: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? night : day
            return UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

enum Theme: String, CaseIterable {
    case system = "跟随系统", light = "白天模式", dark = "黑夜模式"
    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum BackgroundMode: String, CaseIterable {
    case picture = "自动画中画", audio = "仅后台音频", pause = "后台暂停"
}

@main
struct MoonTVPlusApp: App {
    @StateObject private var api = MoonAPI()
    @AppStorage("theme") private var theme = Theme.system

    var body: some Scene {
        WindowGroup {
            Group {
                if let account = api.account {
                    MoonRoot(api: api, scope: account.scope).id(account.scope)
                } else { LoginView() }
            }
            .environmentObject(api)
            .preferredColorScheme(theme.scheme)
            .symbolVariant(.none)
            .tint(.moon)
        }
    }
}

struct LoginView: View {
    @EnvironmentObject private var api: MoonAPI
    @AppStorage("lastServer") private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var loading = false
    @State private var error: String?
    @FocusState private var focus: Field?
    private enum Field { case address, username, password }

    private var ready: Bool {
        !loading && !address.trimmed.isEmpty && !username.trimmed.isEmpty && !password.isEmpty
    }

    var body: some View {
        GeometryReader { area in
            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 14) {
                        Text("MoonTV").font(.system(.largeTitle, design: .rounded).bold())
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("连接服务器").font(.headline)
                        VStack(spacing: 0) {
                            HStack {
                                Image(systemName: "network").frame(width: 26)
                                TextField("https://tv.example.com", text: $address)
                                    .keyboardType(.URL).textContentType(.URL)
                                    .focused($focus, equals: .address)
                                    .onSubmit { focus = .username }
                                    .accessibilityLabel("服务器地址")
                            }.frame(minHeight: 56)
                            Divider()
                            HStack {
                                Image(systemName: "person").frame(width: 26)
                                TextField("用户名", text: $username).textContentType(.username)
                                    .focused($focus, equals: .username)
                                    .onSubmit { focus = .password }
                            }.frame(minHeight: 56)
                            Divider()
                            HStack {
                                Image(systemName: "lock").frame(width: 26)
                                SecureField("密码", text: $password).textContentType(.password)
                                    .focused($focus, equals: .password)
                                    .submitLabel(.go).onSubmit(signIn)
                            }.frame(minHeight: 56)
                        }
                        .submitLabel(.next)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal)
                        .background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
                        .disabled(loading)
                        if let message = error ?? api.notice {
                            Text(message).font(.callout).foregroundStyle(.orange)
                        }
                    }
                    Button(action: signIn) {
                        HStack {
                            if loading { ProgressView().tint(.black) }
                            Text(loading ? "正在连接…" : "登录").font(.headline)
                        }
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(Color.onMoon)
                        .background(Color.moon.opacity(ready ? 1 : 0.48), in: Capsule())
                    }.disabled(!ready)
                }
                .frame(maxWidth: 420)
                .padding(28)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(RadialGradient(colors: [Color.moon.opacity(0.13), .clear], center: .top,
                                   startRadius: 0, endRadius: 440).ignoresSafeArea())
        .background(Color.canvas.ignoresSafeArea())
    }

    private func signIn() {
        guard ready else { return }
        focus = nil
        loading = true
        error = nil
        Task {
            defer { loading = false }
            do {
                try await api.login(address: address, username: username, password: password)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct SettingsView: View {
    @AppStorage("theme") private var theme = Theme.system
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("speed") private var speed = 1.0
    @AppStorage("background") private var background = BackgroundMode.picture
    @AppStorage("speedTimeout") private var speedTimeout = 4
    @AppStorage("filterMode") private var mode = FilterMode.enhanced
    @State private var selectedMode = FilterMode.enhanced
    @EnvironmentObject private var api: MoonAPI
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                if let account = api.account {
                    Section("当前账号") {
                        LabeledContent("服务器", value: account.server.absoluteString)
                        LabeledContent("用户名", value: account.username)
                    }
                    Section {
                        SecureField("代理 Token（选填）", text: $token)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    } footer: {
                        Text("仅在服务器启用 M3U8 代理鉴权时填写。")
                    }
                    Section {
                        Picker("本机去广告", selection: $selectedMode) {
                            ForEach(FilterMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                    } header: {
                        Text("本机去广告")
                    } footer: {
                        Text("标准沿用原始播放列表。增强会识别疑似插播。深度还会读取部分分片核对时间戳，可能延长起播时间。误跳正片时可切回标准。")
                    }
                    Section("外观") {
                        Picker("主题模式", selection: $theme) {
                            ForEach(Theme.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    }
                    Section("播放") {
                        Toggle("自动连播", isOn: $autoplay)
                        Picker("默认倍速", selection: $speed) {
                            ForEach([0.5,0.75,1,1.25,1.5,1.75,2,2.5,3], id: \.self) {
                                Text(String(format: "%g×", $0)).tag($0)
                            }
                        }
                        Picker("后台播放", selection: $background) {
                            ForEach(BackgroundMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        Stepper("测速超时  \(speedTimeout) 秒", value: $speedTimeout, in: 4...30)
                    }
                    CacheSettings()
                    LabeledContent("当前版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                    if let failure { Text(failure).foregroundStyle(.orange) }
                    Button("退出登录", role: .destructive) {
                        do { try api.logout() } catch { failure = error.localizedDescription }
                    }
                }
            }
            .navigationTitle("个人设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            try api.updateProxyToken(token)
                            mode = selectedMode
                            dismiss()
                        } catch { failure = error.localizedDescription }
                    }
                }
            }
            .preferredColorScheme(theme.scheme)
            .onAppear {
                token = api.account?.proxyToken ?? ""
                selectedMode = mode
            }
        }
    }
}
