import SwiftUI

struct StoryPage: View {
    @ObservedObject var book: Book
    let story: StorySnapshot
    let opening: String
    @FocusState private var typing: Bool
    @State private var confirmRewrite = false
    @State private var archive: SceneRecord?
    @State private var history = false
    private var skipped: Int { Int(story.turnCount) - story.messages.count / 2 }

    private var historyButton: some View {
        Button { typing = false; history = true } label: {
            Label("履歴", systemImage: "clock.arrow.circlepath")
        }.disabled(book.busy)
    }

    private func settings(_ turn: Int) -> some View {
        Button {
            guard let local = book.local else { return }
            book.run("設定集を読み込み中") {
                archive = try await local.archive(story, turn: UInt32(turn))
            }
        } label: {
            Label("この場面の記録", systemImage: "book.closed").font(.caption)
        }.disabled(book.busy)
    }

    private func prose(_ text: String) -> some View {
        Text(text).lineSpacing(8).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(spacing: 0) {
            transcript
            composer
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
                            prose(opening)
                            settings(0)
                        }
                    } else {
                        Button("以前の場面を履歴で読み返す") { history = true }
                            .disabled(book.busy).font(.callout)
                        Divider()
                    }
                    ForEach(story.messages.indices, id: \.self) { i in
                        let line = story.messages[i]
                        if line.role == "user" {
                            Text(line.content).font(.callout).padding(14)
                                .background(Color.pine.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                prose(line.content)
                                settings(skipped + (i+1)/2)
                            }
                        }
                    }
                    if !book.pending.isEmpty {
                        if book.rewriting { Label("再生成中", systemImage: "arrow.clockwise").font(.caption) }
                        prose(book.pending)
                    }
                    if !book.metrics.isEmpty {
                        DisclosureGroup("生成の記録") { Text(book.metrics).monospacedDigit() }.font(.caption)
                    }
                    if let at = story.world?.timeline.at, !at.isEmpty {
                        Label(at, systemImage: "clock").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("オートセーブ済み", systemImage: "checkmark.circle")
                        Spacer()
                        Text(turnLabel(story.turnCount))
                    }.font(.footnote).foregroundStyle(Color.pine).id("end")
                }.padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear { if !story.messages.isEmpty { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: book.pending) { _, text in if !text.isEmpty { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: story.revision) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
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
                Button { typing = false; book.suggest() } label: {
                    Label("候補を見る", systemImage: "lightbulb")
                }.disabled(!book.canGenerate)
                Spacer()
                Button { confirmRewrite = true } label: {
                    Label("再生成", systemImage: "arrow.clockwise")
                }.disabled(!book.canGenerate).confirmationDialog("直前の応答を生成し直しますか？ 成功すると元の本文と自動更新した設定が置き換わります。", isPresented: $confirmRewrite, titleVisibility: .visible) {
                    Button("再生成する") { typing = false; book.play(rewrite: true) }
                }
            }.font(.subheadline)
            HStack(alignment: .bottom) {
                TextField("あなたの台詞や行動", text: $book.draft, axis: .vertical)
                    .lineLimit(1...5).focused($typing).textFieldStyle(.roundedBorder)
                Button { typing = false; book.play() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.largeTitle)
                }.accessibilityLabel("送信")
                    .disabled(!book.canGenerate || book.draft.trimmed.isEmpty || book.draft.count > 2000)
            }
            if book.draft.count > 2000 { Text("2,000字以内で入力してください。").font(.caption).foregroundStyle(.red) }
        }.padding(.horizontal, 16).padding(.vertical, 10).background(.regularMaterial).disabled(book.busy)
    }
}
