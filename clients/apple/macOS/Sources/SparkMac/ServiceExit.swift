import AppKit

@MainActor final class ServiceExit: NSObject, NSApplicationDelegate {
    static let jobs = NSHashTable<LibraryJobs>.weakObjects()
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let active = Self.jobs.allObjects.filter { $0.busy || $0.translation.running }
        guard !active.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "本机仍有任务运行"
        alert.informativeText = "退出会暂停任务。已保存的稿件会保留，未保存的翻译需要重新开始。"
        alert.addButton(withTitle: "继续运行")
        alert.addButton(withTitle: "暂停并退出")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        for job in active { job.stopService() }
        Task {
            for job in active {
                await job.task?.value
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
