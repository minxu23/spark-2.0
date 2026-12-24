import SwiftUI

struct RemoteJobBatch: Sendable {
    typealias Job = ServiceConnection.Job
    static let limit = 100
    static let actions: [Job.Action] = [.pause, .resume, .cancel, .retry]

    static func isSelectable(_ job: Job, info: ServiceConnection.Info) -> Bool {
        job.revision != nil && actions.contains { job.allows($0, info: info, batch: true) }
    }

    struct Item: Sendable {
        let id: String
        let revision: Int
    }

    let action: Job.Action
    let items: [Item]

    init?(action: Job.Action, jobs: [Job], info: ServiceConnection.Info) {
        guard info.canManageJobBatch,
              action != .status, (1...Self.limit).contains(jobs.count),
              Set(jobs.map(\.id)).count == jobs.count else { return nil }
        var items: [Item] = []
        for job in jobs {
            guard let revision = job.revision, job.allows(action, info: info, batch: true)
            else { return nil }
            items.append(Item(id: job.id, revision: revision))
        }
        self.action = action
        self.items = items
    }
}

extension ServiceConnection.Job.Action {
    var requiresConfirmation: Bool { self == .cancel || self == .retry }
}

extension ServiceConnection.Info {
    var canManageJobBatch: Bool { canUseTaskExecution && jobBatch == true }
}

extension ServiceConnection {
    struct JobResult: Decodable, Sendable {
        let kind, id, owner, title, body, summary: String
        let rev: Int
    }

    func jobResult(_ job: Job, info: Info) async throws -> JobResult {
        guard job.canOpenResult(info: info) else { throw Failure(code: 403) }
        let result: JobResult = try await call("reader", ["kind": "job", "id": job.id])
        guard result.kind == "job", result.id.utf8.elementsEqual(job.id.utf8),
              result.owner.utf8.elementsEqual(info.member.utf8), result.rev > 0,
              [result.body, result.summary].contains(where: {
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { throw Failure(code: 404) }
        return result
    }

    func recentJobs() async throws -> ListPage<Job> { try await call("jobs") }

    private func submitBatch(_ batch: RemoteJobBatch, model: String?, confirmed: Bool) async throws -> ListPage<Job> {
        guard !batch.action.requiresConfirmation || confirmed else { throw Failure(code: 400) }
        var payload: [String: Any] = [
            "action": batch.action.rawValue,
            "items": batch.items.map { ["id": $0.id, "revision": $0.revision] as [String: Any] },
        ]
        if batch.action == .retry, let model { payload["model"] = model }
        return try await call("job_batch", payload)
    }

    /// A conflict yields a fresh page. The caller must obtain a new selection and confirmation.
    /// A changed model is not a conflict, and nothing was retried.
    func applyBatch(_ batch: RemoteJobBatch, model: String? = nil, confirmed: Bool) async throws -> (page: ListPage<Job>, conflict: Bool) {
        do {
            return (try await submitBatch(batch, model: model, confirmed: confirmed), false)
        } catch let failure as Failure where failure.code == 409 && !failure.modelChanged {
            return (try await recentJobs(), true)
        }
    }
}

enum RemoteWorkSection: String, CaseIterable {
    case overview = "概览"
    case jobs = "任务"
    case failed = "失败"
    case results = "成果"

    func includes(_ job: ServiceConnection.Job) -> Bool {
        switch self {
        case .failed: job.state == "failed"
        case .results: job.state == "done"
        default: true
        }
    }
}

struct RemoteWorkNavigation: View {
    let selection: RemoteWorkSection
    let select: (RemoteWorkSection) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(RemoteWorkSection.allCases, id: \.self) { section in
                Button { select(section) } label: {
                    Text(section.rawValue)
                        .fontWeight(selection == section ? .semibold : .regular)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(selection == section ? Theme.soft : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6).strokeBorder(
                                selection == section ? Theme.rule : Color.clear)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == section ? .isSelected : [])
            }
        }
    }
}

struct RemoteWorkOverview: View {
    let jobs: [ServiceConnection.Job]
    let inbox: RemoteSubscription?
    let open: (RemoteWorkSection) -> Void
    let openPending: () -> Void
    let openCollected: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let inbox {
                let pending = inbox.items.filter(inbox.selectable).count
                let collected = inbox.items.filter { $0.state == "collected" }.count
                Button("订阅待处理 · \(pending)", action: openPending)
                Button("订阅成果 · \(collected)", action: openCollected)
            }
            Button("最近任务 · \(jobs.count)") { open(.jobs) }
            Button("失败任务 · \(jobs.filter(RemoteWorkSection.failed.includes).count)") { open(.failed) }
            Button("任务成果 · \(jobs.filter(RemoteWorkSection.results.includes).count)") { open(.results) }
        }
        .buttonStyle(.link)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
