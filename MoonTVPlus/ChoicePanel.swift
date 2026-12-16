import SwiftUI

struct ChoicePanel<Content: View>: View {
    let title: String
    let close: () -> Void
    var back: (() -> Void)?
    var reversed: Binding<Bool>?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let back {
                    Button(action: back) {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("返回")
                }
                Text(title).font(.headline).lineLimit(1).padding(.leading, back == nil ? 8 : 0)
                Spacer()
                if let reversed {
                    Button(reversed.wrappedValue ? "倒序" : "正序") { reversed.wrappedValue.toggle() }
                        .font(.subheadline).frame(minHeight: 44)
                }
                Button(action: close) {
                    Image(systemName: "xmark").font(.body.weight(.medium))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("关闭")
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.canvas.ignoresSafeArea())
        .buttonStyle(.plain)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct ChoiceGrid<Value: Hashable>: View {
    let options: [Value]
    let selected: Value?
    let label: (Value) -> String
    var detail: ((Value) -> String)?
    var minimum: CGFloat = 96
    var message: String?
    var deepAccent = false
    var loading = false
    let select: (Value) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 10)], spacing: 10) {
                    ForEach(options, id: \.self) { value in
                        let active = value == selected
                        Button { select(value) } label: {
                            VStack(spacing: 5) {
                                Text(label(value)).font(.subheadline.weight(.medium))
                                if let detail { Text(detail(value)).font(.caption).opacity(0.8) }
                            }
                            .multilineTextAlignment(.center)
                            .foregroundStyle(active ? (deepAccent ? Color.onDeepMoon : Color.onMoon) : Color.primary)
                            .padding(.horizontal, 8).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(active ? (deepAccent ? Color.deepMoon : Color.moon) : Color.panel,
                                        in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .id(value)
                    }
                    if loading {
                        ForEach(0..<(options.isEmpty ? 6 : 2), id: \.self) { _ in
                            SkeletonView(radius: 12).frame(height: 44)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 16)
            }
            .onAppear { if let selected { proxy.scrollTo(selected, anchor: .center) } }
        }
    }
}

struct SettingChoice<Value: Hashable>: View {
    let title: String
    let icon: String
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            HStack {
                SettingLabel(title: title, icon: icon)
                Spacer()
                Text(label(selection)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .frame(minHeight: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $presented) {
            ChoicePanel(title: title, close: { presented = false }) {
                ChoiceGrid(options: options, selected: selection, label: label, deepAccent: true) { value in
                    selection = value
                    presented = false
                }
            }
        }
    }
}

enum PlaybackSpeed {
    static let options = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    static func migrateSavedRate(defaults: UserDefaults = .standard) {
        if let maximum = options.last, defaults.double(forKey: "speed") > maximum {
            defaults.set(maximum, forKey: "speed")
        }
    }

    static func label(_ rate: Double) -> String { String(format: "%g×", rate) }
}
