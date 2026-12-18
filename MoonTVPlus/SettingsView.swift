import SwiftUI

struct SettingsList<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22, content: content)
                .frame(maxWidth: 640)
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 32)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.canvas.ignoresSafeArea())
        .toolbarBackground(Color.canvas, for: .navigationBar)
    }
}

struct SettingsCard<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 6).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .background(Color.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(.secondary).lineSpacing(3)
                    .padding(.horizontal, 6).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingLabel: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.body.weight(.medium)).foregroundStyle(Color.moonControl)
                .frame(width: 22).accessibilityHidden(true)
            Text(title).foregroundStyle(.primary)
        }
    }
}

struct SettingsSwipe {
    let initialTransform: CGAffineTransform
    let width: CGFloat
    let travel: CGFloat

    func transform(for horizontalDistance: CGFloat) -> CGAffineTransform {
        guard width > 0 else { return initialTransform }
        let progress = min(1, max(0, horizontalDistance / width))
        var result = initialTransform
        result.ty += progress * travel
        return result
    }

    static func startsAtEdge(_ x: CGFloat) -> Bool { (0...24).contains(x) }

    static func isRightward(_ delta: CGPoint) -> Bool { delta.x > abs(delta.y) * 1.5 }

    static func shouldDismiss(translation: CGPoint, velocity: CGFloat, width: CGFloat) -> Bool {
        guard width > 0, isRightward(translation), translation.x >= 24, velocity > -200 else { return false }
        return translation.x + max(0, velocity) * 0.2 >= width / 3
    }
}

// Move the sheet, including its navigation bar, without replacing its native pull-down gesture.
private struct SettingsEdgeDismiss: UIViewControllerRepresentable {
    let close: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.close = close }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.detach()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var close: (() -> Void)?
        private var swipe: SettingsSwipe?
        private lazy var pan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            return pan
        }()

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let presented = presentingViewController?.presentedViewController,
                  let sheet = presented.presentationController?.presentedView ?? presented.viewIfLoaded,
                  view.isDescendant(of: sheet), pan.view !== sheet else { return }
            sheet.addGestureRecognizer(pan)
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            detach()
        }

        func detach() {
            guard let sheet = pan.view else { return }
            sheet.removeGestureRecognizer(pan)
            if let swipe { sheet.transform = swipe.initialTransform }
            swipe = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            navigationController?.viewControllers.count == 1 && transitionCoordinator == nil
                && presentedViewController == nil && swipe == nil
                && SettingsSwipe.startsAtEdge(touch.location(in: pan.view).x)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            let delta = pan.translation(in: pan.view)
            return SettingsSwipe.isRightward(delta == .zero ? pan.velocity(in: pan.view) : delta)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other === (other.view as? UIScrollView)?.panGestureRecognizer
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let sheet = pan.view, let window = sheet.window else { return }
            // Measure once so a half-width drag always covers half the distance to the bottom.
            if pan.state == .began {
                let frame = sheet.convert(sheet.bounds, to: window)
                swipe = SettingsSwipe(initialTransform: sheet.transform, width: frame.width,
                                      travel: max(0, window.bounds.maxY - frame.minY))
            }
            guard let swipe else { return }
            let delta = pan.translation(in: window)
            if pan.state == .began || pan.state == .changed {
                sheet.transform = swipe.transform(for: delta.x)
                return
            }

            let finish = pan.state == .ended && SettingsSwipe.shouldDismiss(
                translation: delta, velocity: pan.velocity(in: window).x, width: swipe.width
            )
            UIView.animate(withDuration: 0.22, delay: 0, options: finish ? .curveLinear : .curveEaseOut) {
                sheet.transform = finish ? swipe.transform(for: swipe.width) : swipe.initialTransform
            } completion: { [weak self] completed in
                guard let self, self.pan.view === sheet else { return }
                if finish && completed {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { self.close?() }
                } else {
                    sheet.transform = swipe.initialTransform
                    self.swipe = nil
                }
            }
        }
    }
}

struct SettingsView: View {
    @AppStorage("theme") private var theme = Theme.system
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("speed") private var speed = 1.0
    @AppStorage("background") private var background = BackgroundMode.picture
    @AppStorage("landscapeDirection") private var landscapeDirection = LandscapeDirection.left
    @AppStorage("filterMode") private var mode = FilterMode.enhanced
    @State private var confirmLogout = false
    @State private var failure: String?
    @EnvironmentObject private var api: MoonAPI
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SettingsList {
                if let account = api.account { accountCard(account) }
                SettingsCard(title: "外观") {
                    SettingChoice(title: "主题模式", icon: "circle.lefthalf.filled",
                                  selection: $theme, options: Theme.allCases, label: \.rawValue)
                }
                playback
                SettingsCard(title: "本机去广告", footer: "标准沿用原始播放列表。增强会识别疑似插播。深度还会读取部分分片核对时间戳，可能延长起播时间。误跳正片时可切回标准。") {
                    SettingChoice(title: "过滤模式", icon: "shield.lefthalf.filled",
                                  selection: $mode, options: FilterMode.allCases, label: \.rawValue)
                }
                SettingsCard(title: "数据与图片") {
                    NavigationLink {
                        DoubanSettingsView()
                    } label: {
                        HStack {
                            SettingLabel(title: "豆瓣数据与图片", icon: "photo.on.rectangle")
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        }.frame(minHeight: 52).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                CacheSettings()
                SettingsCard(title: "关于") {
                    LabeledContent {
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                            .monospacedDigit()
                    } label: { SettingLabel(title: "当前版本", icon: "info.circle") }
                    .frame(minHeight: 52)
                }
            }
            .background(SettingsEdgeDismiss { dismiss() })
            .navigationTitle("个人设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.backward").font(.body.weight(.semibold))
                            .foregroundStyle(Color.moonControl)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("返回")
                }
            }
        }
        .tint(.moonControl)
    }

    private func accountCard(_ account: Account) -> some View {
        SettingsCard(footer: failure) {
            HStack(spacing: 12) {
                Image(systemName: "person.fill")
                    .font(.title2).foregroundStyle(Color.moonControl)
                    .frame(width: 48, height: 48)
                    .background(Color.moonControl.opacity(0.12), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(account.username).font(.headline).lineLimit(2)
                    Text(account.server.absoluteString).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Button(role: .destructive) { confirmLogout = true } label: {
                    Text("退出登录").font(.subheadline.weight(.medium)).foregroundStyle(.red)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color.red.opacity(0.09), in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).fixedSize()
                .confirmationDialog("确认退出登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
                    Button("退出登录", role: .destructive) {
                        do { try api.logout() } catch { failure = error.localizedDescription }
                    }
                    Button("取消", role: .cancel) {}
                }
            }
            .padding(.vertical, 18)
        }
    }

    private var playback: some View {
        SettingsCard(title: "播放设置") {
            Toggle(isOn: $autoplay) { SettingLabel(title: "自动连播", icon: "play.rectangle.on.rectangle") }
                .tint(.moonControl).frame(minHeight: 52)
            Divider().padding(.leading, 34)
            SettingChoice(title: "默认倍速", icon: "speedometer", selection: $speed,
                          options: PlaybackSpeed.options, label: PlaybackSpeed.label)
            Divider().padding(.leading, 34)
            SettingChoice(title: "横屏方向", icon: "rotate.right", selection: $landscapeDirection,
                          options: LandscapeDirection.allCases, label: \.rawValue)
            Divider().padding(.leading, 34)
            SettingChoice(title: "后台播放", icon: "pip", selection: $background,
                          options: BackgroundMode.allCases, label: \.rawValue)
        }
    }
}
