import SwiftUI

struct Reader: View {
    @StateObject private var book = Book()
    @State private var selection = ""
    @State private var disconnect = false
    @State private var reset = false
    @State private var leaving = false
    @State private var leaveForLibrary = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if !book.error.isEmpty {
                Text(book.error).font(.footnote).foregroundStyle(Color.warningText)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 8)
            }
            if book.reading, let story = book.story, let opening = story.opening {
                StoryPage(book: book, story: story, opening: opening).id(story.worldId)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !book.loaded {
                            if !book.busy { Button("やり直す") { book.load() } }
                        } else if book.vault.session == nil {
                            introduction
                        } else if book.story == nil {
                            Button("物語を再読み込み") { book.run("保存を確認中") { try await book.resumeStory() } }
                        } else if !book.pending.isEmpty {
                            Text(book.editor.title).font(.title.bold())
                            book.pendingDialogue
                        } else {
                            WorldStudio(book: book)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20).padding(.bottom, 28)
                        .disabled(book.busy)
                }
                .scrollDismissesKeyboard(.interactively)
                .id(book.proposal != nil ? "review" : book.creating ? "idea" : "editor")
            }
            if book.busy { GenerationProgress(book: book) }
        }
        .background(Color.paper.ignoresSafeArea())
        .readingAppearance()
        .modifier(WorldNotificationRoute(book: book))
        .onAppear { book.load() }
        .alert("ChatGPTプランに接続しました", isPresented: $book.welcome) {
            Button("続ける") {
                book.vault.welcomed = true
                do { try book.vault.save() } catch { book.error = "初回設定を保存できません。" }
            }
        } message: {
            Text("生成はChatGPTの利用枠を消費します。利用状況と上限はChatGPTの設定で確認できます。")
        }
        .sheet(item: $book.panel) { panel in StoryPanel(book: book, panel: panel) }
        .confirmationDialog("未保存の編集や下書きを破棄しますか？", isPresented: $leaving, titleVisibility: .visible) {
            Button("破棄して移動", role: .destructive) { leave() }
        }
        .environment(\.portraitSource, PortraitSource(local: book.local, drafts: book.draftPhotos))
    }

    private func leave() {
        if leaveForLibrary {
            book.editor = book.story?.world ?? .blank
            book.request = ""
            book.draft = ""
            book.direction = ""
            book.proposal = nil
            book.panel = .library
        } else { book.closeStudio() }
    }

    private func navigate(toLibrary: Bool) {
        leaveForLibrary = toLibrary
        if book.unsaved || book.proposal != nil || !book.request.trimmed.isEmpty ||
           (toLibrary && book.hasDraft) || (book.creating && !book.idea.trimmed.isEmpty) {
            leaving = true
        } else { leave() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if book.screen != .current {
                Button { navigate(toLibrary: false) } label: {
                    Label(book.screen == .settings ? "本編へ" : "世界一覧", systemImage: "chevron.left")
                }.disabled(book.busy)
            } else if book.story?.world != nil {
                Button { navigate(toLibrary: true) } label: {
                    Label("世界一覧", systemImage: "books.vertical")
                }.disabled(book.busy)
            } else {
                Label("Lorelia", systemImage: "moon.stars").font(.title2.bold())
            }
            Spacer()
            if book.vault.session != nil {
                if book.reading {
                    Button { book.draftCursor.finishTyping(); book.panel = .inventory } label: {
                        Image(systemName: "bag").frame(width: 40, height: 44)
                    }.accessibilityLabel("持ち物と装備").disabled(book.busy)
                    Button { book.screen = .settings } label: {
                        Image(systemName: "book").frame(width: 40, height: 44)
                    }.accessibilityLabel("舞台設定").disabled(book.busy)
                    Button { book.panel = .saves } label: {
                        Image(systemName: "bookmark").frame(width: 40, height: 44)
                    }.accessibilityLabel("セーブとロード").disabled(book.busy)
                }
                options
            } else {
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                Button { book.panel = .display } label: {
                    Image(systemName: "textformat.size").frame(width: 44, height: 44)
                }.accessibilityLabel("表示設定").disabled(book.busy)
            }
        }.padding(.leading, 20).padding(.trailing, 12).frame(minHeight: 58)
    }

    private var options: some View {
        Menu {
            Button("表示設定", systemImage: "textformat.size") { book.panel = .display }
            if book.local != nil {
                Button("本編の分量と語り口", systemImage: "text.alignleft") { book.panel = .narration }
                Button("構想ターン", systemImage: "moon.stars") { book.panel = .dreaming }
                Button("直近の生成状況", systemImage: "chart.bar") { book.panel = .diagnostics }
                #if LORELIA_DEBRIEF
                Button("開発者設定", systemImage: "wrench.and.screwdriver") { book.panel = .debrief }
                #endif
            }
            Button("演技の設定", systemImage: "theatermasks") { book.panel = .preferences }
            if !book.choices.isEmpty {
                Menu("モデル", systemImage: "cpu") {
                    Picker("モデル", selection: Binding(get: { book.model }, set: { book.selectModel($0) })) {
                        ForEach(book.choices, id: \.slug) { Text($0.display_name ?? $0.slug).tag($0.slug) }
                    }.pickerStyle(.inline)
                }
            }
            Link("ChatGPTプランの利用状況と上限", destination: URL(string:"https://chatgpt.com/settings/usage")!)
            if book.consent { Button("送信の同意を取り消す") { book.consent = false } }
            Button("切断", systemImage: "rectangle.portrait.and.arrow.right") { disconnect = true }
            if !book.creating && book.screen == .current {
                Section {
                    Button("この世界を削除", systemImage: "trash", role: .destructive) { reset = true }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
        }
        .accessibilityLabel("物語と接続の設定")
        .disabled(book.busy)
        .confirmationDialog("「\(book.story?.world?.title ?? "")」の設定・物語・手動セーブをすべて削除しますか？ 元に戻せません。",
                            isPresented: $reset, titleVisibility: .visible) {
            Button("この世界を削除", role: .destructive) { book.changeLibrary(.deleteWorld) }
        }
        .confirmationDialog("保存済みの世界は端末に残り、同じアカウントで再開できます。未保存の編集は失われます。",
                            isPresented: $disconnect, titleVisibility: .visible) {
            Button("切断", role: .destructive) { book.disconnect() }
        }
    }

    @ViewBuilder private var introduction: some View {
        NightSky()
        Text("あなたの一言から、\n物語が始まる。").font(.largeTitle.bold())
        Text("舞台を決めて、登場人物のひとりを演じましょう。ほかの人物と情景はAIが描きます。").lineSpacing(4)
        if !book.vault.accounts.isEmpty {
            Picker("接続先", selection: $selection) {
                Text("新しいアカウント").tag("")
                ForEach(Array(book.vault.accounts.enumerated()), id: \.element.client) { index, account in
                    Text("\(index+1) · " + account.label).tag(account.client)
                }
            }.onAppear { selection = book.vault.accounts.last?.client ?? "" }
        }
        Button { book.connect(book.vault.accounts.first { $0.client == selection }) }
        label: { Text("Continue with ChatGPT").frame(maxWidth: .infinity).padding(.vertical, 8) }
            .buttonStyle(.borderedProminent).tint(Color.primary).foregroundStyle(Color.paper)
        Text("認証情報はこのiPhoneのキーチェーンに、設定と物語は端末内に保存します。生成にはChatGPTプランの利用枠を使います。")
            .font(.footnote).foregroundStyle(.secondary)
    }
}

struct GenerationControls: View {
    @ObservedObject var book: Book

    var body: some View {
        HStack {
            if book.choices.isEmpty {
                Button("モデルを再取得") { book.run("モデル取得") { try await book.catalog() } }
            }
            Spacer()
            Text("ChatGPTプラン").foregroundStyle(.secondary)
        }.font(.caption)
        if !book.consent {
            Toggle("生成時に入力、設定、会話の原文・要約、物語の非公開記録、演技指示、演出リクエストをOpenAIに送ります。本編で検索や判定、出来事の確認が必要な場合や、構想ターンの実行時には追加で生成します。利用枠と、設定によっては追加クレジットを消費することに同意します。", isOn: $book.consent)
                .font(.footnote)
        }
    }
}
