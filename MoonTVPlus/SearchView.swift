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
    let films: [Film]
    var allowsLongPress = true
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 94, maximum: 162), spacing: 12)], alignment: .leading, spacing: 18) {
            ForEach(films) { film in FilmTile(film: film, allowsLongPress: allowsLongPress) }
        }
    }
}

struct SearchView: View {
    @EnvironmentObject private var api: MoonAPI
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
            ScrollView {
                results
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal).padding(.bottom)
            }
            .id(request)
            .refreshable { await search(refreshing: true) }
            .scrollDismissesKeyboard(.immediately)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.canvas.ignoresSafeArea())
        .navigationTitle("搜索").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(Color.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .sheet(isPresented: $showSources) {
            let names = Dictionary(uniqueKeysWithValues: sources.map { ($0.source, $0.sourceName) })
            ChoicePanel(title: "视频源", close: { showSources = false }) {
                ChoiceGrid(options: [""] + sources.map(\.source), selected: source,
                           label: { names[$0] ?? "全部来源" }) { value in
                    source = value
                    showSources = false
                }
            }
        }
        .onChange(of: keyword) { if $0.isEmpty { submitted = ""; request = UUID() } }
        .task(id: request) {
            if completedRequest != request { await search() }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("输入片名", text: $keyword)
                .focused($editing)
                .frame(minHeight: 44)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    editing = false
                    submitted = keyword.trimmed
                    request = UUID()
                }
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

    private var results: some View {
        VStack(spacing: 0) {
            if submitted.isEmpty {
                Label("搜索电影、剧集、动漫或综艺", systemImage: "magnifyingglass")
                    .foregroundStyle(.secondary).padding(.top, 100)
            } else if loading { ProgressView().padding(.top, 64) }
            else if let failure { RetryView(message: failure) { request = UUID() } }
            else if result.isEmpty { Text("没有找到「\(submitted)」").foregroundStyle(.secondary).padding() }
            else {
                let films = Film.grouped(result.filter { source.isEmpty || source == $0.source })
                HStack {
                    Text("\(films.count) 部影片").foregroundStyle(.secondary)
                    Spacer()
                    Button { editing = false; showSources = true } label: {
                        Label(sources.first { $0.source == source }?.sourceName ?? "全部来源", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }.font(.subheadline).padding(.vertical, 12)
                FilmGrid(films: films, allowsLongPress: false)
            }
        }
    }

    private func search(refreshing: Bool = false) async {
        guard !submitted.isEmpty else { loading = false; result = []; return }
        guard !refreshing || !loading else { return }
        let id = request
        if !refreshing {
            loading = true
            source = ""
            result = []
        }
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
            FilmGrid(films: films)
            if let error {
                RetryView(message: error) { Task { await load(reset: nextStart == nil, keepResults: true) } }
                    .frame(maxWidth: .infinity)
            } else if let nextStart {
                ProgressView().frame(maxWidth: .infinity)
                    .task(id: active) {
                        if active { await load(reset: false) }
                    }.id(nextStart)
            } else if loading { ProgressView().frame(maxWidth: .infinity) }
            else if films.isEmpty { Text("暂无影片").foregroundStyle(.secondary) }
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
