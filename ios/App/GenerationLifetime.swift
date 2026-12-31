import BackgroundTasks
import UIKit

enum GenerationKind: String, Codable {
    case world, revision, page, suggestions, opening, turn, rewrite
}

// One lease covers the entire user action, including a possible lookup and
// the final write. A scheduler callback only attaches time to existing work.
// It must never start a second network request.
@MainActor
final class GenerationLifetime {
    private let title: String
    private var subtitle = "準備中"
    private var units: Int64 = 0
    private var shortTask: UIBackgroundTaskIdentifier = .invalid
    private var continued: BGTask?
    private var identifier: String?
    private var interrupt: (() -> Void)?
    private(set) var expired = false
    private(set) var finished = false
    private(set) var wasBackgrounded = false
    private(set) var limited = false

    init(title: String, interrupt: @escaping () -> Void) {
        self.title = title
        self.interrupt = interrupt
    }

    func start() {
        guard !finished, shortTask == .invalid, identifier == nil else { return }
        // Protect setup and the interval before iOS hands off the longer task.
        shortTask = UIApplication.shared.beginBackgroundTask(withName: "Lorelia.Generation") { [weak self] in
            guard let self, self.shortTask != .invalid else { return }
            self.expire()
        }
        if #available(iOS 26.0, *), UIApplication.shared.applicationState == .active {
            requestContinuation()
        }
        limited = identifier == nil
    }

    @available(iOS 26.0, *)
    private func requestContinuation() {
        guard let bundle = Bundle.main.bundleIdentifier else { return }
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
                job.expirationHandler = { [weak self] in
                    Task { @MainActor in self?.expire() }
                }
                self.endShortTask()
                self.refresh()
            }
        }) else { return }

        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
        request.strategy = .fail
        identifier = id
        do { try scheduler.submit(request) }
        catch { identifier = nil }
    }

    func enterBackground() {
        guard !finished else { return }
        wasBackgrounded = true
        if shortTask == .invalid && identifier == nil { expire() }
    }

    // Stages reflect receipt of data, completion of the stream and commit.
    // No estimate of the final number of pages or tokens is available.
    func report(_ text: String, step: Int64) {
        guard !finished, text != subtitle || step > units else { return }
        subtitle = text
        units = max(units, step)
        refresh()
    }

    private func refresh() {
        if #available(iOS 26.0, *), let job = continued as? BGContinuedProcessingTask {
            job.progress.totalUnitCount = 3
            job.progress.completedUnitCount = units
            job.updateTitle(title, subtitle: subtitle)
        }
    }

    func expire() {
        guard !finished else { return }
        expired = true
        interrupt?()
        finish(success: false)
    }

    private func endShortTask() {
        if shortTask != .invalid {
            let handle = shortTask
            shortTask = .invalid
            UIApplication.shared.endBackgroundTask(handle)
        }
    }

    func finish(success: Bool) {
        guard !finished else { return }
        finished = true
        interrupt = nil
        if let task = continued {
            task.expirationHandler = nil
            if success {
                units = 3
                subtitle = "完了"
                refresh()
            }
            task.setTaskCompleted(success: success)
            continued = nil
        } else if let identifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        endShortTask()
    }
}
