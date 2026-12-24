import BackgroundTasks
import SparkMobile
import UIKit

/// Lets summaries go on for a while after Spark was left. The system shows their progress and may end them at any time;
/// what was done until then is kept, and the rest goes on when Spark is opened again.
@MainActor enum LongWork {
    private static let name = (Bundle.main.bundleIdentifier ?? "") + ".episodes.work"
    private static var isRegistered = false
    private static var isAsked = false

    /// Called while Spark is still on the screen, as the system demands.
    static func follow(_ episodes: Episodes) {
        UIApplication.shared.isIdleTimerDisabled = episodes.isWorking
        guard #available(iOS 26.0, *), episodes.isWorking, !isAsked, UIApplication.shared.applicationState == .active else { return }
        if !isRegistered {
            isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { task in
                guard let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
                MainActor.assumeIsolated { run(task, episodes) }
            }
        }
        guard isRegistered else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: name, title: episodes.running?.title ?? "整理", subtitle: episodes.running?.words ?? "")
        request.strategy = .fail
        isAsked = (try? BGTaskScheduler.shared.submit(request)) != nil
    }

    @available(iOS 26.0, *) private static func run(_ task: BGContinuedProcessingTask, _ episodes: Episodes) {
        task.progress.totalUnitCount = 1000
        // A task that shows no progress is ended early. Nobody knows how long a model takes, so it slows down towards the end.
        let clock = Task {
            while !Task.isCancelled {
                let done = task.progress.completedUnitCount
                task.progress.completedUnitCount = done + max(1, (990 - done) / 100)
                if let job = episodes.running { task.updateTitle(job.title, subtitle: job.words) }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        task.expirationHandler = { 
            Task { @MainActor in
                episodes.pause()
                await episodes.paused()
                // Somebody may have gone on already, but not in the time that the system gave.
                end()
            }
        }
        Task {
            await episodes.finished()
            end()
        }
        func end() {
            guard !clock.isCancelled else { return }
            clock.cancel()
            task.progress.completedUnitCount = 1000
            task.setTaskCompleted(success: episodes.open.isEmpty)
            isAsked = false
        }
    }
}
