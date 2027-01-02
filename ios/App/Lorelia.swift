import SwiftUI

@main
struct LoreliaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene { WindowGroup { Reader() } }
}

@MainActor
final class Book: ObservableObject {
    @Published var vault = Vault()
    @Published var loaded = false
    @Published var busy = false
    @Published var stage = ""
    @Published var error = ""
    @Published private(set) var choices: [Model] = []
    @Published private(set) var model = ""
    @Published var idea = ""
    @Published var draftPhotos: [String: Data] = [:]
    @Published var editor = World.blank {
        didSet {
            guard !draftPhotos.isEmpty else { return }
            let keep = Set(editor.pages.compactMap(\.photo))
            if draftPhotos.keys.contains(where: { !keep.contains($0) }) {
                draftPhotos = draftPhotos.filter { keep.contains($0.key) }
            }
        }
    }
    @Published var request = ""
    @Published var proposal: World?
    @Published var pageProposal: WikiPage?
    let draftCursor = DraftCursor()
    @Published var draft = ""
    @Published var direction = ""
    @Published var rewriteDirection = ""
    var hasDraft: Bool { !draft.trimmed.isEmpty || !direction.trimmed.isEmpty }
    var advance: TimeCommand? {
        guard draft.contains("【") else { return nil }
        return timeCommand(at: story?.world?.timeline.at ?? "", text: draft)
    }
    var validTurn: Bool {
        PerformanceCue.valid(draft) && direction.count <= 500 && (advance.map { $0.target != nil || $0.condition != nil } ?? true)
    }
    @Published private(set) var outgoing: String?
    @Published var eraMode: EraMode = .automatic
    var canGenerate: Bool { !busy && consent && !model.isEmpty }
    @Published var screen: Screen = .current
    @Published var panel: Panel?
    @Published var detail: Detail = .rich
    @Published var suggestions: [String] = []
    @Published var question = ""
    @Published var buildingWorld = false
    @Published var pageCount = 0
    @Published var worldUnits: Int64 = 0
    @Published var limitedTime = false
    private(set) var lifetime: GenerationLifetime?
    @Published var rewriting = false
    var acting: Acting {
        switch vault.actingPreference {
        case "player": return .playerOnly
        case "gestures": return .gestures
        default: return .natural
        }
    }
    var mismatch: Mismatch {
        switch vault.mismatchPreference {
        case "adjust": return .adjust
        case "ask": return .ask
        default: return .describe
        }
    }
    enum Screen { case current, newWorld, settings }
    enum Panel: String, Identifiable {
        case dreaming
        case inventory
        case library, saves, preferences, narration, display, suggestions, diagnostics, performance, rewrite, advance
        #if LORELIA_DEBRIEF
        case debrief
        #endif
        var id: String { rawValue }
    }
    var creating: Bool { story?.world == nil || screen == .newWorld }
    var reading: Bool { screen == .current && story?.opening != nil }
    var unsaved: Bool { !creating && editor != story?.world }
    @Published private(set) var story: StorySnapshot?
    let dreams = Dreaming()
    #if LORELIA_DEBRIEF
    private(set) var debrief: DebriefCenter?
    var local: LocalStory? {
        didSet {
            dreams.bind(local, defaults: defaults)
            debrief?.cancel()
            debrief = local.map { DebriefCenter(account: $0.accountKey, defaults: defaults) }
        }
    }
    #else
    var local: LocalStory? {
        didSet { dreams.bind(local, defaults: defaults) }
    }
    #endif
    @Published var pending = ""
    var pendingCast = SceneCast()
    var pendingDialogue: Dialogue {
        Dialogue(text: AttributedString(pending), cast: pendingCast, streaming: true)
    }
    @Published var transcript = TranscriptLinks()
    @Published var metrics = ""
    @Published var welcome = false
    @Published var consent = false {
        didSet {
            if !consent { dreams.cancel() }
            #if LORELIA_DEBRIEF
            if !consent { debrief?.cancel() }
            #endif
        }
    }
    @Published var generating = false
    private var job: Task<Void, Never>?
    private let browser = Browser()
    private let defaults: UserDefaults
    private var modelKey: String? { local.map { "model." + $0.accountKey } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var narrationKey: String? { local.map { "narration." + $0.accountKey } }

    var narration: Narration {
        guard let key = narrationKey, let saved = defaults.dictionary(forKey: key) else {
            return Narration(length: .brisk, style: "")
        }
        let length: SceneLength
        switch saved["length"] as? String {
        case "immersive": length = .immersive
        case "balanced": length = .balanced
        default: length = .brisk
        }
        return Narration(length: length, style: saved["style"] as? String ?? "")
    }

    func saveNarration(_ preference: Narration) throws {
        guard let key = narrationKey, preference.style.count <= Narration.styleLimit else {
            throw Failure("語り口を保存できませんでした。")
        }
        let length: String
        switch preference.length {
        case .brisk: length = "brisk"
        case .balanced: length = "balanced"
        case .immersive: length = "immersive"
        }
        let style = preference.style.trimmed
        if style.isEmpty && preference.length == .brisk {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(["length": length, "style": style], forKey: key)
        }
    }

    private var traceKey: String? { local.map { "generation." + $0.accountKey } }
    var lastTrace: GenerationTrace? {
        guard let key = traceKey, let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(GenerationTrace.self, from: data)
    }

    // Only ordinary turns move the draft to a transient row. It remains the
    // retry input until both messages have been committed by the local store.
    func beginInput(_ kind: GenerationKind) {
        guard kind == .turn, outgoing == nil else { return }
        outgoing = draft
        draft = ""
    }

    func endInput(committed: Bool) {
        if let outgoing {
            if committed {
                rewriteDirection = direction
                direction = ""
            } else { draft = outgoing }
        }
        outgoing = nil
        pending = ""
        pendingCast = SceneCast()
    }

    private func clearInputs() {
        dreams.cancel()
        eraMode = .automatic
        idea = ""
        request = ""
        draft = ""
        direction = ""
        rewriteDirection = ""
        proposal = nil
        editor = .blank
        metrics = ""
        suggestions = []
        question = ""
        screen = .current
        panel = nil
    }

    func run(_ label: String, generation: GenerationKind? = nil,
             _ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = ""
        stage = label
        pageCount = 0
        worldUnits = 0
        generating = generation != nil
        buildingWorld = generation == .world
        let lease = generation.map { kind in
            beginInput(kind)
            let key = traceKey
            return GenerationLifetime(title: label, detail: kind == .world ? detail : nil, onUpdate: { [defaults] trace in
                if let key, let data = try? JSONEncoder().encode(trace) { defaults.set(data, forKey: key) }
            }) { [weak self] in self?.stop() }
        }
        lifetime = lease
        job = Task {
            var success = false
            var failure = "処理失敗"
            defer {
                lease?.finish(success: success, result: success ? "完了" : failure)
                lifetime = nil
                limitedTime = false
                pageCount = 0
                worldUnits = 0
                busy = false
                generating = false
                buildingWorld = false
                rewriting = false
                job = nil
            }
            do {
                try Task.checkCancellation()
                lease?.start()
                limitedTime = lease?.limited ?? false
                if let generation, let story, let local {
                    let text: String
                    switch generation {
                    case .world: text = idea
                    case .revision, .expansion: text = request
                    case .turn: text = outgoing ?? draft
                    case .rewrite, .suggestions, .interlude: text = draft
                    case .opening, .page: text = ""
                    }
                    try await local.remember(InterruptedGeneration(revision: story.revision, kind: generation,
                                                                 text: text, detail: detail, eraMode: eraMode,
                                                                 direction: direction, rewriteDirection: rewriteDirection))
                }
                try Task.checkCancellation()
                try await work()
                success = true
                stage = ""
            } catch {
                if Task.isCancelled || error is CancellationError { failure = "中止" }
                else if let network = error as? URLError { failure = "通信エラー（\(network.errorCode)）" }
                else if let known = error as? Failure { failure = known.localizedDescription }
                else if error is StoryError { failure = "記録・保存エラー" }
                if lease?.expired == true {
                    self.error = "バックグラウンドでの生成が中断されました。画面を開いたまま、もう一度お試しください。"
                }
                else if Task.isCancelled || error is CancellationError { self.error = "中止しました。未完了の文章は保存していません。" }
                else if lease?.wasBackgrounded == true, let network = error as? URLError {
                    self.error = "アプリ切り替え後に通信が中断されました（\(network.errorCode)）。入力を確認してもう一度お試しください。"
                }
                else if let storage = error as? StoryError {
                    switch storage {
                    case .TimelineMismatch: self.error = "作中の時間と出来事が一致しなかったため、保存していません。もう一度生成してください。"
                    case .InvalidRecord: self.error = "場面の記録を読み取れませんでした。本文と設定は保存していません。もう一度生成してください。"
                    case .InvalidPayment: self.error = "残高や通貨、支払いの内容が合わなかったため、場面を保存しませんでした。もう一度生成してください。"
                    case .InvalidAttribute: self.error = "数値や状態の変更を確認できなかったため、場面を保存しませんでした。もう一度生成してください。"
                    case .InvalidInventory: self.error = "持ち物や装備の変更を確認できなかったため、場面を保存しませんでした。もう一度生成してください。"
                    case .InvalidSuggestions: self.error = "候補を読み取れませんでした。下書きはそのままです。"
                    case .WrongStage: self.error = "この操作は今の場面では使えません。"
                    case .InvalidWorld: self.error = "設定を読み取れません。題名、舞台、あなたの役、最初の状況と各ページの入力を確認してください。"
                    case .Conflict: self.error = "物語が更新されました。アプリを開き直してください。"
                    case .Unsupported: self.error = "この保存形式に対応していません。アプリを更新してください。"
                    case .Empty: self.error = "空の文章は保存できません。"
                    case .Storage: self.error = "物語を読み書きできません。端末の空き容量を確認してください。"
                    }
                }
                else if let known = error as? Failure { self.error = known.localizedDescription }
                else if let network = error as? URLError { self.error = "通信に失敗しました（\(network.errorCode)）。" }
                else if error is DecodingError { self.error = "応答の形式を確認できません。" }
                else { self.error = "処理を完了できません。" }
            }
            if generation != nil {
                endInput(committed: false)
                await local?.forget()
            }
        }
    }

    func display(_ state: StorySnapshot) {
        clearInputs()
        updateStory(state)
    }

    func updateStory(_ state: StorySnapshot, preserveEditor: Bool = false) {
        if state.revision != story?.revision { dreams.cancel() }
        if transcript.revision != state.revision { transcript = TranscriptLinks() }
        story = state
        guard !preserveEditor else { return }
        draftPhotos = [:]
        editor = state.world ?? .blank
    }

    func changeLibrary(_ action: LibraryAction) {
        guard let local, let story else { return }
        dreams.cancel()
        panel = nil
        run("保存データを更新中") {
            let next = try await local.apply(action, to: story)
            switch action {
            case .save, .deleteSave:
                self.updateStory(next, preserveEditor: true)
            default:
                self.display(next)
            }
        }
    }

    func beginNewWorld() {
        clearInputs()
        error = ""
        screen = .newWorld
    }

    func closeStudio() {
        let returning = screen
        screen = .current
        editor = story?.world ?? .blank
        request = ""
        proposal = nil
        idea = ""
        error = ""
        if returning == .newWorld { panel = .library }
    }

    func stop() { job?.cancel() }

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
        display(saved)
        if let input = await file.interrupted(saved) {
            switch input.kind {
            case .world:
                if saved.world != nil { screen = .newWorld }
                idea = input.text
                detail = input.detail
                eraMode = input.eraMode
            case .turn, .rewrite, .suggestions, .interlude:
                draft = input.text
                direction = input.direction ?? ""
                rewriteDirection = input.rewriteDirection ?? ""
            case .revision, .expansion:
                if reading { screen = .settings }
                request = input.text
            case .page, .opening: break
            }
            error = "前回の生成は中断されました。最後に保存した内容を確認し、もう一度お試しください。"
        }
        try await catalog()
    }

    private var renewal: Task<Session, Error>?
    func session() async throws -> Session {
        guard let active = vault.session else { throw Failure("再接続してください。") }
        guard active.expiry.timeIntervalSinceNow < 60 else { return active }
        if let renewal { return try await renewal.value }
        let work = Task { @MainActor in
            let renewed = try await Service.renew(active)
            guard self.vault.session?.access == active.access else { throw CancellationError() }
            self.vault.session = renewed
            try self.vault.save()
            return renewed
        }
        renewal = work
        defer { renewal = nil }
        return try await work.value
    }

    func catalog() async throws {
        stage = "モデルを取得中"
        let items = try await Service.models(session())
        applyCatalog(items)
    }

    func applyCatalog(_ items: [Model]) {
        choices = items
        // A temporary fallback must not replace the user's explicit choice.
        if let key = modelKey, let saved = defaults.string(forKey: key),
           items.contains(where: { $0.slug == saved }) {
            model = saved
        } else {
            model = items.first?.slug ?? ""
        }
    }

    func selectModel(_ slug: String) {
        guard let key = modelKey, choices.contains(where: { $0.slug == slug }) else { return }
        defaults.set(slug, forKey: key)
        model = slug
    }

    func disconnect() {
        dreams.cancel()
        run("接続を解除中") {
            let session = self.vault.session
            var disconnected = self.vault
            disconnected.session = nil
            try disconnected.save()
            self.vault = disconnected
            self.applyCatalog([])
            self.local = nil
            self.story = nil
            self.transcript = TranscriptLinks()
            self.clearInputs()
            self.consent = false
            if let session {
                do { try await Service.revoke(session) }
                catch { throw Failure("端末から切断しました。失効はChatGPTの設定で確認してください。") }
            }
        }
    }

}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension World {
    static let blank = World(title: "", setting: "", player: "", pages: [], situation: "", notes: "", timeline: .blank, mobs: [])
    var complete: Bool { validWorld(world: self) }
    var people: [WikiPage] { pages.filter { $0.category == "人物" } }
    func page(_ id: String) -> WikiPage? { pages.first { $0.id == id } }
    var role: String { page(player)?.title ?? "未選択" }

    mutating func replacePage(_ page: WikiPage) {
        if let index = pages.firstIndex(where: { $0.id == page.id }) {
            pages[index] = page
        } else { pages.append(page) }
        self = bindWiki(world: self)
    }

    func referring(to id: String) -> [WikiPage] {
        pages.filter { page in
            page.sections.contains { section in section.links.contains { $0.target == id } }
        }
    }
}
