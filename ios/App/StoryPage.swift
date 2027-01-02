import SwiftUI

struct StoryPage: View {
    @ObservedObject var book: Book
    let story: StorySnapshot
    let opening: String
    @State private var archive: (record: SceneRecord, turn: UInt32)?
    private struct TrailStart: Identifiable {
        let id = UUID()
        let path: [JournalRoute]
    }
    @State private var trail: TrailStart?
    @State private var readings: [UInt32: [Interlude]] = [:]
    @State private var readingRevision = ""
    @State private var editingMob: MobPortrait?
    @AppStorage(DisplayKey.terms) private var terms = true
    private var links: TranscriptLinks { book.transcript }
    @AppStorage(DisplayKey.portraits) private var portraits = true
    private var diceDisplay: DiceDisplay { book.vault.diceDisplay ?? .hidden }
    private var linkRevision: String { story.revision + (terms ? "-terms" : "") + (portraits ? "-faces" : "") + diceDisplay.rawValue }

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

    private func openTrail(_ path: [JournalRoute] = []) {
        book.draftCursor.finishTyping()
        trail = TrailStart(path: path)
    }

    private func sceneLinks(_ turn: Int) -> some View {
        HStack(spacing: 16) {
            Button {
                guard let local = book.local else { return }
                book.run("設定集を読み込み中") {
                    archive = (try await local.archive(story, turn: UInt32(turn)), UInt32(turn))
                }
            } label: {
                Label("この場面の記録", systemImage: "book.closed")
            }.disabled(book.busy)
            Button("軌跡に残す", systemImage: "pin") { openTrail([.record(UInt32(turn))]) }
                .disabled(book.busy || book.local == nil)
        }
    }

    private var rewriteButton: some View {
        Button("再生成", systemImage: "arrow.clockwise") {
            book.draftCursor.finishTyping()
            book.panel = .rewrite
        }.disabled(!book.canGenerate)
    }

    @ViewBuilder private func sceneActions(_ turn: Int) -> some View {
        if links.revision == story.revision, let roll = links.rolls[UInt32(turn)] {
            DiceView(roll: roll, display: diceDisplay)
        }
        Group {
            if turn == Int(story.turnCount) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        sceneLinks(turn)
                        Spacer(minLength: 16)
                        rewriteButton
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        sceneLinks(turn)
                        rewriteButton
                    }
                }
            } else {
                sceneLinks(turn)
            }
        }.font(.caption)
        if readingRevision == story.revision, let items = readings[UInt32(turn)] {
            InterludeLinks(book: book, revision: story.revision, items: items)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            transcript
            composer
        }
        .task(id: story.revision) {
            guard let local = book.local,
                  let items = try? await local.interludes(story.revision, first: UInt32(skipped), through: story.turnCount),
                  !Task.isCancelled else { return }
            readings = Dictionary(grouping: items, by: \.turn)
            readingRevision = story.revision
        }
        .task(id: linkRevision) {
            guard terms || portraits || diceDisplay != .hidden, let local = book.local else { book.transcript = TranscriptLinks(); return }
            if let result = try? await local.termLinks(story, terms: terms), !Task.isCancelled,
               book.story?.revision == story.revision {
                book.transcript = result
            }
        }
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
        .sheet(item: $trail) { start in
            if let local = book.local { JournalView(book: book, local: local, path: start.path) }
        }
        .sheet(isPresented: Binding(get: { archive != nil }, set: { if !$0 { archive = nil } })) {
            if let archive { WikiBrowser(book: book, record: archive.record, recordTurn: archive.turn) }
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
                            sceneActions(0)
                        }.id(-1)
                    } else {
                        Button("以前の場面を軌跡で読み返す") { openTrail() }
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
                                sceneActions(skipped + (i+1)/2)
                            }.id(i)
                        }
                    }
                    if let outgoing = book.outgoing {
                        Dialogue(text: AttributedString(outgoing),
                                 cast: story.world.map { SceneCast($0) } ?? SceneCast(), player: true)
                    }
                    if !book.pending.isEmpty {
                        if book.rewriting { Label("再生成中", systemImage: "arrow.clockwise").font(.caption) }
                        book.pendingDialogue
                    }
                    if book.outgoing != nil || book.rewriting {
                        Label("応答の完了後に保存します", systemImage: "hourglass")
                            .font(.footnote).foregroundStyle(.secondary).id("end")
                    } else {
                        if !book.metrics.isEmpty {
                            DisclosureGroup("生成の記録") { Text(book.metrics).monospacedDigit() }.font(.caption)
                        }
                        if let clock = story.world?.timeline, !clock.at.isEmpty {
                            CurrentSituation(clock: clock) { openTrail([.calendar]) }
                                .disabled(book.busy || book.local == nil)
                        }
                        HStack {
                            Label("オートセーブ済み", systemImage: "checkmark.circle")
                            Spacer()
                            DreamIndicator(dreams: book.dreams)
                            Text(turnLabel(story.turnCount))
                        }.font(.footnote).foregroundStyle(Color.pine).id("end")
                    }
                }.scrollTargetLayout().padding(20)
            }
            .modifier(SceneLinks(book: book, story: story, enabled: terms && links.revision == story.revision))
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
        VStack(spacing: 4) {
            if !book.question.isEmpty {
                Label(book.question, systemImage: "questionmark.bubble")
                    .font(.callout).foregroundStyle(Color.pine).lineLimit(4)
                Text("物語は進んでいません。入力を直して送信してください。").font(.caption)
            }
            if !book.consent || book.choices.isEmpty {
                GenerationControls(book: book)
            }
            HStack {
                Button { openTrail() } label: {
                    Label("軌跡", systemImage: "signpost.right").frame(minHeight: 44).contentShape(Rectangle())
                }.disabled(book.local == nil)
                Spacer()
                Button { book.draftCursor.finishTyping(); book.panel = .performance } label: {
                    Label("演技", systemImage: "theatermasks").frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityHint("台詞や心の声を書き分け、今回の演出を指定します")
                Spacer()
                Button { book.draftCursor.finishTyping(); book.panel = .advance } label: {
                    Label("時間", systemImage: "clock").frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("時間を進める")
                    .disabled(story.world?.timeline.at.isEmpty != false)
                Spacer()
                Button { book.draftCursor.finishTyping(); book.suggest() } label: {
                    Label("候補", systemImage: "lightbulb").frame(minHeight: 44).contentShape(Rectangle())
                }.disabled(!book.canGenerate)
            }.font(.subheadline)
            if let command = book.advance, let clock = story.world?.timeline {
                Button {
                    book.draftCursor.finishTyping()
                    book.panel = .advance
                } label: {
                    AdvancePreview(clock: clock, command: command)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.font(.caption).accessibilityHint("時間指定を編集します")
            }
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
        }.padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 10).background(.regularMaterial).disabled(book.busy)
    }
}
