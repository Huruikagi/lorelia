import BackgroundTasks
import UIKit

enum GenerationKind: String, Codable {
    case world, revision, expansion, page, suggestions, opening, turn, rewrite, interlude
}

// One lease covers the entire user action, including a possible lookup and
// the final write. A scheduler callback only attaches time to existing work.
// It must never start a second network request.
@MainActor
final class GenerationLifetime {
    private let title: String
    private var subtitle = "準備中"
    private(set) var units: Int64 = 0
    private(set) var trace: GenerationTrace
    private let onUpdate: ((GenerationTrace) -> Void)?
    private var shortTask: UIBackgroundTaskIdentifier = .invalid
    private var continued: BGTask?
    private var identifier: String?
    private var interrupt: (() -> Void)?
    private(set) var expired = false
    private(set) var finished = false
    private(set) var wasBackgrounded = false
    private(set) var limited = false

    init(title: String, detail: Detail? = nil, onUpdate: ((GenerationTrace) -> Void)? = nil,
         interrupt: @escaping () -> Void) {
        trace = GenerationTrace(operation: title, estimate: detail?.estimate, started: Date())
        self.onUpdate = onUpdate
        self.title = title
        self.interrupt = interrupt
    }

    func start() {
        guard !finished, shortTask == .invalid, identifier == nil else { return }
        // Protect setup and the interval before iOS hands off the longer task.
        shortTask = UIApplication.shared.beginBackgroundTask(withName: "Lorelia.Generation") { [weak self] in
            guard let self, self.shortTask != .invalid else { return }
            self.expire(reason: "短時間の実行枠が期限切れ")
        }
        if #available(iOS 26.0, *), UIApplication.shared.applicationState == .active {
            requestContinuation()
        }
        limited = identifier == nil
        onUpdate?(trace)
    }

    @available(iOS 26.0, *)
    private func requestContinuation() {
        guard let bundle = Bundle.main.bundleIdentifier else { return }
        trace.continuation = "登録できず"
        let id = bundle + ".generation." + UUID().uuidString
        let scheduler = BGTaskScheduler.shared
        guard scheduler.register(forTaskWithIdentifier: id, using: .main, launchHandler: { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, !self.finished, self.identifier == task.identifier,
                      let job = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.continued = job
                self.trace.continuation = "開始済み"
                job.expirationHandler = { [weak self] in
                    Task { @MainActor in self?.expire(reason: "継続処理が期限切れ") }
                }
                self.endShortTask()
                self.refresh()
            }
        }) else { return }

        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
        request.strategy = .fail
        identifier = id
        trace.continuation = "開始待ち"
        do { try scheduler.submit(request) }
        catch {
            identifier = nil
            trace.continuation = "要求失敗（\((error as NSError).code)）"
        }
    }

    func enterBackground() {
        guard !finished else { return }
        wasBackgrounded = true
        if trace.background == nil { trace.background = Date() }
        onUpdate?(trace)
        if shortTask == .invalid && identifier == nil { expire(reason: "バックグラウンド実行枠なし") }
    }

    // Stages reflect receipt of data, completion of the stream and commit.
    // No estimate of the final number of pages or tokens is available.
    func report(_ text: String, step: Int64, pages: Int? = nil) {
        guard !finished, text != subtitle || step > units else { return }
        subtitle = text
        trace.stage = text
        if let pages { trace.pages = pages }
        if step > units { trace.lastProgress = Date() }
        units = max(units, min(step, 999))
        refresh()
    }

    private func refresh() {
        if #available(iOS 26.0, *), let job = continued as? BGContinuedProcessingTask {
            if job.progress.totalUnitCount != 1000 { job.progress.totalUnitCount = 1000 }
            if job.progress.completedUnitCount < units {
                job.progress.completedUnitCount = units
                trace.progressUpdates += 1
            }
            job.updateTitle(title, subtitle: subtitle)
        }
        onUpdate?(trace)
    }

    func expire(reason: String = "実行期限切れ") {
        guard !finished else { return }
        expired = true
        interrupt?()
        finish(success: false, result: reason)
    }

    private func endShortTask() {
        if shortTask != .invalid {
            let handle = shortTask
            shortTask = .invalid
            UIApplication.shared.endBackgroundTask(handle)
        }
    }

    func finish(success: Bool, result: String? = nil) {
        guard !finished else { return }
        finished = true
        interrupt = nil
        trace.ended = Date()
        trace.result = result ?? (success ? "完了" : "中止")
        if success {
            units = 1000
            subtitle = "完了"
        }
        continued?.expirationHandler = nil
        refresh()
        if let task = continued {
            task.setTaskCompleted(success: success)
            continued = nil
        } else if let identifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        endShortTask()
    }
}
