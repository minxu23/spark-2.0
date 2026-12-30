import Foundation
import Observation
import SparkCore

/// A question, deep research or report run. The library owns it, so leaving the review page does not end it.
@MainActor @Observable final class ReviewRun {
    private(set) var pending = false
    var brainError = ""
    var lastBrainScope: DeepReportScope?
    var lastVersions: ResearchVersions?
    var lastDelivery: String?
    var lastNotebook: String?
    var deepSession: DeepReportSession?
    private(set) var stepStarted = Date()
    var step = "" {
        didSet { stepStarted = Date() }
    }
    var failure = ""
    let ask = ReviewAsk()
    /// Reports that are being chosen for, written, or not saved yet. The newest comes first.
    var reports = [ReportDraft]()
    var drafts: [ReportDraft] { reports.filter { $0.stage == .draft } }
    /// The last run ended while the review page was closed.
    private(set) var unseen = false
    var visible = false {
        didSet { if visible { unseen = false } }
    }
    @ObservationIgnored private(set) var work: Task<Void,Never>?

    func start(_ first: String, _ operation: @escaping @MainActor () async -> Void) {
        guard !pending else { return }
        pending = true
        step = first
        unseen = false
        work = Task {
            await operation()
            pending = false
            work = nil
            if !visible && !Task.isCancelled { unseen = true }
        }
    }

    func stop() { work?.cancel() }
}
