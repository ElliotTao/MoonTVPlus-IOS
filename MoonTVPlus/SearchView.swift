import SwiftUI

struct Poster: View {
    let video: Video
    @EnvironmentObject private var api: MoonAPI

    var body: some View {
        Rectangle().fill(Color.panel)
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                AsyncImage(url: video.poster.isEmpty ? nil : URL(string: video.poster, relativeTo: api.account?.server)?.absoluteURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: "film").font(.title).foregroundStyle(.secondary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }
}

struct RetryView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("重试", action: retry).buttonStyle(.bordered)
        }.padding()
    }
}

struct SearchView: View {
    @EnvironmentObject private var api: MoonAPI
    @State private var keyword = ""
    @State private var submitted = ""
    @State private var results: [Video] = []
    @State private var source = ""
    @State private var loading = false
    @State private var settings = false
    @State private var failure: String?
    @State private var requestID = UUID()

    private var sources: [Video] {
        var seen = Set<String>()
        return results.filter { seen.insert($0.source).inserted }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if loading {
                    ProgressView("正在搜索「\(submitted)」")
                } else if let failure {
                    RetryView(message: failure) { search(submitted) }
                } else if submitted.isEmpty {
                    VStack(spacing: 18) {
                        MoonMark()
                        Text("搜索电影、剧集或动漫").font(.headline).foregroundStyle(.secondary)
                    }
                } else if results.isEmpty {
                    Text("没有找到「\(submitted)」").foregroundStyle(.secondary)
                } else {
                    grid
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.canvas.ignoresSafeArea())
            .navigationTitle("MoonTVPlus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { settings = true } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                }
            }
            .searchable(text: $keyword, placement: .navigationBarDrawer(displayMode: .always), prompt: "输入片名")
            .onSubmit(of: .search) { search(keyword.trimmed) }
            .onChange(of: keyword) { if $0.isEmpty { search("") } }
            .sheet(isPresented: $settings) { SettingsView() }
            .task(id: requestID) { await performSearch() }
        }
    }

    private var grid: some View {
        ScrollView {
            HStack {
                Text("\(results.count) 条结果").foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Picker("视频源", selection: $source) {
                        Text("全部来源").tag("")
                        ForEach(sources) { item in Text(item.sourceName).tag(item.source) }
                    }
                } label: {
                    Label(sources.first { $0.source == source }?.sourceName ?? "全部来源",
                          systemImage: "line.3.horizontal.decrease.circle")
                }
            }.font(.subheadline).padding(.vertical, 12)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 106, maximum: 190), spacing: 12)],
                      alignment: .leading, spacing: 20) {
                ForEach(results.filter { source.isEmpty || source == $0.source }) { video in
                    NavigationLink {
                        DetailView(video: video, choices: video.alternatives(in: results))
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Poster(video: video)
                                .overlay(alignment: .bottomTrailing) {
                                    if !video.remarks.isEmpty {
                                        Text(video.remarks).font(.caption2.bold())
                                            .lineLimit(1).padding(5)
                                            .background(.black.opacity(0.75), in: Capsule()).padding(5)
                                    }
                                }
                            Text(video.title).font(.subheadline.bold()).lineLimit(1)
                            Text([video.year, video.sourceName].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .scrollDismissesKeyboard(.immediately)
    }

    private func search(_ text: String) {
        submitted = text
        source = ""
        failure = nil
        results = []
        loading = !text.isEmpty
        requestID = UUID()
    }

    private func performSearch() async {
        guard loading else { return }
        let id = requestID
        defer { if requestID == id && !Task.isCancelled { loading = false } }
        do {
            let found = try await api.search(submitted)
            guard requestID == id, !Task.isCancelled else { return }
            results = found
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
    }
}
