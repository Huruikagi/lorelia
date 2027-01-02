import SwiftUI

struct BranchPoint {
    let revision: String
    let turn: UInt32
    let title: String
    let date: String
    let reply: String

    var nextInput: String { "ターン\(UInt64(turn) + 1)" }

    static func load(local: LocalStory, story: StorySnapshot, turn: UInt32) async throws -> Self {
        let scene = try await local.history(story, through: turn).first
        guard let scene, scene.turn == turn else { throw StoryError.Conflict }
        let world = try await local.archive(story, turn: turn).after
        return Self(revision: story.revision, turn: turn, title: world.title,
                    date: world.timeline.at.isEmpty ? "" : world.timeline.date(world.timeline.at),
                    reply: scene.reply)
    }
}

struct BranchView: View {
    @ObservedObject var book: Book
    let local: LocalStory
    let story: StorySnapshot
    let turn: UInt32
    @State private var point: BranchPoint?
    @State private var name = ""
    @State private var failed = false
    @State private var attempted = false
    @State private var confirmDiscard = false
    @State private var expanded = false
    @FocusState private var naming: Bool

    private var valid: Bool {
        name.trimmed.unicodeScalars.count <= 40 && name.trimmed.rangeOfCharacter(from: .controlCharacters) == nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let point {
                    Text(point.title).font(.title2.bold())
                    VStack(alignment: .leading, spacing: 12) {
                        Label("\(turnLabel(turn))の応答まで引き継ぐ", systemImage: "bookmark")
                            .font(.headline).foregroundStyle(Color.pine)
                        if !point.date.isEmpty {
                            Text(point.date).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Text(point.reply).lineSpacing(4).lineLimit(expanded ? nil : 4).truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if point.reply.count > 55 || point.reply.components(separatedBy: .newlines).count > 4 {
                            Button(expanded ? "折りたたむ" : "応答の全文を読む") { expanded.toggle() }.font(.footnote)
                        }
                        Divider()
                        Label("\(point.nextInput)の入力から再開", systemImage: "arrow.triangle.branch")
                            .font(.headline).foregroundStyle(Color.pine)
                    }
                    .padding(16).background(Color.surface, in: RoundedRectangle(cornerRadius: 18))
                    VStack(alignment: .leading, spacing: 8) {
                        Text("分岐名（任意）").font(.headline)
                        TextField("分岐名", text: $name, prompt: Text("例　門を開けなかった夜").foregroundColor(.secondary))
                            .textFieldStyle(.plain).focused($naming).submitLabel(.done)
                            .padding(12).background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(naming ? Color.pine : Color.secondary.opacity(0.3)))
                        if valid {
                            Text("世界一覧の目印です。物語の設定には加わりません。")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text("分岐名は1行、40字以内で入力してください。").font(.footnote).foregroundStyle(Color.warningText)
                        }
                    }
                    Text("選んだ応答直後の設定と作中日時で、別の世界を作ります。その後の編集や展開は引き継ぎません。元の世界と手動セーブはそのまま残ります。")
                        .font(.subheadline).lineSpacing(4).foregroundStyle(.secondary)
                    if book.hasDraft {
                        Text("元の世界に未送信の下書きがあります。").font(.footnote).foregroundStyle(Color.warningText)
                    }
                } else if failed {
                    Text("分岐する場面を読み込めませんでした。履歴から開き直してください。").foregroundStyle(Color.warningText)
                } else { ProgressView() }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.paper)
        .navigationTitle("別の世界を作る").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if let point {
                VStack(spacing: 8) {
                    if attempted && !book.error.isEmpty {
                        Text(book.error).font(.footnote).foregroundStyle(Color.warningText)
                    }
                    Button {
                        naming = false
                        if book.hasDraft { confirmDiscard = true }
                        else { create(point) }
                    } label: {
                        HStack {
                            if book.busy { ProgressView().tint(Color.onAccent) }
                            Text(book.busy ? "世界を作成中" : "分岐して続きを遊ぶ").bold()
                        }.frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent)
                    .disabled(!valid || book.busy || point.revision != book.story?.revision)
                    .confirmationDialog("未送信の下書きと今回の演出を破棄して、分岐先を開きますか？",
                                        isPresented: $confirmDiscard, titleVisibility: .visible) {
                        Button("破棄して分岐", role: .destructive) { create(point) }
                        Button("キャンセル", role: .cancel) {}
                    }
                }.padding().background(.regularMaterial)
            }
        }
        .disabled(book.busy)
        .navigationBarBackButtonHidden(book.busy)
        .interactiveDismissDisabled(book.busy)
        .task(id: story.revision) {
            point = nil
            failed = false
            do {
                let preview = try await BranchPoint.load(local: local, story: story, turn: turn)
                try Task.checkCancellation()
                point = preview
            } catch { failed = !Task.isCancelled }
        }
    }

    private func create(_ point: BranchPoint) {
        guard valid, !book.busy, book.story?.revision == point.revision else { return }
        attempted = true
        book.changeLibrary(.branch(point.turn, name.trimmed))
    }
}
