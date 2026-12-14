import SwiftUI

struct DetailView: View {
    @EnvironmentObject private var api: MoonAPI
    @Environment(\.horizontalSizeClass) private var size
    let choices: [Video]
    @State private var selected: Video
    @State private var detail: Video?
    @State private var failure: String?
    @State private var revision = UUID()
    @State private var episode: Int?

    init(video: Video, choices: [Video]) {
        self.choices = choices
        _selected = State(initialValue: video)
    }

    var body: some View {
        ScrollView {
            if size == .regular {
                HStack(alignment: .top, spacing: 30) {
                    summary.frame(width: 260)
                    episodes
                }.padding(28)
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    summary
                    episodes
                }.padding()
            }
        }
        .background(Color.canvas.ignoresSafeArea())
        .navigationTitle(selected.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: revision) { await load() }
        .fullScreenCover(isPresented: Binding(get: { episode != nil }, set: { if !$0 { episode = nil } })) {
            if let detail, let episode {
                PlayerScreen(video: detail, index: episode, choices: choices) { newSource, newDetail in
                    selected = newSource
                    self.detail = newDetail
                }
            }
        }
    }

    private var summary: some View {
        let info = detail ?? selected
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                Poster(video: info.poster.isEmpty ? selected : info).frame(width: 104)
                VStack(alignment: .leading, spacing: 10) {
                    Text(selected.title).font(.title2.bold())
                    Text([selected.year, selected.remarks].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button { episode = 0 } label: {
                        Label("立即播放", systemImage: "play.fill")
                            .font(.headline).padding(.vertical, 4)
                    }.buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(detail == nil)
                }
            }
            if !info.synopsis.isEmpty {
                Text(info.synopsis).font(.callout).lineSpacing(5).foregroundStyle(.secondary)
            }
        }
    }

    private var episodes: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("选集").font(.title3.bold())
                Spacer()
                Menu {
                    ForEach(choices) { choice in
                        Button {
                            selected = choice
                            reload()
                        } label: {
                            if choice.id == selected.id {
                                Label(choice.sourceName, systemImage: "checkmark")
                            } else {
                                Text(choice.sourceName)
                            }
                        }
                    }
                } label: {
                    Label(selected.sourceName, systemImage: "arrow.triangle.2.circlepath")
                }
            }
            if let failure {
                RetryView(message: failure, retry: reload).frame(maxWidth: .infinity)
            } else if let detail {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10)], spacing: 10) {
                    ForEach(detail.episodes.indices, id: \.self) { index in
                        Button { episode = index } label: {
                            Text(detail.episodeName(index)).font(.subheadline)
                                .lineLimit(2).frame(maxWidth: .infinity, minHeight: 46)
                                .background(Color.panel, in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding()
            }
        }
    }

    private func reload() {
        detail = nil
        failure = nil
        revision = UUID()
    }

    private func load() async {
        guard detail == nil else { return }
        let id = revision
        do {
            let video = try await api.detail(selected)
            guard id == revision, !Task.isCancelled else { return }
            detail = video
        } catch {
            guard id == revision, !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
    }
}
