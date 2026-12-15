import SwiftUI

struct MoonRoot: View {
    @StateObject private var library: Library
    @StateObject private var router = Router()
    @Environment(\.scenePhase) private var phase

    init(api: MoonAPI, scope: String) {
        _library = StateObject(wrappedValue: Library(api: api, scope: scope))
    }

    var body: some View {
        ZStack {
            NavigationStack(path: $router.pages) {
                HomeView()
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: Page.self) { destination in
                        switch destination {
                        case .detail(let film): DetailView(film: film)
                        case .search(let query): SearchView(initial: query)
                        }
                    }
            }
            .disabled(router.action != nil || router.preparing)
            .accessibilityHidden(router.action != nil)
            if let item = router.action { ActionPanel(item: item).zIndex(2) }
            if router.preparing {
                VStack(spacing: 16) {
                    ProgressView("正在获取片源")
                    Button("取消") { router.cancel() }
                }.padding(28).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
        }
        .fullScreenCover(item: $router.playback) { request in
            PlayerScreen(request: request).environmentObject(library).environmentObject(router)
        }
        .environmentObject(library).environmentObject(router)
        .task(id: phase) { if phase == .active { await library.refresh() } }
        .onDisappear { router.cancel() }
    }
}

// Only the visible vertical list should answer UIKit's status-bar tap.
struct ScrollTarget: UIViewRepresentable {
    let enabled: Bool
    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ view: UIView, context: Context) {
        DispatchQueue.main.async { [weak view] in
            var parent = view?.superview
            while let current = parent {
                if let scroll = current as? UIScrollView {
                    scroll.scrollsToTop = enabled
                    break
                }
                parent = current.superview
            }
        }
    }
}

struct ChannelList<Content: View>: View {
    let active: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(height: 1).id("start")
                content()
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 10).padding(.bottom, 76)
            .background(ScrollTarget(enabled: active))
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var library: Library
    @Environment(\.colorScheme) private var scheme
    @AppStorage("theme") private var theme = Theme.system
    @State private var settings = false
    @State private var channel = Channel.home
    @State private var sub = 0
    @State private var visited: Set<Channel> = [.home]
    @State private var jump = 0
    @State private var removingRecords = Set<String>()
    @State private var deletionError: String?
    @Namespace private var navigation
    @Namespace private var segment
    private let sections = ["首页", "播放历史", "收藏夹"]

    var body: some View {
        VStack(spacing: 0) {
            header
            if channel == .home { tabs }
            ZStack {
                ForEach(Channel.allCases.filter { visited.contains($0) }) { page in
                    if page == .home {
                        ForEach(0..<3, id: \.self) { index in
                            list(page, index: index)
                        }
                    } else { list(page, index: 0) }
                }
            }
        }
        .overlay(alignment: .bottom) { navigationBar }
        .background(Color.canvas.ignoresSafeArea())
        .sheet(isPresented: $settings) { SettingsView() }
        .alert("删除播放记录失败", isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
        )) {
            Button("好") { deletionError = nil }
        } message: { Text(deletionError ?? "") }
        .onChange(of: channel) { value in
            visited.insert(value)
            if value == .home { Task { await library.refresh() } }
        }
    }

    private func list(_ page: Channel, index: Int) -> some View {
        let active = channel == page && (channel != .home || sub == index)
        let visible = active && router.pages.isEmpty && router.action == nil && router.playback == nil
        return ScrollViewReader { proxy in
            Group {
                if page != .home {
                    BrowseView(channel: page, active: visible)
                } else if index == 0 {
                    Highlights(channel: $channel, sub: $sub, active: visible)
                } else if index == 1 {
                    history(active: visible)
                } else {
                    ChannelList(active: visible) {
                        if library.favorites.isEmpty { empty("还没有收藏", "heart") }
                        else { FilmGrid(films: library.favorites.map(\.film)).padding(.horizontal) }
                    }
                    .refreshable { await library.refresh() }
                }
            }
            .onChange(of: jump) { _ in
                if active { withAnimation { proxy.scrollTo("start", anchor: .top) } }
            }
        }
        .opacity(active ? 1 : 0).allowsHitTesting(active).accessibilityHidden(!active)
        .zIndex(active ? 1 : 0)
    }

    private func empty(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon).font(.largeTitle)
            Text(title)
        }.foregroundStyle(.secondary).padding(.top, 100)
    }

    private func history(active: Bool) -> some View {
        let records = library.records
        return List {
            Color.clear.frame(height: 5).id("start")
                .background(ScrollTarget(enabled: active))
                .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
            if records.isEmpty {
                empty("还没有播放记录", "clock")
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            ForEach(records) { item in
                CoverLink(film: item.film, resume: true) {
                    HistoryRow(item: item)
                }
                .accessibilityValue(item.caption)
                .disabled(removingRecords.contains(item.id))
                .overlay { if removingRecords.contains(item.id) { ProgressView() } }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button { deleteRecord(item.id) } label: {
                        Label("删除", systemImage: "trash")
                    }
                    .tint(.red)
                    .disabled(removingRecords.contains(item.id))
                }
            }
            Color.clear.frame(height: 76)
                .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
        .environment(\.defaultMinListRowHeight, 0)
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await library.refresh() }
    }

    private func deleteRecord(_ key: String) {
        guard removingRecords.insert(key).inserted else { return }
        Task {
            defer { removingRecords.remove(key) }
            do { try await library.remove(key) }
            catch { deletionError = error.localizedDescription }
        }
    }

    private var header: some View {
        ZStack {
            Text("MoonTV").font(.system(size: 23, weight: .bold, design: .rounded))
                .foregroundStyle(Color.moon)
            HStack(spacing: 0) {
                Button { router.pages.append(.search("")) } label: { symbol("magnifyingglass") }.accessibilityLabel("搜索")
                Spacer()
                Button { theme = scheme == .dark ? .light : .dark } label: {
                    symbol(scheme == .dark ? "sun.max" : "moon")
                }.accessibilityLabel("切换外观")
                Button { settings = true } label: { symbol("person.crop.circle") }.accessibilityLabel("个人设置")
            }
        }.buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 4)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 22)).frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(sections.indices, id: \.self) { i in
                Button {
                    if sub == i { jump += 1 }
                    withAnimation(.easeInOut(duration: 0.22)) { sub = i }
                    Task { await library.refresh() }
                } label: {
                    Text(sections[i]).font(.subheadline.weight(.medium))
                        .foregroundStyle(sub == i ? Color.onMoon : Color.secondary)
                        .padding(.horizontal, 16).frame(height: 34)
                        .background { if sub == i { Capsule().fill(Color.moon).matchedGeometryEffect(id: "sub", in: segment) } }
                        .contentShape(Capsule())
                }
            }
        }.padding(4).background(Color.primary.opacity(0.055), in: Capsule()).padding(.bottom, 6)
    }

    private var navigationBar: some View {
        HStack(spacing: 0) {
            ForEach(Channel.allCases) { page in
                let selected = page == channel
                Button {
                    if selected { jump += 1 }
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { channel = page }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: page.icon).font(.system(size: 20, weight: .regular))
                        if selected { Text(page.rawValue).font(.subheadline.weight(.semibold)).lineLimit(1) }
                    }
                    .foregroundStyle(selected ? Color.onMoon : Color.primary.opacity(0.7))
                    .frame(minWidth: selected ? 82 : 44, maxWidth: .infinity, minHeight: 44)
                    .background { if selected { Capsule().fill(Color.moon).matchedGeometryEffect(id: "tab", in: navigation) } }
                    .contentShape(Capsule())
                }
                .accessibilityLabel(page.rawValue).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4).frame(maxWidth: 510)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 18, y: 7)
        .padding(.horizontal, 20).padding(.bottom, 3)
    }
}

private struct HistoryRow: View {
    let item: SavedFilm

    var body: some View {
        let entry = item.entry
        let known = (entry.total_time ?? 0) > 0
        HStack(spacing: 14) {
            Poster(film: item.film).frame(width: 74)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(entry.title).font(.headline).lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "play.fill").font(.caption.bold())
                        .foregroundStyle(Color.onMoon).frame(width: 30, height: 30)
                        .background(Color.moon, in: Circle())
                }
                Text([item.episodeLabel, entry.source_name].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 2)
                HStack {
                    Text(item.timeLabel)
                    Spacer(minLength: 4)
                    if known {
                        Text("\(Int(entry.progress * 100))%")
                            .fontWeight(.semibold).foregroundStyle(Color.moonText)
                    }
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if known { ProgressView(value: entry.progress).tint(.moon) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12).background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}

extension SavedFilm {
    var episodeLabel: String {
        let count = entry.total_episodes ?? 0
        if count == 1 { return "正片" }
        let index = entry.episode + 1
        return count >= index ? "第 \(index) 集 / 共 \(count) 集" : "第 \(index) 集"
    }

    var timeLabel: String {
        let elapsed = playbackClock(entry.play_time ?? 0)
        guard let total = entry.total_time, total > 0 else { return "已看 " + elapsed }
        return elapsed + " / " + playbackClock(total)
    }

    var caption: String {
        let episode = entry.total_episodes == 1 ? "正片" : "第 \(entry.episode + 1) 集"
        return [episode, playbackClock(entry.play_time ?? 0), entry.source_name]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct Highlights: View {
    @EnvironmentObject private var api: MoonAPI
    @EnvironmentObject private var library: Library
    @Binding var channel: Channel
    @Binding var sub: Int
    let active: Bool
    @State private var shelves = [Channel: [Film]]()
    @State private var errors = [Channel: String]()
    @State private var requests = [Channel: UUID]()
    @State private var loadedRoutes: DoubanRoutes?
    private let categories = Array(Channel.allCases.dropFirst())
    private var featured: [Film] {
        for channel in [Channel.movie, .tv, .show, .anime] {
            let posters = (shelves[channel] ?? []).filter { !$0.poster.isEmpty }
            if !posters.isEmpty { return Array(posters.prefix(5)) }
        }
        return []
    }

    var body: some View {
        ChannelList(active: active) { sections }
            .refreshable {
                async let sync: Void = library.refresh()
                await reload()
                await sync
            }
            .task(id: api.douban.data) {
                guard loadedRoutes != api.douban.data || categories.contains(where: { shelves[$0] == nil }) else { return }
                let routes = api.douban.data
                await reload()
                if !Task.isCancelled { loadedRoutes = routes }
            }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 24) {
            if !featured.isEmpty { FeaturedCarousel(films: featured, active: active).id(featured.map(\.id)) }
            else {
                Group {
                    if categories.allSatisfy({ errors[$0] != nil || shelves[$0] != nil }) {
                        RetryView(message: "暂时无法加载推荐海报") { Task { await reload() } }
                    } else { ProgressView("正在加载推荐") }
                }
                .frame(maxWidth: .infinity, minHeight: 248)
                .background(Color.panel, in: RoundedRectangle(cornerRadius: 24)).padding(.horizontal)
            }
            if !library.records.isEmpty {
                shelf("继续观看", more: { sub = 1 }) {
                    ForEach(library.records.prefix(12)) { item in
                        CoverLink(film: item.film, resume: true, compactOnly: true) {
                            VStack(alignment: .leading, spacing: 6) {
                                Artwork(path: item.film.poster).frame(width: 178, height: 104)
                                    .overlay(alignment: .bottom) {
                                        ProgressView(value: item.entry.progress).tint(.moon).padding(8)
                                    }.clipShape(RoundedRectangle(cornerRadius: 14))
                                    .overlay { CoverBorder(radius: 14) }
                                Text(item.entry.title).font(.subheadline.weight(.semibold))
                                Text(item.caption).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1).frame(width: 178, alignment: .leading)
                        }
                    }
                }
            }
            ForEach(categories) { section in
                shelf(section.heading, more: { channel = section }) {
                    if let films = shelves[section] {
                        if films.isEmpty { Text("暂无内容").foregroundStyle(.secondary) }
                        ForEach(films) { film in FilmTile(film: film).frame(width: 112) }
                    } else if errors[section] == nil { ProgressView().frame(width: 112, height: 168) }
                    if let error = errors[section] {
                        RetryView(message: error) { Task { await load(section) } }.frame(width: 260)
                    }
                }
            }
        }
    }

    private func reload() async {
        await withTaskGroup(of: Void.self) { group in
            for section in categories { group.addTask { await load(section) } }
        }
    }
    private func load(_ section: Channel) async {
        let filter = BrowseFilter(channel: section)
        if shelves[section] == nil {
            let cached = api.cachedHotPage(filter)
            if !cached.isEmpty { shelves[section] = cached }
        }
        let id = UUID()
        requests[section] = id
        errors[section] = nil
        do {
            let result = try await api.browse(filter)
            if !Task.isCancelled, requests[section] == id { shelves[section] = result }
        } catch {
            if !Task.isCancelled, requests[section] == id { errors[section] = error.localizedDescription }
        }
    }

    private func shelf<Content: View>(_ title: String, more: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: more) {
                HStack {
                    Text(title).font(.title3.bold())
                    Spacer()
                    Image(systemName: "chevron.right").font(.subheadline).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) { content() }.padding(.horizontal).background(ScrollTarget(enabled: false))
            }
        }
    }
}

struct FeaturedCarousel: View {
    let films: [Film]
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: 0.28)))
    private var drag: CGFloat = 0

    static func index(_ page: Int, count: Int) -> Int {
        guard count > 1 else { return 0 }
        return (page % count + count) % count
    }

    nonisolated static func distance(_ position: CGFloat, count: Int) -> CGFloat {
        count > 1 ? position.remainder(dividingBy: CGFloat(count)) : 0
    }

    // Wrap every frame of the animation so that only offscreen posters change sides.
    struct PageOffset: GeometryEffect {
        var position: CGFloat
        let count: Int

        var animatableData: CGFloat {
            get { position }
            set { position = newValue }
        }

        nonisolated func effectValue(size: CGSize) -> ProjectionTransform {
            let distance = FeaturedCarousel.distance(position, count: count)
            return ProjectionTransform(CGAffineTransform(translationX: distance * size.width, y: 0))
        }
    }

    var body: some View {
        let count = films.count
        let current = Self.index(page, count: count)
        GeometryReader { box in
            ZStack {
                ForEach(films.indices, id: \.self) { i in
                    poster(films[i])
                        .frame(width: box.size.width, height: box.size.height)
                        .modifier(PageOffset(position: CGFloat(i - page) + drag, count: count))
                        .allowsHitTesting(i == current)
                        .accessibilityHidden(i != current)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(swipe(width: max(1, box.size.width)), including: count > 1 ? .all : .subviews)
        }
        .frame(height: 248).clipped()
        .overlay(alignment: .bottom) {
            if count > 1 {
                PageDots(count: count, page: Binding(get: { current }, set: { target in
                    page += Int(Self.distance(CGFloat(target - current), count: count))
                }), onPoster: true)
                .frame(width: CGFloat(count * 18)).padding(.bottom, 8)
            }
        }
        .task(id: active && drag == 0 ? page : nil) {
            guard active, count > 1, drag == 0 else { return }
            do { try await Task.sleep(nanoseconds: 6_000_000_000) } catch { return }
            guard !Task.isCancelled, drag == 0 else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { page += 1 }
        }
    }

    private func swipe(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .updating($drag) { value, offset, _ in
                let delta = value.translation
                guard abs(delta.width) > abs(delta.height) else { return }
                offset = min(1, max(-1, delta.width / width))
            }
            .onEnded { value in
                let delta = value.translation
                guard abs(delta.width) > abs(delta.height) else { return }
                let projected = value.predictedEndTranslation.width / width
                guard abs(projected) > 0.35 else { return }
                withAnimation(.easeOut(duration: 0.28)) { page += projected < 0 ? 1 : -1 }
            }
    }

    private func poster(_ film: Film) -> some View {
        CoverLink(film: film, allowsLongPress: false) {
            ZStack(alignment: .bottomLeading) {
                Artwork(path: film.poster).blur(radius: 18).scaleEffect(1.22)
                HStack { Spacer(); Poster(film: film).frame(width: 150).rotationEffect(.degrees(7)).offset(x: -18, y: -12) }
                LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 7) {
                    Text(film.title).font(.title.bold()).lineLimit(2)
                    Text([film.year, film.rate.isEmpty ? "" : "豆瓣 " + film.rate].filter { !$0.isEmpty }.joined(separator: "   ·   "))
                        .font(.subheadline)
                }.foregroundStyle(.white).padding(20).padding(.bottom, 20)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)).padding(.horizontal, 16)
        }
    }
}
