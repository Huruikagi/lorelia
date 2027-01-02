#if LORELIA_DEBRIEF
import Foundation

// No story database tables, generation traces, account names or raw model output.
actor DebriefLog {
    private let file: URL
    init(account: String, root: URL) {
        file = root.appending(path: "Debriefs", directoryHint: .isDirectory).appending(path: account + ".json")
    }

    func rows() throws -> [DebriefRecord] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([DebriefRecord].self, from: Data(contentsOf: file))
    }

    func put(_ row: DebriefRecord) throws -> [DebriefRecord] {
        try Task.checkCancellation()
        guard row.findings.allSatisfy(\.safe) else { throw StoryError.InvalidRecord }
        var list = try rows()
        if let index = list.firstIndex(where: { $0.id == row.id }) {
            guard list[index].status == .skipped else { return list }
            list.remove(at: index)
        }
        list.append(row)
        list.sort { $0.date > $1.date }
        list = Array(list.prefix(200))
        var dir = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try dir.setResourceValues(flags)
        let bytes = try JSONEncoder().encode(list)
        try Task.checkCancellation()
        try bytes.write(to: file, options: [.atomic, .completeFileProtection])
        return list
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}

@MainActor final class DebriefCenter: ObservableObject {
    typealias Evaluate = @Sendable (Session, String, ReviewMaterial) async throws -> StoryStream
    @Published private(set) var mode: DebriefMode
    @Published private(set) var targets: Set<DebriefTarget>
    @Published private(set) var rows: [DebriefRecord] = []
    @Published private(set) var pending: DebriefRecord?
    @Published private(set) var running = 0
    @Published private(set) var storageFailed = false

    private let account: String
    private let defaults: UserDefaults
    private let key: String
    private let targetsKey: String
    private let log: DebriefLog
    private let evaluate: Evaluate
    private var material: ReviewMaterial?
    private var expiry: Task<Void, Never>?
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var epoch = UUID()

    init(account: String, defaults: UserDefaults, root: URL = .applicationSupportDirectory,
         evaluate: @escaping Evaluate = { session, model, material in
            let payload = Service.Payload(model: model, request: try material.request())
            return try await Service.generate(session, payload: payload) { _, _ in }.0
         }) {
        self.account = account
        self.defaults = defaults
        self.evaluate = evaluate
        log = DebriefLog(account: account, root: root)
        let key = "lorelia.debrief.mode." + account
        self.key = key
        mode = DebriefMode(rawValue: defaults.string(forKey: key) ?? "") ?? .off
        let targetsKey = "lorelia.debrief.targets." + account
        self.targetsKey = targetsKey
        targets = Set(defaults.stringArray(forKey: targetsKey)?.compactMap(DebriefTarget.init(rawValue:)) ?? [.scene])
    }

    func setMode(_ value: DebriefMode) {
        guard mode != value else { return }
        cancel()
        mode = value
        defaults.set(value.rawValue, forKey: key)
    }

    func setTarget(_ target: DebriefTarget, enabled: Bool) {
        guard targets.contains(target) != enabled else { return }
        if enabled {
            targets.insert(target)
        } else {
            cancel()
            targets.remove(target)
        }
        defaults.set(targets.map(\.rawValue).sorted(), forKey: targetsKey)
    }

    func begin(target: DebriefTarget = .scene, turn: UInt32? = nil, model: String, rewrite: Bool = false) -> GenerationReview? {
        guard mode != .off, targets.contains(target) else { return nil }
        forget()
        return GenerationReview(mode: mode, target: target, turn: turn, model: model, rewrite: rewrite, epoch: epoch)
    }

    func finish(_ review: GenerationReview, session: Session?, roll: Int = Int.random(in: 0..<100)) {
        guard mode != .off, review.epoch == epoch, targets.contains(review.row.operation),
              let data = review.take() else { return }
        let row = review.row
        if mode == .manual {
            pending = row
            material = data
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
                self?.forget()
            }
        }
        let send = mode.automatic(anomaly: row.anomaly, roll: roll)
        submit(row, data: send ? data : nil, session: send ? session : nil)
    }

    func runManual(session: Session?) {
        guard mode == .manual, let row = pending, let data = material else { return }
        forget()
        submit(row, data: data, session: session)
    }

    private func forget() {
        expiry?.cancel()
        expiry = nil
        pending = nil
        material = nil
    }

    func cancel() {
        epoch = UUID()
        forget()
        for task in jobs.values { task.cancel() }
        jobs.removeAll()
        running = 0
    }

    // This path never calls Book.run, renews a login, changes the main stream,
    // or waits for another review before accepting the next turn.
    private func submit(_ record: DebriefRecord, data: ReviewMaterial?, session: Session?) {
        let token = UUID()
        let current = epoch
        if data != nil { running += 1 }
        jobs[token] = Task(priority: .utility) { [weak self] in
            guard let self, current == self.epoch else { return }
            defer {
                self.jobs[token] = nil
                if data != nil && current == self.epoch { self.running -= 1 }
            }
            var row = record
            if let data {
                do {
                    try Task.checkCancellation()
                    guard let session, LocalStory(subject: session.account.subject).accountKey == self.account,
                          session.expiry > Date() else { throw StoryError.Conflict }
                    let stream = try await self.evaluate(session, record.model, data)
                    row.reviewUsage = stream.usage
                    guard stream.completed else { throw StoryError.Empty }
                    do {
                        row.findings = try Finding.parse(stream.text)
                        row.status = row.findings.isEmpty ? .clean : .findings
                    } catch { row.status = .invalid }
                } catch { row.status = error is CancellationError ? .cancelled : .failed }
            }
            guard current == self.epoch, !Task.isCancelled else { return }
            do {
                let list = try await self.log.put(row)
                if current == self.epoch { self.rows = list; self.storageFailed = false }
            } catch { if current == self.epoch { self.storageFailed = true } }
        }
    }

    func refresh() async {
        let current = epoch
        do {
            let list = try await log.rows()
            if current == epoch { rows = list; storageFailed = false }
        } catch { storageFailed = true }
    }

    func clear() async {
        cancel()
        do { try await log.clear(); rows = []; storageFailed = false }
        catch { storageFailed = true }
    }
}
#endif
