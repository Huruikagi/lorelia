import SwiftUI

extension Color {
    static let pine = Color(red: 0.06, green: 0.32, blue: 0.31)
    static let paper = Color(red: 0.975, green: 0.966, blue: 0.94)
}

struct Reader: View {
    @StateObject private var book = Book()
    @State private var selection = ""
    @State private var disconnect = false
    @State private var reset = false
    @State private var showWorld = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if !book.error.isEmpty {
                Text(book.error).font(.footnote).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 8)
            }
            if book.loaded, let story = book.story, let opening = story.opening {
                reading(story, opening)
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
                            prose(book.pending)
                        } else {
                            WorldStudio(book: book)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20).padding(.bottom, 28)
                        .disabled(book.busy)
                }
                .scrollDismissesKeyboard(.interactively)
                .id(book.proposal != nil ? "review" : book.story?.world != nil ? "editor" : "idea")
            }
            if book.busy {
                HStack {
                    ProgressView()
                    Text(book.stage).font(.callout)
                    Spacer()
                    if book.generating { Button("中止") { book.stop() } }
                }.padding().background(.regularMaterial)
            }
        }
        .background(Color.paper.ignoresSafeArea())
        .preferredColorScheme(.light)
        .tint(.pine)
        .onAppear { book.load() }
        .alert("ChatGPTプランに接続しました", isPresented: $book.welcome) {
            Button("続ける") {
                book.vault.welcomed = true
                do { try book.vault.save() } catch { book.error = "初回設定を保存できません。" }
            }
        } message: {
            Text("生成はChatGPTの利用枠を消費します。利用状況と上限はChatGPTの設定で確認できます。")
        }
        .sheet(isPresented: $showWorld) {
            if let world = book.story?.world {
                NavigationStack {
                    ScrollView { WorldSummary(world: world).padding(22) }
                        .background(Color.paper).navigationTitle("開始時の設定")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("閉じる") { showWorld = false } }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Label("Lorelia", systemImage: "moon.stars").font(.title2.bold())
            Spacer()
            if book.vault.session != nil {
                if book.story?.opening != nil {
                    Button { showWorld = true } label: {
                        Image(systemName: "book.closed").frame(width: 40, height: 44)
                    }.accessibilityLabel("開始時の設定")
                }
                Menu {
                    Link("利用状況と上限を確認", destination: URL(string:"https://chatgpt.com/settings/usage")!)
                    if book.consent { Button("送信の同意を取り消す") { book.consent = false } }
                    if book.story?.world != nil {
                        Button("新しい世界を作る", systemImage: "plus", role: .destructive) { reset = true }
                    }
                    Button("切断", systemImage: "rectangle.portrait.and.arrow.right") { disconnect = true }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
                }
                .accessibilityLabel("物語と接続の設定")
                .disabled(book.busy)
                .confirmationDialog("この世界の設定と物語を消去しますか？ 元に戻せません。",
                                    isPresented: $reset, titleVisibility: .visible) {
                    Button("消去して新しく作る", role: .destructive) { book.reset() }
                }
                .confirmationDialog("保存済みの世界は端末に残り、同じアカウントで再開できます。未保存の編集は失われます。",
                                    isPresented: $disconnect, titleVisibility: .visible) {
                    Button("切断", role: .destructive) { book.disconnect() }
                }
            } else {
                Text("PHASE 2").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }.padding(.leading, 20).padding(.trailing, 16).frame(minHeight: 62)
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
            .buttonStyle(.borderedProminent).tint(.black)
        Text("認証情報はこのiPhoneのキーチェーンに、設定と物語は端末内に保存します。生成にはChatGPTプランの利用枠を使います。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func prose(_ text: String) -> some View {
        Text(text).lineSpacing(8).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func reading(_ story: StorySnapshot, _ opening: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(story.world?.title ?? "").font(.title.bold())
                    prose(opening)
                    ForEach(story.messages.indices, id: \.self) { i in
                        let line = story.messages[i]
                        if line.role == "user" {
                            Text(line.content).font(.callout).padding(14)
                                .background(Color.pine.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        } else { prose(line.content) }
                    }
                    if !book.pending.isEmpty { prose(book.pending) }
                    if !book.metrics.isEmpty { Text(book.metrics).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    HStack {
                        Label("端末に保存済み", systemImage: "checkmark.circle")
                        Spacer()
                        Text("\(story.messages.count / 2) / \(story.turnLimit) 往復")
                    }.font(.footnote).foregroundStyle(Color.pine).id("end")
                }.padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear { if !story.messages.isEmpty { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: book.pending) { _, text in if !text.isEmpty { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: story.revision) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
        }
        if story.messages.count / 2 < Int(story.turnLimit) {
            VStack(spacing: 8) {
                GenerationControls(book: book)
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
        } else {
            Text("試作版の上限に達しました。この物語は引き続き読めます。").font(.callout).padding()
        }
    }
}

struct GenerationControls: View {
    @ObservedObject var book: Book

    var body: some View {
        HStack {
            if book.choices.isEmpty {
                Button("モデルを再取得") { book.run("モデル取得") { try await book.catalog() } }
            } else {
                Picker("モデル", selection: $book.model) {
                    ForEach(book.choices, id: \.slug) { Text($0.display_name ?? $0.slug).tag($0.slug) }
                }.labelsHidden()
            }
            Spacer()
            Text("ChatGPTプラン").foregroundStyle(.secondary)
        }.font(.caption)
        if !book.consent {
            Toggle("生成時に入力、舞台設定、会話履歴と演技指示をOpenAIに送ります。利用枠と、設定によっては追加クレジットを消費することに同意します。", isOn: $book.consent)
                .font(.footnote)
        }
    }
}
