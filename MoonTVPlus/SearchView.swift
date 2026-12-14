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
    private var caption: String {
        let sources = film.sources.count > 1 ? "\(film.sources.count) 个来源" : film.first?.sourceName ?? ""
        return [film.year, sources].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var body: some View {
        CoverLink(film: film) {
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
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 94, maximum: 162), spacing: 12)], alignment: .leading, spacing: 18) {
            ForEach(films) { film in FilmTile(film: film) }
        }
    }
}

struct SearchView: View {
    @EnvironmentObject private var api: MoonAPI
    @State private var keyword: String
    @State private var submitted: String
    @State private var result = [Video]()
    @State private var source = ""
    @State private var loading = false
    @State private var failure: String?
    @State private var request = UUID()

    init(initial: String) {
        _keyword = State(initialValue: initial)
        _submitted = State(initialValue: initial)
    }

    private var sources: [Video] {
        var unique = Set<String>()
        return result.filter { unique.insert($0.source).inserted }
    }

    var body: some View {
        ScrollView {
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
                    Menu {
                        Picker("视频源", selection: $source) {
                            Text("全部来源").tag("")
                            ForEach(sources) { item in Text(item.sourceName).tag(item.source) }
                        }
                    } label: {
                        Label(sources.first { $0.source == source }?.sourceName ?? "全部来源", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }.font(.subheadline).padding(.vertical, 12)
                FilmGrid(films: films)
            }
        }
        .padding(.horizontal).background(Color.canvas.ignoresSafeArea())
        .navigationTitle("搜索").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $keyword, placement: .navigationBarDrawer(displayMode: .always), prompt: "输入片名")
        .onSubmit(of: .search) { submitted = keyword.trimmed; request = UUID() }
        .onChange(of: keyword) { if $0.isEmpty { submitted = ""; request = UUID() } }
        .scrollDismissesKeyboard(.immediately)
        .task(id: request) {
            guard !submitted.isEmpty else { return }
            loading = true
            failure = nil
            source = ""
            defer { if !Task.isCancelled { loading = false } }
            do {
                let found = try await api.search(submitted)
                if !Task.isCancelled { result = found }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}

struct BrowseView: View {
    @EnvironmentObject private var api: MoonAPI
    @State private var filter: BrowseFilter
    @State private var films = [Film]()
    @State private var start = 0
    @State private var more = false
    @State private var error: String?
    @State private var revision = UUID()
    @State private var loading = false
    let channel: Channel

    init(channel: Channel) {
        self.channel = channel
        _filter = State(initialValue: BrowseFilter(channel: channel))
    }

    var body: some View {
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
                RetryView(message: error) { revision = UUID() }.frame(maxWidth: .infinity)
            } else if more {
                ProgressView().frame(maxWidth: .infinity).id(start).task { await load(reset: false) }
            } else if loading { ProgressView().frame(maxWidth: .infinity) }
            else if films.isEmpty { Text("暂无影片").foregroundStyle(.secondary) }
        }
        .padding(.horizontal)
        .onChange(of: filter) { _ in revision = UUID() }
        .task(id: revision) { await load(reset: true) }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(filter.filters, id: \.0) { key, title, options in
                    Menu {
                        Button("全部") { filter.values[key] = nil }
                        ForEach(options, id: \.self) { option in
                            Button(option) { filter.values[key] = option }
                        }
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

    private func load(reset: Bool) async {
        let id = revision
        if reset { start = 0; films = []; more = false }
        loading = true
        error = nil
        defer { if revision == id { loading = false } }
        do {
            let next = try await api.browse(filter, start: start)
            guard !Task.isCancelled, revision == id else { return }
            var seen = Set(films.map(\.id))
            let fresh = next.filter { seen.insert($0.id).inserted }
            films += fresh
            more = !filter.calendar && !fresh.isEmpty && next.count >= 25
            start += 25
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
