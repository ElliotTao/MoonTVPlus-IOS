import SwiftUI

enum Page: Hashable {
    case detail(Film), search(String)
}

struct CoverAction {
    let film: Film
    let compactOnly: Bool
    let origin: UUID
}

struct PlaybackRequest: Identifiable {
    let id = UUID()
    let video: Video
    let index: Int
    let seconds: Double
    let choices: [Video]
}

@MainActor
final class Router: ObservableObject {
    @Published var pages: [Page] = []
    @Published var action: CoverAction?
    @Published var playback: PlaybackRequest?
    @Published var preparing = false
    private var task: Task<Void, Never>?

    func close() {
        withAnimation(.easeOut(duration: 0.2)) { action = nil }
    }

    func cancel() {
        task?.cancel()
        preparing = false
    }

    func play(_ film: Film, library: Library) {
        close()
        cancel()
        preparing = true
        task = Task {
            guard !Task.isCancelled else { return }
            let record = library.history(film)
            let api = library.api
            do {
                var choices = film.sources
                let first: Video
                if let saved = record?.film.first { first = saved }
                else if let known = film.first { first = known }
                else {
                    choices = try await api.sources(for: film)
                    guard let found = choices.first else { throw AppError.message("未找到匹配来源") }
                    first = found
                }
                let video = try await api.detail(first)
                try Task.checkCancellation()
                let index = record?.entry.episode ?? 0
                guard video.episodes.indices.contains(index) else { throw AppError.message("该集已不可用") }
                if !choices.contains(where: { $0.id == first.id }) { choices.insert(first, at: 0) }
                preparing = false
                playback = PlaybackRequest(video: video, index: index, seconds: record?.entry.play_time ?? 0, choices: choices)
            } catch {
                guard !Task.isCancelled else { return }
                preparing = false
                if pages.last != .detail(film) { pages.append(.detail(film)) }
            }
        }
    }
}

private struct CoverHighlight: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var coverHighlighted: Bool {
        get { self[CoverHighlight.self] }
        set { self[CoverHighlight.self] = newValue }
    }
}

struct CoverBorder: View {
    @Environment(\.coverHighlighted) private var highlighted
    var radius: CGFloat = 12

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(Color.moon, lineWidth: 2)
            .opacity(highlighted ? 1 : 0)
            .allowsHitTesting(false)
    }
}

// Let the enclosing scroll views cancel a pending tap or long press when a pan begins.
private struct CoverGestures: UIViewRepresentable {
    @Binding var pressing: Bool
    let tap: () -> Void
    let hold: () -> Void

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        let hold = UILongPressGestureRecognizer(target: view, action: #selector(Surface.held(_:)))
        hold.minimumPressDuration = 0.5
        hold.allowableMovement = 8
        let tap = UITapGestureRecognizer(target: view, action: #selector(Surface.tapped))
        tap.require(toFail: hold)
        view.addGestureRecognizer(hold)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.gestures = self
        view.isUserInteractionEnabled = context.environment.isEnabled
    }

    final class Surface: UIView {
        var gestures: CoverGestures?

        @objc func tapped() { gestures?.tap() }
        @objc func held(_ recognizer: UILongPressGestureRecognizer) {
            if recognizer.state == .began { gestures?.hold() }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            gestures?.pressing = true
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            gestures?.pressing = false
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            gestures?.pressing = false
        }
    }
}

struct CoverLink<Content: View>: View {
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var library: Library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pressing = false
    @State private var origin = UUID()
    let film: Film
    var resume = false
    var compactOnly = false
    var allowsLongPress = true
    var tap: (() -> Void)?
    @ViewBuilder let content: () -> Content

    private func openCover() {
        guard router.action == nil else { return }
        if let tap { tap() }
        else if resume { router.play(film, library: library) }
        else { router.pages.append(.detail(film)) }
    }

    private func actions() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) {
            router.action = CoverAction(film: film, compactOnly: compactOnly, origin: origin)
        }
    }

    var body: some View {
        let cover = content()
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(film.title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { openCover() }
        if allowsLongPress {
            let highlighted = pressing || router.action?.origin == origin
            cover.overlay {
                CoverGestures(pressing: $pressing, tap: openCover, hold: actions)
                    .accessibilityHidden(true)
            }
            .environment(\.coverHighlighted, highlighted)
            .scaleEffect(highlighted && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: highlighted)
            .accessibilityAction(named: "更多操作") { actions() }
        } else {
            cover.onTapGesture { openCover() }
        }
    }
}

struct CreditsView: View {
    let info: Credits
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !info.director.isEmpty { names("导演", info.director) }
            if !info.cast.isEmpty { names("主演", info.cast) }
            if !info.intro.isEmpty {
                Text("剧情简介").font(.headline)
                Text(info.intro).font(.system(size: 15)).lineSpacing(6).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func names(_ label: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            Text(text).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        }.font(.subheadline)
    }
}

struct PanelDrag {
    enum Action { case expand, collapse, close }

    private var canPullDown: Bool

    init(distanceFromTop: CGFloat) {
        canPullDown = distanceFromTop <= 0.5
    }

    mutating func scrolled(to distanceFromTop: CGFloat) {
        // Once a drag scrolls the description, only a new touch can collapse it.
        if distanceFromTop > 0.5 { canPullDown = false }
    }

    func action(for delta: CGSize, expanded: Bool) -> Action? {
        guard abs(delta.height) > abs(delta.width) else { return nil }
        if !expanded && delta.height < -35 { return .expand }
        guard canPullDown && delta.height > 42 else { return nil }
        return expanded ? .collapse : .close
    }
}

private struct PanelScrollGesture: UIViewRepresentable {
    let ended: (PanelDrag, CGSize) -> Void

    func makeUIView(context: Context) -> Tracker { Tracker() }
    func updateUIView(_ view: Tracker, context: Context) { view.ended = ended }

    final class Tracker: UIView, UIGestureRecognizerDelegate {
        var ended: ((PanelDrag, CGSize) -> Void)?
        private var drag: PanelDrag?
        private lazy var pan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = false
            pan.delegate = self
            return pan
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            pan.view?.removeGestureRecognizer(pan)
            guard window != nil else { return }
            var parent = superview
            while let view = parent {
                if let scroll = view as? UIScrollView {
                    scroll.addGestureRecognizer(pan)
                    return
                }
                parent = view.superview
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let scroll = gestureRecognizer.view as? UIScrollView else { return false }
            // Capture the position before the scroll view moves, even on a fast flick.
            drag = PanelDrag(distanceFromTop: scroll.contentOffset.y + scroll.adjustedContentInset.top)
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other === (gestureRecognizer.view as? UIScrollView)?.panGestureRecognizer
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let scroll = pan.view as? UIScrollView else { return }
            drag?.scrolled(to: scroll.contentOffset.y + scroll.adjustedContentInset.top)
            if pan.state == .ended, let drag {
                let delta = pan.translation(in: scroll.window)
                ended?(drag, CGSize(width: delta.x, height: delta.y))
            }
        }
    }
}

struct ActionPanel: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var router: Router
    @Environment(\.colorScheme) private var scheme
    let item: CoverAction
    @State private var expanded = false
    @State private var credits: Credits?
    @State private var confirm = false
    @State private var busy = false
    @State private var failure: String?
    private var film: Film { item.film }
    private var record: SavedFilm? { library.history(film) }
    private var collected: Bool { library.favorite(film) != nil }

    var body: some View {
        GeometryReader { box in
            let height = box.size.height
            let arrow: CGFloat = item.compactOnly ? 0 : 24
            let compact = min(height * 0.75, (record == nil ? 154 : 198) + arrow)
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.38).ignoresSafeArea().onTapGesture { router.close() }
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 18) {
                            header(width: box.size.width, compact: compact - arrow)
                            if expanded {
                                Divider()
                                if let credits {
                                    if credits.empty { Text("暂无影片资料").foregroundStyle(.secondary) }
                                    else { CreditsView(info: credits) }
                                } else { CreditsSkeleton() }
                            }
                        }
                        .padding(.horizontal, 20).padding(.top, 14)
                        .padding(.bottom, expanded || item.compactOnly ? 14 : 4)
                        .background(PanelScrollGesture(ended: finishDrag))
                    }
                    if !expanded && !item.compactOnly {
                        Button { resize(true) } label: {
                            Image(systemName: "chevron.down").font(.subheadline.weight(.semibold))
                                .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                                .frame(maxWidth: .infinity, minHeight: arrow).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("展开影片资料")
                        .simultaneousGesture(DragGesture().onEnded { value in
                            finishDrag(PanelDrag(distanceFromTop: 0), value.translation)
                        })
                    }
                }
                .frame(maxWidth: 620)
                .frame(height: expanded ? height * 0.75 : compact)
                .background {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(.regularMaterial).ignoresSafeArea(edges: .bottom)
                }
                .contentShape(Rectangle())
                .transition(.move(edge: .bottom))
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .task(id: expanded) {
            guard expanded, credits == nil else { return }
            let result = await library.api.credits(for: film)
            if !Task.isCancelled { credits = result }
        }
        .confirmationDialog("删除这条播放记录？", isPresented: $confirm, titleVisibility: .visible) {
            Button("删除记录", role: .destructive) {
                if let record { perform { try await library.remove(record.id) } }
            }
        }
        .alert("操作失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func header(width: CGFloat, compact: CGFloat) -> some View {
        let count = record?.entry.total_episodes ?? 0
        let current = record?.entry.index ?? 1
        let suffix = count > 0 ? "\(current)/\(count)" : ""
        return HStack(alignment: .center, spacing: 18) {
            Poster(film: film).frame(width: min(130, min(width * 0.29, max(76, (compact - 30) / 1.5))))
            VStack(alignment: .leading, spacing: 0) {
                Text(film.title).font(.system(size: 18, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 6)
                row("play", record == nil ? "播放" : "继续播放", suffix) { router.play(film, library: library) }
                Divider()
                row("heart", collected ? "取消收藏" : "添加收藏", "") {
                    perform { try await library.toggleFavorite(film) }
                }
                if record != nil {
                    Divider()
                    row("trash", "删除记录", "") { confirm = true }.foregroundStyle(.red)
                }
            }
            .disabled(busy).overlay { if busy { ProgressView() } }
        }
    }

    private func row(_ icon: String, _ label: String, _ suffix: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 20)).frame(width: 24)
                Text(label).font(.system(size: 16))
                if !suffix.isEmpty { Text(suffix).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func perform(_ operation: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do { try await operation(); router.close() }
            catch { failure = error.localizedDescription }
        }
    }

    private func resize(_ open: Bool) {
        guard !item.compactOnly else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) { expanded = open }
    }

    private func finishDrag(_ drag: PanelDrag, _ translation: CGSize) {
        switch drag.action(for: translation, expanded: expanded) {
        case .expand: resize(true)
        case .collapse: resize(false)
        case .close: router.close()
        case nil: break
        }
    }
}
