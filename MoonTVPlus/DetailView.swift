import SwiftUI

struct DetailView: View {
    let film: Film
    @EnvironmentObject private var api: MoonAPI
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var library: Library
    @State private var sources = [Video]()
    @State private var selected: Video?
    @State private var video: Video?
    @State private var credits: Credits?
    @State private var discovering = true
    @State private var failure: String?
    @State private var message: String?
    @State private var index = 0
    @State private var probes = [String: SourceProbe]()
    @State private var probeID = UUID()
    @State private var loadID = UUID()
    @State private var reload = UUID()
    @State private var discoveryID = UUID()
    @State private var creditsID = UUID()
    @State private var showSources = false
    @State private var showPoster = false
    @State private var reversed = false
    @State private var saving = false
    @State private var previousLabel: String?
    private var record: WatchEntry? { library.history(film)?.entry }
    private var favorite: Bool { library.favorite(film) != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                summary
                if !sources.isEmpty { selector }
                else if discovering && failure == nil { sourceSkeleton }
                if let failure {
                    RetryView(message: failure) {
                        self.failure = nil
                        if selected == nil { reload = UUID() } else { loadID = UUID() }
                    }.frame(maxWidth: .infinity)
                    Button("搜索其他片源") { router.pages.append(.search(film.title)) }
                } else if let video {
                    episodes(video)
                } else { episodeSkeleton }
                if !details.empty { CreditsView(info: details) }
                else if credits == nil { CreditsSkeleton() }
            }
            .padding(20).frame(maxWidth: 850)
            .background(ScrollTarget(enabled: router.action == nil))
        }
        .refreshable {
            async let info: Void = loadCredits()
            let selection = loadID
            await discover(refreshing: true)
            // Choosing a new source already starts its own detail request.
            if selection == loadID, !Task.isCancelled { await load(refreshing: true) }
            await info
        }
        .background(Color.canvas.ignoresSafeArea())
        .environment(\.skeletonActive, !showPoster && !showSources && router.action == nil && router.playback == nil)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    saving = true
                    Task {
                        defer { saving = false }
                        do { try await library.toggleFavorite(favorite ? film : (video.map { Film($0) } ?? film)) }
                        catch { message = error.localizedDescription }
                    }
                } label: {
                    Image(systemName: "heart").foregroundStyle(favorite ? Color.moon : Color.primary)
                        .frame(width: 40, height: 40).background(Color.moon.opacity(favorite ? 0.14 : 0), in: Circle())
                }.disabled(saving).accessibilityLabel(favorite ? "取消收藏" : "添加收藏")
            }
        }
        .alert("操作失败", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: { Text(message ?? "") }
        .sheet(isPresented: $showSources) { sourceList }
        .fullScreenCover(isPresented: $showPoster) {
            ZStack(alignment: .topTrailing) {
                Artwork(path: film.poster, fit: true).ignoresSafeArea().onTapGesture { showPoster = false }
                Button { showPoster = false } label: { Image(systemName: "xmark").padding().background(.thinMaterial, in: Circle()) }.padding()
            }
        }
        .task { await loadCredits() }
        .task(id: reload) { await discover() }
        .task(id: loadID) { await load() }
        .task(id: probeID) { await probe() }
        .onChange(of: router.playback?.id) { id in
            guard id == nil, let item = library.history(film) else { return }
            index = item.entry.episode
            if let source = sources.first(where: { $0.key == item.id }), source.key != selected?.key {
                choose(source)
            }
        }
    }

    private var details: Credits {
        var info = Credits(video ?? film.first)
        guard let credits else { return info }
        if !credits.director.isEmpty { info.director = credits.director }
        if !credits.cast.isEmpty { info.cast = credits.cast }
        if !credits.intro.isEmpty { info.intro = credits.intro }
        return info
    }

    private var summary: some View {
        VStack(spacing: 18) {
            HStack(alignment: .top, spacing: 18) {
                CoverLink(film: film, tap: { showPoster = true }) { Poster(film: film).frame(width: 110) }
                VStack(alignment: .leading, spacing: 10) {
                    Text(film.title).font(.title2.bold())
                    if !film.rate.isEmpty { Label(film.rate, systemImage: "star").foregroundStyle(Color.moonText) }
                    Text([film.year, video?.remarks ?? film.first?.remarks ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                    if record != nil { Button("从头播放") { start(0, resume: false) }.disabled(video == nil) }
                }
                Spacer(minLength: 0)
            }
            Button { start(index, resume: true) } label: {
                Label(record == nil ? "立即播放" : "继续播放 · 第 \(index + 1) 集", systemImage: "play")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(Color.onMoon).background(Color.moon, in: Capsule())
            }.disabled(video == nil).opacity(video == nil ? 0.5 : 1)
        }
    }

    private var sourceSkeleton: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("视频源").font(.headline)
            HStack {
                ForEach(0..<3, id: \.self) { _ in SkeletonView(radius: 18).frame(height: 36) }
            }
            SkeletonView().frame(width: 144, height: 14).frame(height: 36)
        }
    }

    private var episodeSkeleton: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选集").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 8)], spacing: 8) {
                ForEach(0..<10, id: \.self) { _ in SkeletonView(radius: 14).frame(height: 44) }
            }
        }
    }

    private var selector: some View {
        VStack(spacing: 10) {
            HStack {
                Text("视频源").font(.headline)
                Spacer()
                Button { showSources = true } label: {
                    HStack(spacing: 4) { Text("全部 \(sources.count)"); Image(systemName: "chevron.right") }
                }.font(.subheadline)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(sources) { source in
                            Button { choose(source) } label: { Text(source.sourceName).pill(selected?.id == source.id) }.id(source.id)
                        }
                        if discovering { SkeletonView(radius: 18).frame(width: 92, height: 36) }
                    }.background(ScrollTarget(enabled: false))
                }
                .onChange(of: selected?.id) { value in
                    if let value { withAnimation { proxy.scrollTo(value, anchor: .center) } }
                }
            }
            HStack(spacing: 8) {
                if let key = selected?.key, let result = probes[key] {
                    if let quality = result.quality { Text(quality) }
                    if let speed = result.speed { Text(speed).foregroundStyle(Color.moonText) }
                    if let latency = result.latency { Text(latency) }
                    if result.quality == nil && result.speed == nil && result.latency == nil { Text("暂无测速数据") }
                } else if failure == nil {
                    SkeletonView().frame(width: 96, height: 14)
                    if video != nil { Text("正在测速…") }
                }
                Spacer()
                Button {
                    if let video { probes[video.key] = nil; probeID = UUID() }
                } label: { Image(systemName: "arrow.clockwise").frame(width: 44, height: 44) }
                    .accessibilityLabel("重新测速").disabled(video == nil)
            }.font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary).frame(height: 36)
        }
    }

    private var sourceList: some View {
        ChoicePanel(title: "全部视频源", close: { showSources = false }) {
            ChoiceGrid(options: sources, selected: selected, label: \.sourceName, detail: sourceSummary,
                       minimum: 148, loading: discovering) { source in
                choose(source)
                showSources = false
            }
            .refreshable { await discover(refreshing: true) }
        }
    }

    private func sourceSummary(_ source: Video) -> String {
        let result = probes[source.key]
        let summary = result?.summary ?? (source.id == selected?.id ? "测速中" : "未测速")
        return [summary, result?.bitrate ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private func episodes(_ detail: Video) -> some View {
        HStack {
            Text("选集").font(.headline)
            Text("\(detail.episodes.count) 集").foregroundStyle(.secondary).font(.caption)
            Spacer()
            if detail.episodes.count > 1 {
                Button { reversed.toggle() } label: {
                    Label(reversed ? "倒序" : "正序", systemImage: "arrow.up.arrow.down")
                }.font(.subheadline)
            }
        }
        if detail.episodes.count == 1 {
            Button { start(0, resume: true) } label: { Text("正片").pill(true) }
        } else {
            EpisodePages(video: detail, current: index, reversed: reversed) { start($0, resume: true) }
        }
    }

    private func start(_ number: Int, resume: Bool) {
        guard let video, video.episodes.indices.contains(number) else { return }
        index = number
        let seconds = resume && record?.episode == number ? record?.play_time ?? 0 : 0
        router.playback = PlaybackRequest(video: video, index: number, seconds: seconds, choices: sources)
    }

    private func loadCredits() async {
        let id = UUID()
        creditsID = id
        let info = await api.credits(for: film)
        if !Task.isCancelled, creditsID == id, credits == nil || !info.empty { credits = info }
    }

    private func discover(refreshing: Bool = false) async {
        guard refreshing || sources.isEmpty else { return }
        let id = UUID()
        discoveryID = id
        discovering = true
        if sources.isEmpty { failure = nil }
        defer { if discoveryID == id { discovering = false } }
        if refreshing {
            let current = selected
            do {
                let found = try await api.refreshedSources(for: film, keeping: current)
                guard !Task.isCancelled, discoveryID == id, selected?.id == current?.id else { return }
                sources = found
                if selected == nil, let first = found.first { choose(first) }
                if found.isEmpty { failure = "暂未找到匹配片源" }
            } catch {
                guard !Task.isCancelled, discoveryID == id else { return }
                if sources.isEmpty { failure = error.localizedDescription }
                else { message = error.localizedDescription }
            }
            return
        }
        var found = film.sources
        let last = library.history(film)
        if let known = last?.film.first ?? film.first {
            if !found.contains(where: { $0.id == known.id }) { found.insert(known, at: 0) }
            sources = found
            index = last?.entry.episode ?? 0
            choose(known)
        }
        if film.sources.count < 2 {
            do {
                let matches = try await api.sources(for: film)
                guard !Task.isCancelled, discoveryID == id else { return }
                var seen = Set(found.map(\.id))
                found += matches.filter { seen.insert($0.id).inserted }
            } catch {
                guard !Task.isCancelled, discoveryID == id else { return }
                if found.isEmpty { failure = error.localizedDescription; return }
            }
        }
        sources = found
        if selected == nil, let first = found.first { choose(first) }
        if found.isEmpty { failure = "暂未找到匹配片源" }
    }

    private func choose(_ source: Video) {
        guard source.id != selected?.id || failure != nil else { return }
        previousLabel = video?.episodeName(index)
        selected = source
        video = nil
        failure = nil
        loadID = UUID()
        probeID = UUID()
    }

    private func load(refreshing: Bool = false) async {
        guard let selected, refreshing || video == nil else { return }
        let id = loadID
        do {
            let detail = try await api.detail(selected)
            guard !Task.isCancelled, id == loadID else { return }
            if let video {
                index = video.matchingEpisode(in: detail, at: index) ?? 0
            } else if let previousLabel, let matched = detail.episodeTitles.firstIndex(of: previousLabel) {
                index = matched
            }
            if !detail.episodes.indices.contains(index) { index = 0 }
            video = detail
            failure = nil
            if refreshing { probes[detail.key] = nil }
            probeID = UUID()
        } catch {
            guard !Task.isCancelled, id == loadID else { return }
            if video == nil { failure = error.localizedDescription }
            else { message = error.localizedDescription }
        }
    }

    private func probe() async {
        guard let video, probes[video.key] == nil, let account = api.account else { return }
        let id = probeID
        let value = await SourceProbe.run(video, index: index, account: account)
        if !Task.isCancelled && id == probeID { probes[video.key] = value }
    }
}

struct EpisodePagination {
    let columns: Int
    let perPage: Int
    let pages: Int
    let currentPage: Int

    init(width: CGFloat, total: Int, current: Int, reversed: Bool) {
        columns = max(3, Int(width / 64))
        perPage = columns * 3
        pages = (total + perPage - 1) / perPage
        let offset = max(0, reversed ? total - 1 - current : current)
        currentPage = min(max(0, pages - 1), offset / perPage)
    }
}

struct EpisodePages: View {
    let video: Video
    let current: Int
    let reversed: Bool
    let select: (Int) -> Void
    @State private var page = 0
    @State private var pages = 1
    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { box in
                let total = video.episodes.count
                let layout = EpisodePagination(width: box.size.width, total: total, current: current, reversed: reversed)
                let count = layout.perPage
                TabView(selection: $page) {
                    ForEach(0..<layout.pages, id: \.self) { p in
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: layout.columns), spacing: 8) {
                            ForEach((p * count)..<min(total, (p + 1) * count), id: \.self) { offset in
                                let index = reversed ? total - 1 - offset : offset
                                Button { select(index) } label: {
                                    Text(video.episodeName(index)).font(.caption).lineLimit(2)
                                        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
                                        .foregroundStyle(index == current ? Color.onMoon : Color.primary)
                                        .background(index == current ? Color.moon : Color.panel, in: RoundedRectangle(cornerRadius: 14))
                                }
                            }
                        }.frame(maxHeight: .infinity, alignment: .top).tag(p)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .onAppear { pages = layout.pages; page = layout.currentPage }
                .onChange(of: layout.pages) { pages = $0; page = layout.currentPage }
                .onChange(of: layout.currentPage) { page = $0 }
                .onChange(of: reversed) { _ in page = layout.currentPage }
            }.frame(height: 148)
            if pages > 1 {
                PageDots(count: pages, page: $page)
            }
        }
    }
}
