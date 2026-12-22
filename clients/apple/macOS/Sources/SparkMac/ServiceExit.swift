import AppKit

@MainActor final class ServiceExit: NSObject, NSApplicationDelegate {
    static let jobs = NSHashTable<LibraryJobs>.weakObjects()
    static let research = NSHashTable<InvestmentStore>.weakObjects()
    private(set) static var isQuitting = false
    private var asking = false
    private var waitingForStop = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        terminationReply(currentJobs: { Self.jobs.allObjects }, confirmPause: confirmPause, willQuit: {
            Self.isQuitting = true
        }, reply: {
            sender.reply(toApplicationShouldTerminate: true)
        })
    }

    private func confirmPause() -> Bool {
        let alert = NSAlert()
        alert.messageText = "本机仍有任务运行"
        alert.informativeText = "退出会暂停任务。已保存的稿件会保留，已译段落可在下次打开时继续。"
        if Self.research.allObjects.contains(where: { !$0.runs.isEmpty }) {
            alert.informativeText += "正在运行的调查会暂停，已完成的步骤会保留。正在等待的一次回答可能已经计费。"
        }
        if Self.jobs.allObjects.contains(where: { $0.review.pending }) {
            alert.informativeText += "正在进行的复盘会停止，需要重新提问。"
        }
        alert.addButton(withTitle: "继续运行")
        alert.addButton(withTitle: "暂停并退出")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func terminationReply(currentJobs: () -> [LibraryJobs], research: () -> [InvestmentStore] = { ServiceExit.research.allObjects }, confirmPause: () -> Bool,
                          willQuit: () -> Void = {},
                          reply: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply {
        if waitingForStop { return .terminateLater }
        if asking { return .terminateCancel }
        guard currentJobs().contains(where: { $0.hasServiceWork || $0.review.pending }) || research().contains(where: { !$0.runs.isEmpty }) else {
            willQuit()
            return .terminateNow
        }
        asking = true
        defer { asking = false }
        guard confirmPause() else { return .terminateCancel }
        willQuit()

        // The modal alert can run the event loop. Capture the jobs again on confirmation.
        let stopping = currentJobs(), investigating = research()
        waitingForStop = true
        for job in stopping { job.stopService() }
        Task {
            for job in stopping { await job.waitForServiceStop() }
            for store in investigating { await store.pauseAll("退出 Spark 时暂停。") }
            reply()
        }
        return .terminateLater
    }
}
