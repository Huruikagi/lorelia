import SwiftUI

func turnLabel(_ turn: UInt32) -> String {
    turn == 0 ? "冒頭" : "ターン\(turn)"
}

struct HistoryView: View {
    @ObservedObject var book: Book
    let local: LocalStory
    let story: StorySnapshot
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var scenes: [HistoryScene] = []
    @State private var more: UInt32?
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(scenes, id: \.turn) { scene in
                        NavigationLink(value: scene.turn) {
                            HistoryRow(scene: scene, query: query.trimmed)
                        }
                    }
                } header: {
                    Text("現在　\(turnLabel(story.turnCount))")
                }
                if busy {
                    ProgressView().frame(maxWidth: .infinity)
                } else if failed {
                    Text("履歴を読み込めませんでした。閉じてもう一度お試しください。")
                } else if scenes.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if let more {
                    Button("さらに前の場面を読む") {
                        Task { await load(through: more, search: query, append: true) }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Color.paper)
            .navigationTitle("物語の履歴")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "台詞・行動・要約を検索")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { NavigationLink("冒頭", value: UInt32(0)) }
            }
            .navigationDestination(for: UInt32.self) { turn in
                SceneReader(book: book, local: local, story: story, turn: turn)
            }
            .task(id: query) {
                scenes = []
                failed = false
                busy = true
                if !query.isEmpty {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
                await load(through: story.turnCount, search: query, append: false)
            }
        }.readingAppearance()
    }

    private func load(through: UInt32, search: String, append: Bool) async {
        busy = true
        do {
            let page = try await local.history(book.story ?? story, through: through, query: search)
            guard !Task.isCancelled, query == search else { return }
            if append { scenes.append(contentsOf: page) } else { scenes = page }
            if page.count == 30, let last = page.last, last.turn > 0 {
                more = last.turn - 1
            } else { more = nil }
        } catch {
            guard !Task.isCancelled, query == search else { return }
            failed = true
        }
        busy = false
    }
}

struct HistoryRow: View {
    let scene: HistoryScene
    let query: String

    private var snippet: String {
        if !query.isEmpty {
            for text in [scene.prompt, scene.reply, scene.recap] {
                if let range = text.range(of: query) {
                    let left = text[..<range.lowerBound]
                    return (left.count > 24 ? "…" : "") + String(left.suffix(24)) + String(text[range.lowerBound...])
                }
            }
        }
        return scene.recap
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(turnLabel(scene.turn)).font(.caption.bold()).foregroundStyle(Color.pine)
            Text(snippet).lineLimit(3).lineSpacing(4)
        }.padding(.vertical, 5)
    }
}

struct SceneReader: View {
    @ObservedObject var book: Book
    let local: LocalStory
    let story: StorySnapshot
    @State var turn: UInt32
    var allowJournal = true
    @State private var scene: HistoryScene?
    @State private var archive: SceneRecord?
    @State private var cast = SceneCast()
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let scene, scene.turn == turn {
                    if !scene.prompt.isEmpty {
                        Dialogue(text: AttributedString(scene.prompt), cast: cast, player: true)
                    }
                    Dialogue(text: AttributedString(scene.reply), cast: cast)
                    DisclosureGroup("この場面の要約") {
                        Text(scene.recap).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                    }
                    if allowJournal { JournalButton(book: book, turn: turn) }
                    Button("この場面の記録", systemImage: "book.closed") {
                        Task {
                            do { archive = try await local.archive(book.story ?? story, turn: turn) }
                            catch { failed = true }
                        }
                    }
                } else if !failed {
                    ProgressView()
                }
                if failed { Text("記録を読み込めませんでした。").foregroundStyle(Color.warningText) }
            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .id(turn)
        .modifier(SceneLinks(book: book, story: book.story ?? story))
        .background(Color.paper)
        .navigationTitle(turnLabel(turn))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button("前の場面") { turn -= 1 }.disabled(turn == 0)
                Spacer()
                Button("次の場面") { turn += 1 }.disabled(turn >= story.turnCount)
            }.padding().background(.regularMaterial)
        }
        .task(id: turn) {
            failed = false
            do {
                let page = try await local.history(book.story ?? story, through: turn)
                let speakers = try? await local.sceneCast(book.story ?? story, turn: turn)
                try Task.checkCancellation()
                cast = speakers ?? SceneCast()
                scene = page.first
                failed = scene?.turn != turn
            } catch { if !Task.isCancelled { failed = true } }
        }
        .sheet(isPresented: Binding(get: { archive != nil }, set: { if !$0 { archive = nil } })) {
            if let archive { WikiBrowser(book: book, record: archive, recordTurn: turn) }
        }
    }
}
