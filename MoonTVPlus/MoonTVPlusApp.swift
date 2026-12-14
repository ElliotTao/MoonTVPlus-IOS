import SwiftUI

extension Color {
    static let moon = Color(red: 0.3, green: 0.91, blue: 0.65)
    static let canvas = Color(red: 0.038, green: 0.065, blue: 0.074)
    static let panel = Color(red: 0.09, green: 0.123, blue: 0.132)
}

@main
struct MoonTVPlusApp: App {
    @StateObject private var api = MoonAPI()

    var body: some Scene {
        WindowGroup {
            Group {
                if api.account == nil {
                    LoginView()
                } else {
                    SearchView()
                }
            }
            .environmentObject(api)
            .preferredColorScheme(.dark)
            .tint(.moon)
        }
    }
}

struct MoonMark: View {
    var body: some View {
        ZStack {
            Image(systemName: "moon.fill")
                .font(.system(size: 66))
                .foregroundStyle(Color.moon.gradient)
                .rotationEffect(.degrees(-15))
            Image(systemName: "play.fill")
                .font(.system(size: 26))
                .offset(x: 13, y: -6)
        }
        .accessibilityHidden(true)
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
                        MoonMark()
                        Text("MoonTVPlus").font(.system(.largeTitle, design: .rounded).bold())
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
                        .foregroundStyle(.black)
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
                    Section("播放手势") {
                        LabeledContent("左右双击", value: "快退或快进 10 秒")
                        LabeledContent("左右任一侧长按", value: "临时 2 倍速")
                        LabeledContent("横滑", value: "松开跳转")
                        LabeledContent("左右两侧竖滑", value: "亮度与播放器音量")
                        Link("KSPlayer 2.3.4 · GPLv3", destination: URL(string: "https://github.com/kingslay/KSPlayer/tree/2.3.4")!)
                    }
                    if let failure { Text(failure).foregroundStyle(.orange) }
                    Button("退出登录", role: .destructive) {
                        do { try api.logout() } catch { failure = error.localizedDescription }
                    }
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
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
            .onAppear {
                token = api.account?.proxyToken ?? ""
                selectedMode = mode
            }
        }
    }
}
