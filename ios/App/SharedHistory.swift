import SwiftUI

// Carry the archive cutoff through every wiki link, including the pre-scene view.
struct SharedHistory {
    let local: LocalStory
    let story: StorySnapshot
    let through: UInt32
    let book: Book?

    init?(local: LocalStory?, story: StorySnapshot?, turn: UInt32? = nil, before: Bool = false, book: Book? = nil) {
        guard let local, let story, story.opening != nil else { return nil }
        let cutoff = turn ?? story.turnCount
        guard cutoff <= story.turnCount, !before || cutoff > 0 else { return nil }
        self.book = book
        self.local = local
        self.story = story
        self.through = before ? cutoff - 1 : cutoff
    }

    func load(player: String, person: String) async throws -> [SharedMoment] {
        try await local.moments(story, player: player, person: person, through: through)
    }
}

struct SharedHistoryCard: View {
    let history: SharedHistory
    let world: World
    let person: WikiPage
    @State private var moments: [SharedMoment]?
    @State private var failed = false
    @State private var showing = false

    var body: some View {
        Group {
            if let moments, let latest = moments.last {
                Button { showing = true } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            Label("あなたとの歩み　\(moments.count)件", systemImage: "person.2")
                                .font(.subheadline.bold()).foregroundStyle(Color.pine)
                            Text(latest.relation).font(.headline)
                            Text(latest.summary).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").foregroundStyle(Color.pine)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(16).background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showing) {
                    SharedHistoryList(history: history, person: person, clock: world.timeline, moments: moments)
                }
            } else if failed {
                Text("二人の歩みを読み込めませんでした。").font(.footnote).foregroundStyle(Color.warningText)
            } else if moments != nil {
                Label("二人の出会いや転機はまだ記録されていません。", systemImage: "person.2")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task {
            do {
                let result = try await history.load(player: world.player, person: person.id)
                try Task.checkCancellation()
                moments = result
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct SharedHistoryList: View {
    let history: SharedHistory
    let person: WikiPage
    let clock: Timeline
    let moments: [SharedMoment]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                HStack(spacing: 14) {
                    Portrait(parts: person.portraitParts, size: 56, photo: person.photo)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(person.title).font(.title2.bold())
                        if let last = moments.last { Text(last.relation).foregroundStyle(Color.pine) }
                    }
                }.listRowBackground(Color.clear)
                Section {
                    ForEach(moments, id: \.turn) { moment in
                        NavigationLink(value: moment.turn) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(turnLabel(moment.turn) + "　" + clock.date(moment.at))
                                    .font(.caption).monospacedDigit().foregroundStyle(Color.pine)
                                Text(moment.summary).font(.body).lineSpacing(4)
                                Text(moment.relation).font(.subheadline).foregroundStyle(.secondary)
                            }.padding(.vertical, 6)
                        }
                    }
                } header: {
                    Text("\(turnLabel(history.through)) までの歩み")
                } footer: {
                    Text("場面を選ぶと、そのときの原文を読み返せます。")
                }
            }
            .scrollContentBackground(.hidden).background(Color.paper)
            .navigationTitle("あなたとの歩み").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
            .navigationDestination(for: UInt32.self) { turn in
                SharedScene(history: history, turn: turn)
            }
        }.readingAppearance()
    }
}

// A single, read-only scene. No forward navigation beyond an archived page.
struct SharedScene: View {
    let history: SharedHistory
    let turn: UInt32
    @State private var scene: HistoryScene?
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let scene {
                    if !scene.prompt.isEmpty { StoryText(scene.prompt, player: true) }
                    StoryText(scene.reply)
                } else if failed {
                    Text("この場面を読み込めませんでした。").foregroundStyle(Color.warningText)
                } else { ProgressView() }
            }.padding(20)
        }
        .background(Color.paper)
        .navigationTitle(turnLabel(turn)).navigationBarTitleDisplayMode(.inline)
        .task(id: turn) {
            scene = nil
            failed = false
            guard turn <= history.through else { failed = true; return }
            do {
                let page = try await history.local.history(history.story, through: turn)
                try Task.checkCancellation()
                guard let first = page.first, first.turn == turn else { failed = true; return }
                scene = first
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
