import SwiftUI

extension Color {
    static let moon = adaptive(0x57df94, 0x4ade80)
    static let moonText = adaptive(0x12804d, 0x4ade80)
    static let deepMoon = adaptive(0x12804d, 0x34c77a)
    static let moonControl = adaptive(0x57df94, 0x34c77a)
    static let canvas = adaptive(0xf5f7f8, 0x0b1012)
    static let panel = adaptive(0xffffff, 0x171f22)
    static let onMoon = adaptive(0x083921, 0x082014)
    private static func adaptive(_ day: Int, _ night: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? night : day
            return UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

// Keep the native back button and interactive pop gesture. A template arrow
// can be recolored for contrast by the navigation bar even with a SwiftUI tint.
struct MoonBackButtonStyle: UIViewControllerRepresentable {
    var tint: Color = .moon
    @Environment(\.colorScheme) private var scheme

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(scheme: scheme, tint: tint)
    }

    final class Controller: UIViewController {
        private var scheme: ColorScheme = .light
        private var tint: Color = .moon
        func update(scheme: ColorScheme, tint: Color) {
            guard scheme != self.scheme || tint != self.tint else { return }
            self.scheme = scheme
            self.tint = tint
            applyColor()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            applyColor()
        }

        private func applyColor() {
            guard let navigationController else { return }
            var owner: UIViewController = self
            while let parent = owner.parent, parent !== navigationController { owner = parent }
            let bar = navigationController.navigationBar
            let item = owner.navigationItem
            if let index = navigationController.viewControllers.firstIndex(of: owner), index > 0 {
                navigationController.viewControllers[index - 1].navigationItem.backButtonDisplayMode = .minimal
            }
            let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
            let color = UIColor(tint).resolvedColor(with: traits)
            let mask = UIImage(systemName: "chevron.backward", withConfiguration:
                UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
            let arrow = mask?.withTintColor(color, renderingMode: .alwaysOriginal)
            func styled(_ base: UINavigationBarAppearance) -> UINavigationBarAppearance {
                let appearance = base.copy() as! UINavigationBarAppearance
                appearance.setBackIndicatorImage(arrow, transitionMaskImage: mask)
                appearance.backButtonAppearance.normal.titleTextAttributes[.foregroundColor] = color
                return appearance
            }
            let standard = item.standardAppearance ?? bar.standardAppearance
            let compact = item.compactAppearance ?? bar.compactAppearance ?? standard
            item.standardAppearance = styled(standard)
            item.scrollEdgeAppearance = styled(item.scrollEdgeAppearance ?? bar.scrollEdgeAppearance ?? standard)
            item.compactAppearance = styled(compact)
            item.compactScrollEdgeAppearance = styled(item.compactScrollEdgeAppearance ?? bar.compactScrollEdgeAppearance ?? compact)
        }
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

enum LandscapeDirection: String, CaseIterable {
    case left = "机顶向左", right = "机顶向右"

    // UIKit names interface orientations after the side with the Home button.
    var mask: UIInterfaceOrientationMask {
        self == .left ? .landscapeRight : .landscapeLeft
    }
}

@main
struct MoonTVPlusApp: App {
    @StateObject private var api = MoonAPI()
    @AppStorage("theme") private var theme = Theme.system

    init() {
        PlaybackSpeed.migrateSavedRate()
    }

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
