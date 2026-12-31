import CryptoKit
import Foundation

// Serialize SQLite work off the UI thread. Keep account identifiers out of the DB.
actor LocalStory {
    private var store: StoryStore?
    private let file: URL

    init(subject: String, root: URL = .applicationSupportDirectory) {
        let key = SHA256.hash(data: Data(subject.utf8)).map { String(format: "%02x", $0) }.joined()
        file = root.appending(path: "Stories", directoryHint: .isDirectory)
            .appending(path: key + ".sqlite3")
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

    func load() throws -> StorySnapshot {
        try database().snapshot()
    }

    func save(_ state: StorySnapshot, world: World) throws -> StorySnapshot {
        try Task.checkCancellation()
        return try database().saveWorld(revision: state.revision, world: world)
    }

    func prepare(_ state: StorySnapshot, text: String? = nil) throws -> PendingTurn {
        let db = try database()
        if let text { return try db.prepare(revision: state.revision, prompt: text) }
        return try db.prepareOpening(revision: state.revision)
    }

    func finish(_ turn: PendingTurn, stream: StoryStream) throws -> StorySnapshot {
        try Task.checkCancellation()
        guard stream.completed else { throw Failure("生成が完了しなかったため、保存しませんでした。") }
        return try database().commit(pending: turn, reply: stream.text)
    }

    func reset(_ state: StorySnapshot) throws -> StorySnapshot {
        try database().reset(revision: state.revision)
    }
}
