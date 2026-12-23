import AppKit
import SwiftUI

@MainActor final class ServiceExit: NSObject, NSApplicationDelegate {
    static let jobs = NSHashTable<LibraryJobs>.weakObjects()
    static let research = NSHashTable<InvestmentStore>.weakObjects()
    static let workspaces = NSHashTable<Workspace>.weakObjects()
    /// Text typed into pages that are open now.
    static var editing = [UUID: String]()
    private(set) static var isQuitting = false
    private var asking = false
    private var waitingForStop = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        terminationReply(currentJobs: { Self.jobs.allObjects }, unsent: { Self.unsent }, confirmLoss: Self.confirmLoss, confirmPause: confirmPause, willQuit: {
            Self.isQuitting = true
        }, reply: {
            sender.reply(toApplicationShouldTerminate: true)
        })
    }

    /// Everything that is kept only in memory, in all windows.
    private static var unsent: [String] {
        let review = ReviewUnsaved.shared.count
        return editing.values.sorted() + workspaces.allObjects.flatMap { $0.unsent() } + (review > 0 ? ["\(review) 段没有保存的复盘文字"] : [])
    }

    static func confirmLoss(_ unsent: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "有内容还没有保存或送出"
        alert.informativeText = unsent.joined(separator: "\n") + "\n\n这些内容只在内存里，继续后会丢失。"
        alert.addButton(withTitle: "返回处理")
        alert.addButton(withTitle: "放弃并继续").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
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

    func terminationReply(currentJobs: () -> [LibraryJobs], research: () -> [InvestmentStore] = { ServiceExit.research.allObjects },
                          unsent: () -> [String] = { [] }, confirmLoss: ([String]) -> Bool = { _ in true }, confirmPause: () -> Bool,
                          willQuit: () -> Void = {},
                          reply: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply {
        if waitingForStop { return .terminateLater }
        if asking { return .terminateCancel }
        asking = true
        defer { asking = false }
        let losing = unsent()
        guard losing.isEmpty || confirmLoss(losing) else { return .terminateCancel }
        guard currentJobs().contains(where: { $0.hasServiceWork || $0.review.pending }) || research().contains(where: { !$0.runs.isEmpty }) else {
            willQuit()
            return .terminateNow
        }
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

/// Closing a window drops its workspace. Quitting and switching the library ask on their own.
private struct AsksBeforeClosing: ViewModifier {
    let workspace: Workspace

    func body(content: Content) -> some View {
        let unsent = workspace.unsent()
        content.dismissalConfirmationDialog("有内容还没有保存或送出", shouldPresent: !unsent.isEmpty) {
            Button("放弃并关闭", role: .destructive) {}
            Button("返回处理", role: .cancel) {}
        } message: {
            Text(unsent.joined(separator: "\n") + "\n\n这些内容只在内存里，关闭窗口后会丢失。")
        }
    }
}

private struct KeepsUnsaved: ViewModifier {
    let name: String
    let edited: Bool
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: edited, initial: true) { ServiceExit.editing[id] = edited ? name : nil }
            .onDisappear { ServiceExit.editing[id] = nil }
    }
}

extension View {
    func asksBeforeClosing(_ workspace: Workspace) -> some View { modifier(AsksBeforeClosing(workspace: workspace)) }

    /// Quitting asks first while this page holds something that was not saved.
    func keepsUnsaved(_ name: String, when edited: Bool) -> some View {
        modifier(KeepsUnsaved(name: name, edited: edited))
    }
}
