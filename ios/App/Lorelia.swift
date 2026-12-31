import SwiftUI

@main
struct LoreliaApp: App {
    var body: some Scene { WindowGroup { Reader() } }
}

@MainActor
final class Book: ObservableObject {
    @Published var vault = Vault()
    @Published var loaded = false
    @Published var busy = false
    @Published var stage = ""
    @Published var error = ""
    @Published var choices: [Model] = []
    @Published var model = ""
    @Published var draft = Book.seed
    @Published private(set) var story: StorySnapshot?
    private var local: LocalStory?
    var history: [StoryMessage] { story?.messages ?? [] }
    @Published var pending = ""
    @Published var metrics = ""
    @Published var welcome = false
    @Published var consent = false
    @Published var generating = false
    private var job: Task<Void, Never>?
    private let browser = Browser()
    static let seed = "私は北門の見習い番兵。門は今月いっぱい日没に閉まり、来月から常時開放される。今日は月末の日没直後。親しい行商人が「今だけ開けてくれ」と頼みに来る。私が決める直前で止めて。"

    func run(_ label: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = ""
        stage = label
        job = Task {
            defer { busy = false; generating = false; pending = ""; job = nil }
            do {
                try await work()
                stage = ""
            } catch {
                if Task.isCancelled || error is CancellationError { self.error = "中止しました。未完了の文章は保存していません。" }
                else if let storage = error as? StoryError {
                    switch storage {
                    case .Conflict: self.error = "物語が更新されました。アプリを開き直してください。"
                    case .Unsupported: self.error = "この保存形式に対応していません。アプリを更新してください。"
                    case .Limit: self.error = "この試作の往復上限に達しました。"
                    case .Empty: self.error = "空の文章は保存できません。"
                    case .Storage: self.error = "物語を読み書きできません。端末の空き容量を確認してください。"
                    }
                }
                else if let known = error as? Failure { self.error = known.localizedDescription }
                else if let network = error as? URLError { self.error = "通信に失敗しました（\(network.errorCode)）。" }
                else if error is DecodingError { self.error = "応答の形式を確認できません。" }
                else { self.error = "処理を完了できません。" }
            }
        }
    }

    func load() {
        guard !loaded else { return }
        run("端末の登録を確認中") {
            self.vault = try Vault.load()
            self.loaded = true
            if self.vault.session != nil { try await self.resumeStory() }
        }
    }

    func connect(_ account: Registration?) {
        run("ブラウザで認可を待っています") {
            let attempt = try Attempt(hostID: self.vault.host, previous: account)
            let fields = try await self.browser.authenticate(attempt)
            self.stage = "認可結果を確認中"
            let (registration, tokens) = try await Service.login(attempt, redirect: self.browser.redirect, fields: fields)
            self.vault.accounts.removeAll { $0.client == registration.client }
            self.vault.accounts.append(registration)
            try self.vault.save()
            self.vault.session = try tokens.session(registration)
            try self.vault.save()
            self.welcome = !self.vault.welcomed
            try await self.resumeStory()
        }
    }

    func resumeStory() async throws {
        guard let session = vault.session else { throw Failure("再接続してください。") }
        stage = "保存した物語を確認中"
        let file = LocalStory(subject: session.account.subject)
        let saved = try await file.load()
        local = file
        story = saved
        draft = saved.messages.isEmpty ? Self.seed : ""
        try await catalog()
    }

    func session() async throws -> Session {
        guard var active = vault.session else { throw Failure("再接続してください。") }
        if active.expiry.timeIntervalSinceNow < 60 {
            active = try await Service.renew(active)
            vault.session = active
            try vault.save()
        }
        return active
    }

    func catalog() async throws {
        stage = "モデルを取得中"
        let items = try await Service.models(session())
        choices = items
        model = items[0].slug
    }

    func disconnect() {
        run("接続を解除中") {
            let session = self.vault.session
            var disconnected = self.vault
            disconnected.session = nil
            try disconnected.save()
            self.vault = disconnected
            self.choices = []
            self.model = ""
            self.consent = false
            self.local = nil
            self.story = nil
            self.metrics = ""
            self.draft = Self.seed
            if let session {
                do { try await Service.revoke(session) }
                catch { throw Failure("端末から切断しました。失効はChatGPTの設定で確認してください。") }
            }
        }
    }

    func reset() {
        guard let local, let story else { return }
        run("保存した物語を消去中") {
            self.story = try await local.reset(story)
            self.metrics = ""
            self.draft = Self.seed
            self.consent = false
        }
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !text.isEmpty, text.count <= 2000, consent, !model.isEmpty, let local, let story else { return }
        generating = true
        run("物語を生成中") {
            let turn = try await local.prepare(story, text: text)
            try Task.checkCancellation()
            let input = turn.input().map { Entry(role: $0.role, content: $0.content) }
            let payload = Service.Payload(model: self.model, input: input)
            let (response, elapsed) = try await Service.generate(self.session(), payload: payload) { self.pending = $0 }
            try Task.checkCancellation()
            self.generating = false
            self.stage = "物語を保存中"
            self.story = try await local.finish(turn, stream: response)
            self.draft = ""
            self.metrics = String(format: "初動 %.2f秒　完了 %.2f秒", response.first ?? elapsed, elapsed) + "\n" + response.tokens
        }
    }

    func stop() { job?.cancel() }
}

struct Reader: View {
    @StateObject private var book = Book()
    @State private var selection = ""
    @State private var confirmDisconnect = false
    @State private var confirmReset = false
    @FocusState private var typing: Bool
    private let pine = Color(red: 0.07, green: 0.32, blue: 0.32)

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        HStack {
                            Label("Lorelia", systemImage: "moon.stars").font(.title.bold())
                            Spacer()
                            Text("PHASE 1").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Color.clear.frame(height: 1).id("top")
                        if !book.error.isEmpty {
                            Text(book.stage + "\n" + book.error).foregroundStyle(.red).textSelection(.enabled)
                        } else if book.busy {
                            HStack { ProgressView(); Text(book.stage).font(.callout) }
                        }
                        if !book.loaded {
                            if !book.busy { Button("やり直す") { book.load() } }
                        } else if book.vault.session == nil {
                            introduction
                        } else {
                            conversation
                        }
                    }.padding(22)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: book.pending) { _, text in if !text.isEmpty { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: book.history.count) { _, count in if count > 0 { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: book.error) { _, text in if !text.isEmpty { proxy.scrollTo("top", anchor: .top) } }
            }
            .navigationBarHidden(true)
            .tint(pine)
            .background(Color(red: 0.97, green: 0.96, blue: 0.93))
            .preferredColorScheme(.light)
        }
        .onAppear { book.load() }
        .alert("ChatGPTプランに接続しました", isPresented: $book.welcome) {
            Button("続ける") {
                book.vault.welcomed = true
                do { try book.vault.save() } catch { book.error = "初回設定を保存できません。" }
            }
        } message: { Text("生成はChatGPTの利用枠を消費します。利用状況と上限はChatGPTの設定で確認できます。") }
    }

    var introduction: some View {
        VStack(alignment: .leading, spacing: 20) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [Color(red:0.05,green:0.13,blue:0.23), pine], startPoint:.top, endPoint:.bottomTrailing)
                Image(systemName: "moon.stars.fill").font(.system(size:54)).foregroundStyle(.yellow.opacity(0.9))
                    .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.topTrailing).padding(24)
                VStack(alignment:.leading, spacing:10) {
                    Text("北門の夜").font(.largeTitle.bold())
                    Text("門を閉ざしたばかりの、月末の夕暮れ。\n聞き覚えのある声が、門の向こうから響く。").font(.callout)
                }.foregroundStyle(.white).padding(20)
            }.frame(minHeight:230).clipShape(RoundedRectangle(cornerRadius:18))
            Text("あなたは北門の見習い番兵。物語は一往復ごとにこのiPhoneに保存されます。")
            Text("接続に使うアカウント情報と認証情報は、この端末のキーチェーンに保存します。送信するまでは物語を生成しません。").font(.footnote)
            if !book.vault.accounts.isEmpty {
                Picker("接続先", selection: $selection) {
                    Text("新しいアカウント").tag("")
                    ForEach(Array(book.vault.accounts.enumerated()), id: \.element.client) { index, account in
                        Text("\(index+1) · " + account.label).tag(account.client)
                    }
                }.onAppear { selection = book.vault.accounts.last?.client ?? "" }
            }
            Button { book.connect(book.vault.accounts.first { $0.client == selection }) }
              label: { Text("Continue with ChatGPT").frame(maxWidth:.infinity).padding(.vertical,7) }
              .buttonStyle(.borderedProminent).tint(.black).disabled(book.busy)
        }
    }

    var conversation: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("ChatGPTプランを使用中").font(.caption)
                Spacer()
                Button("切断") { confirmDisconnect = true }.disabled(book.busy)
                    .confirmationDialog("接続を解除しますか？ 物語は端末に残り、同じアカウントで再開できます。", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                        Button("切断", role:.destructive) { book.disconnect() }
                    }
            }
            Link("利用状況と上限を確認 ↗", destination: URL(string:"https://chatgpt.com/settings/usage")!)
            if book.story == nil {
                Button("物語を再読み込み") { book.run("保存を確認中") { try await book.resumeStory() } }.disabled(book.busy)
            } else if book.choices.isEmpty {
                Button("モデルを再取得") { book.run("モデル取得") { try await book.catalog() } }.disabled(book.busy)
            } else {
                Picker("モデル", selection:$book.model) {
                    ForEach(book.choices, id:\.slug) { Text($0.display_name ?? $0.slug).tag($0.slug) }
                }.disabled(book.busy)
            }
            if let saved = book.story {
                HStack {
                    Text("北門の夜").font(.title2.bold())
                    Spacer()
                    if !book.history.isEmpty {
                        Label("端末に保存済み", systemImage:"checkmark.circle").font(.caption).foregroundStyle(pine)
                    }
                }
                ForEach(book.history.indices, id:\.self) { i in
                    let line = book.history[i]
                    if line.role == "user" { Text(line.content).font(.callout).padding().background(pine.opacity(0.09), in: RoundedRectangle(cornerRadius:12)) }
                    else { Text(line.content).lineSpacing(7).textSelection(.enabled) }
                }
                if !book.pending.isEmpty { Text(book.pending).lineSpacing(7) }
                if !book.metrics.isEmpty { Text(book.metrics).font(.caption.monospacedDigit()) }
                if book.history.count / 2 < Int(saved.turnLimit) {
                    TextField("あなたの台詞や行動", text:$book.draft, axis:.vertical)
                        .lineLimit(2...7).textFieldStyle(.roundedBorder).focused($typing).disabled(book.busy)
                    if !book.consent || book.history.isEmpty {
                        Toggle("保存済みの会話、今回の入力と演技指示をOpenAIに送信することに同意します。利用枠と、設定によっては追加クレジットを消費します。", isOn:$book.consent)
                            .font(.footnote).disabled(book.busy)
                    }
                    if book.generating { Button("生成を停止") { book.stop() } }
                    else {
                        Button { typing = false; book.send() } label: { Text("送信").frame(maxWidth:.infinity) }
                            .buttonStyle(.borderedProminent)
                            .disabled(book.busy || book.model.isEmpty || !book.consent || book.draft.count > 2000 || book.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    Text("試作版の上限に達しました。保存した物語は引き続き読めます。").font(.callout)
                }
                HStack {
                    Text("\(book.history.count / 2) / \(saved.turnLimit) 往復")
                    Spacer()
                    Button("やり直す") { confirmReset = true }.disabled(book.busy)
                        .confirmationDialog("この端末に保存した「北門の夜」を消去しますか？ 元に戻せません。", isPresented:$confirmReset, titleVisibility:.visible) {
                            Button("消去してやり直す", role:.destructive) { book.reset() }
                        }
                }.font(.footnote)
                Text("完了した会話をこのiPhoneに保存します。下書きは保存されません。").font(.footnote).foregroundStyle(.secondary).id("end")
            }
        }
    }
}
