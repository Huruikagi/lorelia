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
    @Published var idea = ""
    @Published var editor = World.blank
    @Published var request = ""
    @Published var proposal: World?
    @Published var draft = ""
    var canGenerate: Bool { !busy && consent && !model.isEmpty }
    var unsaved: Bool { story?.world != nil && editor != story?.world }
    @Published private(set) var story: StorySnapshot?
    private var local: LocalStory?
    @Published var pending = ""
    @Published var metrics = ""
    @Published var welcome = false
    @Published var consent = false
    @Published var generating = false
    private var job: Task<Void, Never>?
    private let browser = Browser()
    private func clearInputs() {
        idea = ""
        request = ""
        draft = ""
        proposal = nil
        editor = .blank
        metrics = ""
        consent = false
    }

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
                    case .WrongStage: self.error = "この操作は今の場面では使えません。"
                    case .InvalidWorld: self.error = "設定を読み取れません。5項目をすべて入力し、題名は60字以内、ほかは各2,000字以内にしてください。"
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
        editor = saved.world ?? .blank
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
            self.local = nil
            self.story = nil
            self.clearInputs()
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
            self.clearInputs()
        }
    }

    private func generate(_ request: Generation, showText: Bool) async throws -> StoryStream {
        try Task.checkCancellation()
        let payload = Service.Payload(model: model, request: request)
        let active = try await session()
        try Task.checkCancellation()
        let (response, elapsed) = try await Service.generate(active, payload: payload) {
            if showText { self.pending = $0 }
        }
        try Task.checkCancellation()
        generating = false
        metrics = String(format: "初動 %.2f秒　完了 %.2f秒", response.first ?? elapsed, elapsed) + "\n" + response.tokens
        return response
    }

    func plan() {
        guard canGenerate, let local, let story, story.opening == nil, proposal == nil else { return }
        let revising = story.world != nil
        let text = (revising ? request : idea).trimmed
        guard !text.isEmpty, text.count <= 2000 else { return }
        generating = true
        run(revising ? "修正案を考えています" : "世界を作っています") {
            let plan = try planWorld(idea: text, current: revising ? self.editor : nil)
            let result = try await self.generate(plan, showText: false)
            let world: World
            do { world = try parseWorld(text: result.text) }
            catch { throw Failure("AIの応答から設定を読み取れませんでした。入力はそのままです。もう一度試してください。") }
            if revising {
                self.proposal = world
            } else {
                self.story = try await local.save(story, world: world)
                self.editor = world
            }
        }
    }

    func saveSettings() {
        guard let story, let local, story.opening == nil else { return }
        let world = proposal ?? editor
        run("設定を保存中") {
            self.story = try await local.save(story, world: world)
            self.editor = world
            if self.proposal != nil { self.request = "" }
            self.proposal = nil
        }
    }

    func play() {
        guard canGenerate, let local, let story, story.world != nil, proposal == nil else { return }
        let opening = story.opening == nil
        let text = draft.trimmed
        guard opening || (!text.isEmpty && text.count <= 2000) else { return }
        generating = true
        run(opening ? "最初の場面を描いています" : "物語を生成中") {
            var state = story
            if opening && self.unsaved {
                state = try await local.save(story, world: self.editor)
                self.story = state
            }
            let turn = try await local.prepare(state, text: opening ? nil : text)
            let response = try await self.generate(turn.request(), showText: true)
            self.stage = "物語を保存中"
            self.story = try await local.finish(turn, stream: response)
            self.draft = ""
            self.idea = ""
            self.request = ""
        }
    }

    func stop() { job?.cancel() }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension World {
    static let blank = World(title: "", setting: "", player: "", cast: "", situation: "")
    var complete: Bool {
        title.unicodeScalars.count <= 60 && [title, setting, player, cast, situation].allSatisfy {
            !$0.trimmed.isEmpty && $0.unicodeScalars.count <= 2000
        }
    }
}
