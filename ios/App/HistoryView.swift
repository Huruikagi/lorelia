import SwiftUI

func turnLabel(_ turn: UInt32) -> String {
    turn == 0 ? "冒頭" : "ターン\(turn)"
}

struct HistoryFeed {
    static let recentCount = 5
    var query = ""
    var anchor: UInt32?
    private(set) var boundary: UInt32?
    private(set) var scenes: [HistoryScene] = []
    private(set) var loadedQuery: String?
    private(set) var more: UInt32?

    // The database returns an inclusive, newest-first page. Only searches keep that order.
    mutating func receive(_ page: [HistoryScene], search: String, through: UInt32?) {
        guard query.trimmed == search else { return }
        if let through {
            guard loadedQuery == search, through == more else { return }
        } else {
            anchor = nil
            boundary = nil
            scenes = []
            loadedQuery = search
        }
        if search.isEmpty {
            let batch = through == nil ? page.prefix(Self.recentCount) : page[...]
            boundary = scenes.first?.turn
            scenes.insert(contentsOf: batch.reversed(), at: 0)
            more = batch.last.flatMap { $0.turn > 0 ? $0.turn - 1 : nil }
        } else {
            scenes.append(contentsOf: page)
            more = page.count == 30 ? page.last.flatMap { $0.turn > 0 ? $0.turn - 1 : nil } : nil
        }
    }
}

struct HistoryView: View {
    let local: LocalStory
    let story: StorySnapshot
    @Binding var feed: HistoryFeed
    @State private var loadingMore = false
    @State private var failed = false
    @State private var recentHeights: [UInt32: CGFloat] = [:]
    private let markerHeight: CGFloat = 44
    private var search: String { feed.query.trimmed }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("台詞・行動・要約を検索", text: $feed.query)
                        .submitLabel(.search).autocorrectionDisabled()
                    if !feed.query.isEmpty {
                        Button("消去", systemImage: "xmark.circle.fill") { feed.query = "" }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary)
                    }
                }.padding(10).background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
                NavigationLink("冒頭", value: JournalRoute.scene(0))
            }.padding(.horizontal).font(.callout)
            if feed.loadedQuery != search {
                if failed { failure } else { ProgressView() }
                Spacer()
            } else if feed.scenes.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                GeometryReader { area in
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                if search.isEmpty { earlier }
                                ForEach(feed.scenes, id: \.turn) { scene in
                                    row(scene)
                                }
                                if !search.isEmpty { earlier }
                            }.scrollTargetLayout().padding(.horizontal, 20)
                            // Short recaps need room below them to keep the old first row in place.
                            if feed.boundary != nil {
                                let height = recentHeights.values.reduce(0, +)
                                Color.clear.frame(height: max(0, area.size.height - height - markerHeight))
                            }
                        }
                        .scrollPosition(id: $feed.anchor, anchor: .top)
                        .scrollDismissesKeyboard(.interactively)
                        .onChange(of: feed.boundary) { _, turn in
                            if let turn { proxy.scrollTo(turn, anchor: .top) }
                        }
                    }
                }
            }
        }
        .task(id: search) {
            failed = false
            guard feed.loadedQuery != search else { return }
            let term = search
            if !term.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await load(term, through: nil)
        }
    }

    private func row(_ scene: HistoryScene) -> some View {
        VStack(spacing: 0) {
            if feed.boundary == scene.turn {
                Label("以前の場面を上に追加しました", systemImage: "arrow.up")
                    .font(.footnote).foregroundStyle(Color.pine).frame(minHeight: markerHeight)
            }
            NavigationLink(value: JournalRoute.scene(scene.turn)) {
                HStack(spacing: 12) {
                    HistoryRow(scene: scene, query: search)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 8).contentShape(Rectangle())
                .overlay(alignment: .bottom) { Color.secondary.opacity(0.2).frame(height: 0.5) }
            }
            .buttonStyle(.plain)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                if search.isEmpty && Int(story.turnCount) - Int(scene.turn) < HistoryFeed.recentCount {
                    recentHeights[scene.turn] = height
                }
            }
        }.id(scene.turn)
    }

    @ViewBuilder private var earlier: some View {
        if failed { failure }
        else if let more = feed.more {
            Button {
                loadingMore = true
                let term = search
                Task {
                    await load(term, through: more)
                    loadingMore = false
                }
            } label: {
                Label(search.isEmpty ? "さらに前の場面を読む" : "以前の検索結果を表示",
                      systemImage: search.isEmpty ? "chevron.up" : "chevron.down")
                    .font(.subheadline).frame(minHeight: markerHeight)
            }.disabled(loadingMore)
        }
    }

    private var failure: some View {
        Text("履歴を読み込めませんでした。もう一度開いてください。")
            .font(.callout).foregroundStyle(Color.warningText).padding()
    }

    private func load(_ term: String, through: UInt32?) async {
        do {
            let page = try await local.history(story, through: through ?? story.turnCount, query: term)
            try Task.checkCancellation()
            feed.receive(page, search: term, through: through)
        } catch {
            if !Task.isCancelled && search == term { failed = true }
        }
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
            Text(snippet).lineLimit(query.isEmpty ? nil : 3).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 5)
    }
}

struct SceneReader: View {
    @ObservedObject var book: Book
    let local: LocalStory
    let story: StorySnapshot
    @State var turn: UInt32
    @State private var scene: HistoryScene?
    @State private var archive: SceneRecord?
    @State private var roll: DiceRoll?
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
                    if let roll { DiceView(roll: roll, display: book.vault.diceDisplay ?? .hidden) }
                    InterludeShelf(book: book, first: turn, through: turn)
                    DisclosureGroup("この場面の要約") {
                        Text(scene.recap).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                    }
                    NavigationLink(value: JournalRoute.record(turn)) {
                        Label("軌跡に残す", systemImage: "pin")
                    }
                    Button("この場面の記録", systemImage: "book.closed") {
                        Task {
                            do { archive = try await local.archive(book.story ?? story, turn: turn) }
                            catch { failed = true }
                        }
                    }
                    NavigationLink(value: JournalRoute.branch(turn)) {
                        Label("ここから別の世界を作る", systemImage: "arrow.triangle.branch")
                    }.disabled(book.busy)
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
                let savedRoll = try? await local.archive(book.story ?? story, turn: turn).roll
                try Task.checkCancellation()
                roll = savedRoll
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
