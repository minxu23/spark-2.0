import AppKit

@MainActor final class ServiceExit: NSObject, NSApplicationDelegate {
    static let jobs = NSHashTable<LibraryJobs>.weakObjects()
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
        if Self.jobs.allObjects.contains(where: { $0.review.pending }) {
            alert.informativeText += "正在进行的复盘会停止，需要重新提问。"
        }
        alert.addButton(withTitle: "继续运行")
        alert.addButton(withTitle: "暂停并退出")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func terminationReply(currentJobs: () -> [LibraryJobs], confirmPause: () -> Bool,
                          willQuit: () -> Void = {},
                          reply: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply {
        if waitingForStop { return .terminateLater }
        if asking { return .terminateCancel }
        guard currentJobs().contains(where: { $0.hasServiceWork || $0.review.pending }) else {
            willQuit()
            return .terminateNow
        }
        asking = true
        defer { asking = false }
        guard confirmPause() else { return .terminateCancel }
        willQuit()

        // The modal alert can run the event loop. Capture the jobs again on confirmation.
        let stopping = currentJobs()
        waitingForStop = true
        for job in stopping { job.stopService() }
        Task {
            for job in stopping { await job.waitForServiceStop() }
            reply()
        }
        return .terminateLater
    }
}
