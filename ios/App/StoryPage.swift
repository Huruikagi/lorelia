import SwiftUI

struct StoryPage: View {
    @ObservedObject var book: Book
    let story: StorySnapshot
    let opening: String
    @State private var archive: SceneRecord?
    @State private var history = false
    @State private var recap = false
    @State private var article: SceneArticle?
    @State private var editingMob: MobPortrait?
    @AppStorage(DisplayKey.terms) private var terms = true
    @State private var links = TranscriptLinks()
    @AppStorage(DisplayKey.portraits) private var portraits = true
    private var linkRevision: String { story.revision + (terms ? "-terms" : "") + (portraits ? "-faces" : "") }

    private func line(_ index: Int, _ text: String, player: Bool = false) -> some View {
        let current = links.revision == story.revision
        let linked = current && terms ? links.lines[index] : nil
        let cast = current ? links.casts[index] : nil
        let editable = !player && !book.busy && index == story.messages.count - 1
        return Dialogue(text: linked ?? AttributedString(text), cast: cast ?? SceneCast(), player: player,
                        editMob: editable ? { editingMob = $0 } : nil)
    }
    @State private var visibleMessage: Int?
    @State private var didPosition = false
    @State private var readingAnchor: Int?
    private var skipped: Int { Int(story.turnCount) - story.messages.count / 2 }

    private var historyButton: some View {
        Button { book.draftCursor.finishTyping(); history = true } label: {
            Label("履歴", systemImage: "clock.arrow.circlepath")
        }.disabled(book.busy)
    }

    private func settings(_ turn: Int) -> some View {
        HStack(spacing: 18) {
            Button {
                guard let local = book.local else { return }
                book.run("設定集を読み込み中") {
                    archive = try await local.archive(story, turn: UInt32(turn))
                }
            } label: {
                Label("この場面の記録", systemImage: "book.closed")
            }.disabled(book.busy)
            JournalButton(book: book, turn: UInt32(turn))
        }.font(.caption)
    }

    var body: some View {
        VStack(spacing: 0) {
            transcript
            composer
        }
        .task(id: linkRevision) {
            guard terms || portraits, let local = book.local else { links = TranscriptLinks(); return }
            if let result = try? await local.termLinks(story, terms: terms), !Task.isCancelled { links = result }
        }
        .sheet(item: $article) { item in ArticleSheet(item: item) }
        .sheet(item: $editingMob) { mob in
            AvatarEditor(parts: mob.parts, mobName: mob.name) { parts in
                guard parts != mob.parts, let local = book.local, var world = story.world else { return }
                world.setMob(MobPortrait(name: mob.name, parts: parts))
                let edited = world
                book.run("アイコンを保存中") {
                    book.updateStory(try await local.save(story, world: edited))
                }
            }
        }
        .sheet(isPresented: $recap) {
            if let local = book.local { RecapSheet(book: book, local: local, story: story) }
        }
        .sheet(isPresented: $history) {
            if let local = book.local { HistoryView(book: book, local: local, story: story) }
        }
        .sheet(isPresented: Binding(get: { archive != nil }, set: { if !$0 { archive = nil } })) {
            if let archive { WikiBrowser(book: book, record: archive) }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(story.world?.title ?? "").font(.title.bold())
                    if skipped == 0 {
                        VStack(alignment: .leading, spacing: 8) {
                            line(-1, opening)
                            settings(0)
                        }.id(-1)
                    } else {
                        Button("以前の場面を履歴で読み返す") { history = true }
                            .disabled(book.busy).font(.callout)
                        Divider()
                    }
                    ForEach(story.messages.indices, id: \.self) { i in
                        let line = story.messages[i]
                        if line.role == "user" {
                            self.line(i, line.content, player: true).id(i)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                self.line(i, line.content)
                                settings(skipped + (i+1)/2)
                            }.id(i)
                        }
                    }
                    if let outgoing = book.outgoing {
                        Dialogue(text: AttributedString(outgoing),
                                 cast: story.world.map { SceneCast($0) } ?? SceneCast(), player: true)
                    }
                    if !book.pending.isEmpty {
                        if book.rewriting { Label("再生成中", systemImage: "arrow.clockwise").font(.caption) }
                        StoryText(book.pending)
                    }
                    if book.outgoing != nil || book.rewriting {
                        Label("応答の完了後に保存します", systemImage: "hourglass")
                            .font(.footnote).foregroundStyle(.secondary).id("end")
                    } else {
                        JournalButton(book: book).font(.subheadline.bold())
                        if !book.metrics.isEmpty {
                            DisclosureGroup("生成の記録") { Text(book.metrics).monospacedDigit() }.font(.caption)
                        }
                        if let clock = story.world?.timeline, !clock.at.isEmpty {
                            CurrentSituation(clock: clock)
                        }
                        HStack {
                            Label("オートセーブ済み", systemImage: "checkmark.circle")
                            Spacer()
                            Text(turnLabel(story.turnCount))
                        }.font(.footnote).foregroundStyle(Color.pine).id("end")
                    }
                }.scrollTargetLayout().padding(20)
            }
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "lorelia", url.host == "scene", terms,
                      links.revision == story.revision, !book.busy, let local = book.local,
                      url.pathComponents.count == 3, let turn = UInt32(url.pathComponents[1])
                else { return .discarded }
                book.run("設定を読み込み中") {
                    let world = try await local.archive(story, turn: turn).after
                    if let page = world.page(url.lastPathComponent) {
                        article = SceneArticle(world: world, page: page, turn: turn)
                    }
                }
                return .handled
            })
            .scrollDismissesKeyboard(.interactively)
            .scrollPosition(id: $visibleMessage, anchor: .top)
            .onAppear {
                if !didPosition && !story.messages.isEmpty { proxy.scrollTo("end", anchor: .bottom) }
                didPosition = true
            }
            .onChange(of: book.panel) { old, current in
                if current == .display {
                    readingAnchor = visibleMessage
                } else if old == .display, let readingAnchor {
                    proxy.scrollTo(readingAnchor, anchor: .top)
                }
            }
            .onChange(of: book.outgoing) { _, line in
                if line != nil { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: book.pending) { _, text in if !text.isEmpty { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: story.messages) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: story.opening) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if !book.question.isEmpty {
                Label(book.question, systemImage: "questionmark.bubble")
                    .font(.callout).foregroundStyle(Color.pine).lineLimit(4)
                Text("物語は進んでいません。入力を直して送信してください。").font(.caption)
            }
            GenerationControls(book: book)
            HStack {
                historyButton
                Spacer()
                Button("あらすじ") { book.draftCursor.finishTyping(); recap = true }.disabled(book.busy)
                Spacer()
                Button { book.draftCursor.finishTyping(); book.suggest() } label: {
                    Label("候補", systemImage: "lightbulb")
                }.disabled(!book.canGenerate)
                Spacer()
                Button { book.draftCursor.finishTyping(); book.panel = .rewrite } label: {
                    Label("再生成", systemImage: "arrow.clockwise")
                }.disabled(!book.canGenerate)
            }.font(.subheadline)
            if !book.direction.trimmed.isEmpty && book.outgoing == nil {
                HStack {
                    Button { book.draftCursor.finishTyping(); book.panel = .performance } label: {
                        Label("演出　" + book.direction.trimmed, systemImage: "film")
                            .lineLimit(1).truncationMode(.tail)
                    }
                    Spacer()
                    Button { book.direction = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("演出を外す")
                }.font(.footnote).padding(.horizontal, 4)
            }
            HStack(alignment: .bottom) {
                Button { book.draftCursor.finishTyping(); book.panel = .performance } label: {
                    Image(systemName: "plus.circle").font(.title2).frame(width: 34, height: 36)
                }.accessibilityLabel("演技の書き分けと演出")
                DraftField(text: $book.draft, cursor: book.draftCursor)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .leading) {
                        if book.draft.isEmpty {
                            Text("あなたの台詞や行動").lineLimit(1).foregroundStyle(.tertiary)
                                .padding(.leading, 9).allowsHitTesting(false)
                        }
                    }
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
                Button { book.draftCursor.finishTyping(); book.play() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.largeTitle)
                }.accessibilityLabel("送信")
                    .disabled(!book.canGenerate || !book.validTurn)
            }
            DraftWarning(book: book)
        }.padding(.horizontal, 16).padding(.vertical, 10).background(.regularMaterial).disabled(book.busy)
    }
}
