import CryptoKit
import Foundation

// Store only retry inputs while a request is outstanding, never credentials,
// partial model output, or a request to automatically resume generation.
struct InterruptedGeneration: Codable {
    let revision: String
    let kind: GenerationKind
    let text: String
    let direction: String?
    let rewriteDirection: String?
    let scale: String
    private let era: String?

    init(revision: String, kind: GenerationKind, text: String, detail: Detail, eraMode: EraMode = .automatic,
         direction: String = "", rewriteDirection: String = "") {
        self.revision = revision
        self.kind = kind
        self.text = text
        let playing = kind == .turn || kind == .rewrite || kind == .suggestions || kind == .interlude
        self.direction = playing ? direction : nil
        self.rewriteDirection = playing ? rewriteDirection : nil
        era = eraMode == .named ? "named" : eraMode == .plain ? "plain" : nil
        scale = detail == .deep ? "deep" : detail == .quick ? "quick" : "rich"
    }

    var eraMode: EraMode { era == "named" ? .named : era == "plain" ? .plain : .automatic }
    var detail: Detail { scale == "deep" ? .deep : scale == "quick" ? .quick : .rich }
}

// Serialize SQLite work off the UI thread. Keep account identifiers out of the DB.
actor LocalStory {
    private var store: StoryStore?
    private let file: URL
    nonisolated let accountKey: String

    init(subject: String, root: URL = .applicationSupportDirectory) {
        accountKey = SHA256.hash(data: Data(subject.utf8)).map { String(format: "%02x", $0) }.joined()
        file = root.appending(path: "Stories", directoryHint: .isDirectory)
            .appending(path: accountKey + ".sqlite3")
    }

    private func database() throws -> StoryStore {
        if let store { return store }
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var directory = folder
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try directory.setResourceValues(options)
        let opened = try StoryStore.open(path: file.path)
        store = opened
        return opened
    }

    private var retryFile: URL { file.appendingPathExtension("pending") }

    func remember(_ draft: InterruptedGeneration) throws {
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(draft)
        try data.write(to: retryFile, options: [.atomic, .completeFileProtection])
    }

    func forget() { try? FileManager.default.removeItem(at: retryFile) }

    func interrupted(_ story: StorySnapshot) -> InterruptedGeneration? {
        defer { forget() }
        guard let data = try? Data(contentsOf: retryFile),
              let draft = try? JSONDecoder().decode(InterruptedGeneration.self, from: data),
              draft.revision == story.revision else { return nil }
        return draft
    }

    func load() throws -> StorySnapshot {
        try database().snapshot()
    }

    func history(_ state: StorySnapshot, through: UInt32, query: String = "") throws -> [HistoryScene] {
        try Task.checkCancellation()
        return try database().history(revision: state.revision, through: through, query: query)
    }

    func moments(_ state: StorySnapshot, player: String, person: String, through: UInt32) throws -> [SharedMoment] {
        try Task.checkCancellation()
        return try database().sharedMoments(revision: state.revision, player: player, person: person, through: through)
    }

    func bonds(_ state: StorySnapshot, player: String, through: UInt32) throws -> [PublicBond] {
        try Task.checkCancellation()
        return try database().publicBonds(revision: state.revision, player: player, through: through)
    }

    func calendar(revision: String, year: Int, month: Int) throws -> StoryMonth {
        try Task.checkCancellation()
        return try database().calendarMonth(revision: revision, year: UInt32(year), month: UInt32(month))
    }

    func interludes(_ revision: String, first: UInt32, through: UInt32, person: String? = nil) throws -> [Interlude] {
        try Task.checkCancellation()
        return try database().interludes(revision: revision, first: first, through: through, person: person)
    }

    func reading(_ revision: String, _ item: Interlude) throws -> String? {
        try database().interludeText(revision: revision, turn: item.turn, person: item.person)
    }

    func planReading(_ revision: String, _ item: Interlude) throws -> Generation {
        try Task.checkCancellation()
        return try database().planInterlude(revision: revision, turn: item.turn, person: item.person)
    }

    func finishReading(_ revision: String, _ item: Interlude, stream: StoryStream) throws -> String {
        try Task.checkCancellation()
        guard stream.completed else { throw Failure("幕間の生成が完了しなかったため、保存しませんでした。") }
        return try database().saveInterlude(revision: revision, turn: item.turn, person: item.person, response: stream.text)
    }

    func journal(_ state: StorySnapshot) throws -> StoryJournal {
        try database().journal(revision: state.revision)
    }

    func pinChoices(_ state: StorySnapshot, turn: UInt32) throws -> [ScenePin] {
        try database().pinChoices(revision: state.revision, turn: turn)
    }

    func saveJournal(_ state: StorySnapshot, journal: StoryJournal) throws -> StorySnapshot {
        try Task.checkCancellation()
        return try database().saveJournal(revision: state.revision, journal: journal)
    }

    func dream(_ state: StorySnapshot, mode: DreamMode) throws -> DreamPlan? {
        try Task.checkCancellation()
        return try database().planDream(revision: state.revision, mode: mode)
    }

    func finishDream(_ plan: DreamPlan, stream: StoryStream) throws {
        try Task.checkCancellation()
        guard stream.completed else { throw StoryError.InvalidRecord }
        try database().finishDream(plan: plan, response: stream.text)
    }

    func prepareTables(_ turn: PendingTurn) throws {
        try Task.checkCancellation()
        try database().prepareTables(pending: turn)
    }

    func lookup(_ turn: PendingTurn, response: String) throws -> LookupResult {
        try Task.checkCancellation()
        return try database().lookupResult(pending: turn, response: response)
    }

    func archive(_ state: StorySnapshot, turn: UInt32) throws -> SceneRecord {
        try database().recordAt(revision: state.revision, turn: turn)
    }

    func inventory(_ state: StorySnapshot, through: UInt32? = nil) throws -> Inventory {
        try Task.checkCancellation()
        return try database().inventory(revision: state.revision, through: through)
    }

    func itemMemories(_ state: StorySnapshot, id: String, through: UInt32) throws -> [ItemMemory] {
        try Task.checkCancellation()
        return try database().itemMemories(revision: state.revision, id: id, through: through)
    }

    func correct(_ state: StorySnapshot, item: Belonging) throws -> StorySnapshot {
        try Task.checkCancellation()
        return try database().correctItem(revision: state.revision, item: item)
    }

    func walletHistory(_ state: StorySnapshot, wallet: String, through: UInt32) throws -> [WalletEntry] {
        try Task.checkCancellation()
        return try database().walletHistory(revision: state.revision, wallet: wallet, through: through)
    }

    func schedules(_ state: StorySnapshot, through: UInt32) throws -> ScheduleSnapshot {
        try Task.checkCancellation()
        return try database().schedules(revision: state.revision, through: through)
    }

    func attributes(_ state: StorySnapshot, through: UInt32) throws -> [PublicAttribute] {
        try Task.checkCancellation()
        return try database().publicAttributes(revision: state.revision, through: through)
    }

    func photo(_ id: String) throws -> Data? {
        try Task.checkCancellation()
        return try database().portraitImage(id: id)
    }

    func save(_ state: StorySnapshot, world: World, photos: [String: Data] = [:]) throws -> StorySnapshot {
        try Task.checkCancellation()
        return try database().saveWorldWithPhotos(revision: state.revision, world: world, photos: photos)
    }

    func list(savesFor id: String?) throws -> [LibraryItem] {
        let db = try database()
        if let id { return try db.checkpoints(book: id) }
        return try db.books()
    }

    func apply(_ action: LibraryAction, to state: StorySnapshot) throws -> StorySnapshot {
        try Task.checkCancellation()
        let db = try database()
        let revision = state.revision
        switch action {
        case .create(let world): return try db.newBook(revision: revision, world: world)
        case .select(let id, let copy): return try db.selectBook(revision: revision, id: id, duplicate: copy)
        case .branch(let turn, let name): return try db.branchBook(revision: revision, through: turn, name: name)
        case .save(let name): return try db.checkpoint(revision: revision, name: name)
        case .load(let id): return try db.restore(revision: revision, id: id)
        case .deleteSave(let id): return try db.removeCheckpoint(revision: revision, id: id)
        case .deleteWorld: return try db.reset(revision: revision)
        }
    }

    func suggestions(_ state: StorySnapshot) throws -> Generation {
        try database().suggest(revision: state.revision)
    }

    func prepare(_ state: StorySnapshot, text: String? = nil, rewrite: Bool = false) throws -> PendingTurn {
        let db = try database()
        if rewrite { return try db.rewrite(revision: state.revision) }
        if let text { return try db.prepare(revision: state.revision, prompt: text) }
        return try db.prepareOpening(revision: state.revision)
    }

    func finish(_ turn: PendingTurn, stream: StoryStream) throws -> StorySnapshot {
        try Task.checkCancellation()
        guard stream.completed else { throw Failure("生成が完了しなかったため、保存しませんでした。") }
        return try database().commitScene(pending: turn, response: stream.text)
    }
}

enum LibraryAction: Sendable {
    case create(World)
    case select(String, copy: Bool)
    case branch(UInt32, String)
    case save(String)
    case load(String)
    case deleteSave(String)
    case deleteWorld
}
