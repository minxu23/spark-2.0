import SwiftUI
import SparkCore

/// The library owns the run. This view only presents its current state.
struct BrainResearchEntry: View {
    let workspace: Workspace
    let jobs: LibraryJobs
    /// The sheet is built from this value, so it always sees the chosen revision.
    private struct Choice: Identifiable { let id = UUID(); let revision: ResearchRevision? }
    @State private var choosing: Choice?
    @State private var history = false
    @State private var reading = false
    @State private var live = false
    @State private var revision: ResearchRevision?

    private var review: ReviewRun { jobs.review }
    private var sameLibrary: Bool { workspace.isLocal && workspace.jobs === jobs }
    private var canRead: Bool {
        guard sameLibrary, let scope = review.lastBrainScope else { return false }
        return (try? scope.validate(workspace, jobs: jobs)) != nil
    }
    private var ongoing: DeepReportSession? {
        guard sameLibrary, let session = review.deepSession,
              (try? session.scope.validate(workspace, jobs: jobs)) != nil else { return nil }
        return session
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            PageHeading(text: "研究主题") {
                PageLink("研究档案与校准") { history = true }
            }
            HStack {
                Button(review.deepSession == nil ? "新建研究主题" : "核对并继续") { choosing = Choice(revision: nil) }
                    .disabled(review.pending)
                if let stream = ongoing?.pipeline?.stream, stream.readable {
                    Button(stream.draft == nil ? "查看研究进展" : "先读初稿") { live = true }
                        .accessibilityIdentifier("research.readWhileReviewing")
                }
                if review.lastDelivery != nil, canRead {
                    Button("阅读最近报告与底稿") { reading = true }
                }
            }
            if review.pending, review.deepSession != nil, review.step.hasPrefix("深度报告") {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(review.step).lineLimit(2)
                    Text(review.stepStarted, style: .timer).monospacedDigit().fixedSize()
                    Button("暂停") { review.stop() }
                }
            } else if !review.brainError.isEmpty {
                Text(review.brainError).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .onChange(of: workspace.brainReview, initial: true) {
            if sameLibrary, workspace.brainReview != nil { history = true }
        }
        .sheet(isPresented: $history, onDismiss: {
            workspace.brainReview = nil
            workspace.brainSource = nil
            if revision != nil, sameLibrary { choosing = Choice(revision: revision) }
            revision = nil
        }) {
            if sameLibrary { ResearchHistory(workspace: workspace, jobs: jobs) { revision = $0 } }
        }
        .sheet(item: $choosing) { choice in
            if sameLibrary {
                DeepReportSheet(workspace: workspace, jobs: jobs, question: jobs.question,
                                revision: choice.revision, start: start)
            }
        }
        .sheet(isPresented: $live) {
            if let stream = ongoing?.pipeline?.stream, stream.readable {
                ResearchInProgress(stream: stream, step: review.step)
            } else {
                ClosableNotice("当前研究已结束或范围已变化，请查看最近报告或重新核对选材。")
            }
        }
        .sheet(isPresented: $reading) {
            if canRead, let report = review.lastDelivery {
                ResearchReading(report: report, notebook: review.lastNotebook, versions: review.lastVersions) {
                    guard canRead, let scope = review.lastBrainScope else { return }
                    let draft = ReportDraft(.picked, picked: scope.materials.map(\.id))
                    draft.title = ResearchPages(report: report, notebook: nil).title
                    draft.used = scope.materials.map { ($0.id, $0.title) }
                    draft.text = report
                    draft.stage = .draft
                    workspace.makeReport(draft)
                }
            } else {
                ClosableNotice("请重新核对资料库和资料权限。")
            }
        }
    }

    private func start(_ scope: DeepReportScope, _ limit: Int) {
        guard sameLibrary, !review.pending else { return }
        let session = review.deepSession.flatMap { $0.scope == scope ? $0 : nil } ?? DeepReportSession(scope)
        review.deepSession = session
        review.brainError = ""
        review.start("深度报告 · 整理原文") {
            do {
                _ = try await session.generate(workspace: workspace, jobs: jobs, limit: limit) {
                    review.step = "深度报告 · " + $0
                }
                try scope.validate(workspace, jobs: jobs)
                review.deepSession = nil
                if review.visible, sameLibrary, !live, !history { reading = true }
            } catch {
                review.brainError = Task.isCancelled ? "深度报告已暂停，核对研究范围后可继续。" : error.localizedDescription
            }
        }
    }
}

/// A sheet that has only a sentence needs a way out.
struct ClosableNotice: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    init(_ text: String) { self.text = text }

    var body: some View {
        VStack(alignment: .trailing, spacing: 16) {
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(20).frame(width: 380)
    }
}
