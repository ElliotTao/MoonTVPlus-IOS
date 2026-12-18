import SwiftUI

struct RetryView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("重试", action: retry).buttonStyle(.bordered)
        }.padding()
    }
}

struct FilmTile: View {
    let film: Film
    var allowsLongPress = true
    private var caption: String {
        let sources = film.sources.count > 1 ? "\(film.sources.count) 个来源" : film.first?.sourceName ?? ""
        return [film.year, sources].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var body: some View {
        CoverLink(film: film, allowsLongPress: allowsLongPress) {
            VStack(alignment: .leading, spacing: 5) {
                Poster(film: film).overlay(alignment: .bottomTrailing) {
                    let badge = film.rate.isEmpty ? film.first?.remarks ?? "" : film.rate
                    if !badge.isEmpty {
                        Text(badge).font(.caption2.bold()).lineLimit(1)
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .foregroundStyle(.white).background(.black.opacity(0.7), in: Capsule()).padding(6)
                    }
                }
                Text(film.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if !caption.isEmpty { Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }
}

struct FilmGrid: View {
    static let columns = [GridItem(.adaptive(minimum: 94, maximum: 162), spacing: 12)]
    let films: [Film]
    var allowsLongPress = true
    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 18) {
            ForEach(films) { film in FilmTile(film: film, allowsLongPress: allowsLongPress) }
        }
    }
}

struct SearchHistory {
    private let key: String
    private let defaults: UserDefaults

    init(scope: String, defaults: UserDefaults = .standard) {
        self.key = "searchHistory." + scope
        self.defaults = defaults
    }

    var terms: [String] { defaults.stringArray(forKey: key) ?? [] }

    func record(_ input: String) {
        let term = input.trimmed
        guard !term.isEmpty else { return }
        let previous = terms.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        defaults.set([term] + Array(previous.prefix(19)), forKey: key)
    }

    func remove(_ term: String) { defaults.set(terms.filter { $0 != term }, forKey: key) }
    func clear() { defaults.removeObject(forKey: key) }
}

// Keep UIKit's interactive transition even though search hides the navigation bar.
struct SearchInteractivePop: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restoreGesture()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var gesture: UIGestureRecognizer?
        private weak var previousDelegate: UIGestureRecognizerDelegate?
        private var wasEnabled = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let pop = navigationController?.interactivePopGestureRecognizer else { return }
            // A cancelled swipe can bring this page back without a matching disappearance.
            if pop.delegate !== self {
                gesture = pop
                previousDelegate = pop.delegate
                wasEnabled = pop.isEnabled
                pop.delegate = self
            }
            pop.isEnabled = true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigationController, let top = navigationController.topViewController else { return false }
            return navigationController.viewControllers.count > 1
                && view.isDescendant(of: top.view)
                && navigationController.transitionCoordinator == nil
                && navigationController.presentedViewController == nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other === (other.view as? UIScrollView)?.panGestureRecognizer
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            restoreGesture()
        }

        func restoreGesture() {
            guard let gesture, gesture.delegate === self else { return }
            gesture.delegate = previousDelegate
            gesture.isEnabled = wasEnabled
            self.gesture = nil
        }
    }
}

struct SearchView: View {
    @EnvironmentObject private var api: MoonAPI
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var recent = [String]()
    @State private var confirmClear = false
    private var history: SearchHistory { SearchHistory(scope: library.scope) }
    @State private var keyword: String
    @State private var submitted: String
    @State private var result = [Video]()
    @State private var source = ""
    @State private var showSources = false
    @State private var loading = false
    @State private var failure: String?
    @State private var request = UUID()
    @State private var completedRequest: UUID?
    @FocusState private var editing: Bool

    init(initial: String) {
        _keyword = State(initialValue: initial)
        _submitted = State(initialValue: initial)
    }

    private var sources: [Video] {
        var unique = Set<String>()
        return result.filter { unique.insert($0.source).inserted }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            GeometryReader { area in
                ScrollView {
                    if submitted.isEmpty && recent.isEmpty {
                        emptyHistory
                            .frame(maxWidth: .infinity, minHeight: area.size.height)
                            .contentShape(Rectangle())
                            .onTapGesture { editing = false }
                    } else {
                        results
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal).padding(.bottom)
                    }
                }
                .id(request)
                .refreshable { await search(refreshing: true) }
                .scrollDismissesKeyboard(.immediately)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.canvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .background(SearchInteractivePop())
        .accessibilityAction(.escape) { goBack() }
        .tint(.deepMoon)
        .environment(\.skeletonActive, !showSources)
        .sheet(isPresented: $showSources) {
            let names = Dictionary(uniqueKeysWithValues: sources.map { ($0.source, $0.sourceName) })
            ChoicePanel(title: "视频源", close: { showSources = false }) {
                ChoiceGrid(options: [""] + sources.map(\.source), selected: source,
                           label: { names[$0] ?? "全部来源" }, selectionColor: .moonControl) { value in
                    source = value
                    showSources = false
                }
            }
        }
        .onChange(of: keyword) { if $0.isEmpty { submitted = ""; request = UUID() } }
        .onAppear { recent = history.terms }
        .alert("清空本机搜索记录？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { history.clear(); recent = [] }
        }
        .task(id: request) {
            if completedRequest != request { await search() }
        }
    }

    private func goBack() {
        editing = false
        dismiss()
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索电影、剧集、动漫或综艺", text: $keyword)
                .focused($editing)
                .frame(minHeight: 44)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { submit(keyword) }
            if !keyword.isEmpty {
                Button { keyword = ""; editing = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("清空搜索")
            }
        }
        .padding(.leading, 14).frame(minHeight: 46)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal).padding(.vertical, 8)
    }

    private func submit(_ text: String) {
        editing = false
        keyword = text.trimmed
        submitted = keyword
        failure = nil
        request = UUID()
    }

    private var emptyHistory: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 58, weight: .regular))
                .foregroundStyle(Color.deepMoon)
                .padding(.bottom, 10)
                .accessibilityHidden(true)
            Text("暂无搜索历史").font(.title2.weight(.semibold))
            Text("开始搜索你喜欢的内容吧").font(.subheadline).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding()
        .accessibilityElement(children: .combine)
    }

    private var historyList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("最近搜索").font(.headline)
                Spacer()
                Button { confirmClear = true } label: {
                    Image(systemName: "trash").frame(width: 44, height: 44)
                }.accessibilityLabel("清空搜索记录")
            }
            ForEach(recent, id: \.self) { term in
                HStack(spacing: 0) {
                    Button { submit(term) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock").foregroundStyle(.secondary)
                            Text(term).lineLimit(1)
                            Spacer()
                        }.frame(minHeight: 46).contentShape(Rectangle())
                    }
                    Button {
                        history.remove(term)
                        recent = history.terms
                    } label: {
                        Image(systemName: "xmark").font(.footnote).foregroundStyle(.secondary)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("删除搜索记录 \(term)")
                }
                Divider()
            }
        }.buttonStyle(.plain)
    }

    private var results: some View {
        VStack(spacing: 0) {
            if submitted.isEmpty {
                historyList
            } else if loading || (completedRequest != request && failure == nil) {
                HStack {
                    SkeletonView().frame(width: 84, height: 16)
                    Spacer()
                    SkeletonView().frame(width: 98, height: 16)
                }.padding(.vertical, 12)
                FilmGridSkeleton()
            } else if result.isEmpty, let failure { RetryView(message: failure) { request = UUID() } }
            else if result.isEmpty { Text("没有找到「\(submitted)」").foregroundStyle(.secondary).padding() }
            else {
                let films = Film.grouped(result.filter { source.isEmpty || source == $0.source })
                HStack {
                    Text("\(films.count) 部影片").foregroundStyle(.secondary)
                    Spacer()
                    Button { editing = false; showSources = true } label: {
                        Label(sources.first { $0.source == source }?.sourceName ?? "全部来源", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .tint(.moonControl)
                }.font(.subheadline).padding(.vertical, 12)
                FilmGrid(films: films, allowsLongPress: false)
                if let failure { RetryView(message: failure) { Task { await search(refreshing: true) } } }
            }
        }
    }

    private func search(refreshing: Bool = false) async {
        guard !submitted.isEmpty else { loading = false; result = []; return }
        guard !refreshing || !loading else { return }
        let id = request
        if !refreshing {
            history.record(submitted)
            recent = history.terms
            source = ""
            result = []
        }
        loading = result.isEmpty
        failure = nil
        defer { if request == id { loading = false } }
        do {
            let found = try await api.search(submitted)
            guard !Task.isCancelled, request == id else { return }
            result = found
            completedRequest = id
            if !found.contains(where: { $0.source == source }) { source = "" }
        } catch {
            if !Task.isCancelled, request == id { failure = error.localizedDescription }
        }
    }
}

struct BrowseView: View {
    private struct FilterChoice: Identifiable {
        let id: String
        let title: String
        let options: [String]
    }
    @State private var selection: FilterChoice?
    private struct Request: Equatable {
        let filter: BrowseFilter
        let routes: DoubanRoutes
    }
    @EnvironmentObject private var api: MoonAPI
    @State private var filter: BrowseFilter
    @State private var displayedFilter: BrowseFilter?
    @State private var films = [Film]()
    @State private var nextStart: Int?
    @State private var error: String?
    @State private var revision = UUID()
    @State private var loading = false
    let channel: Channel
    let active: Bool

    init(channel: Channel, active: Bool) {
        self.channel = channel
        self.active = active
        _filter = State(initialValue: BrowseFilter(channel: channel))
    }

    var body: some View {
        ChannelList(active: active) { results }
            .sheet(item: $selection) { choice in
                ChoicePanel(title: choice.title, close: { selection = nil }) {
                    ChoiceGrid(options: ["全部"] + choice.options, selected: filter.values[choice.id] ?? "全部",
                               label: { $0 }) { value in
                        filter.values[choice.id] = value == "全部" ? nil : value
                        selection = nil
                    }
                }
            }
            .refreshable { await load(reset: true, keepResults: true) }
            .task(id: Request(filter: filter, routes: api.douban.data)) {
                await load(reset: true, keepResults: displayedFilter == filter)
            }
    }

    private var results: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text(channel.rawValue).font(.title.bold())
                Spacer()
                ForEach(channel.sections.indices, id: \.self) { i in
                    Button { filter.section = i; filter.values = [:] } label: {
                        Text(channel.sections[i]).pill(filter.section == i)
                    }
                }
            }
            if filter.calendar {
                HStack {
                    ForEach(1...7, id: \.self) { day in
                        Button { filter.day = day } label: {
                            Text(["一","二","三","四","五","六","日"][day-1])
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .foregroundStyle(day == filter.day ? Color.onMoon : Color.primary)
                                .background(day == filter.day ? Color.moon : Color.panel, in: Capsule())
                        }
                    }
                }
            } else if filter.section > 0 { filters }
            if displayedFilter != filter || (loading && films.isEmpty) {
                FilmGridSkeleton()
            } else if !films.isEmpty { FilmGrid(films: films) }
            if displayedFilter == filter, let error {
                RetryView(message: error) { Task { await load(reset: nextStart == nil, keepResults: true) } }
                    .frame(maxWidth: .infinity)
            } else if displayedFilter == filter, let nextStart {
                FilmGridSkeleton(count: 3)
                    .task(id: active) {
                        if active { await load(reset: false) }
                    }.id(nextStart)
            } else if !loading && displayedFilter == filter && films.isEmpty {
                Text("暂无影片").foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(filter.filters, id: \.0) { key, title, options in
                    Button {
                        selection = FilterChoice(id: key, title: title, options: options)
                    } label: {
                        HStack(spacing: 4) {
                            Text(filter.values[key] ?? title)
                            Image(systemName: "chevron.down").font(.caption2)
                        }.pill(filter.values[key] != nil)
                    }
                }
            }.background(ScrollTarget(enabled: false))
        }
    }

    private func load(reset: Bool, keepResults: Bool = false) async {
        if reset {
            revision = UUID()
            nextStart = nil
            if !keepResults || films.isEmpty { films = api.cachedHotPage(filter) }
            displayedFilter = filter
        } else if loading || nextStart == nil || displayedFilter != filter { return }
        let start = nextStart ?? 0
        let id = revision
        loading = true
        error = nil
        defer { if revision == id { loading = false } }
        do {
            let page = try await api.browsePage(filter, start: start)
            guard !Task.isCancelled, revision == id, displayedFilter == filter else { return }
            if reset { films = [] }
            var seen = Set(films.map(\.id))
            let fresh = page.films.filter { seen.insert($0.id).inserted }
            films += fresh
            nextStart = page.nextStart(after: start, added: fresh.count)
        } catch { if !Task.isCancelled && revision == id { self.error = error.localizedDescription } }
    }
}

extension View {
    func pill(_ selected: Bool) -> some View {
        font(.subheadline.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 14).frame(minHeight: 36)
            .foregroundStyle(selected ? Color.onMoon : Color.primary)
            .background(selected ? Color.moon : Color.panel, in: Capsule())
    }
}
