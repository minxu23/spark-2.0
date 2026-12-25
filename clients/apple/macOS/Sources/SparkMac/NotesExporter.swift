import AppKit
import SwiftUI

/// Copies notes, and exports an article with the private marks after the person confirmed it.
@MainActor @Observable final class NotesExporter {
    private(set) var running = false
    var message = ""

    static func copy(_ rows: [ReviewFacts.Noted]) -> Bool {
        let report = rows.map { row in
            let notes = row.extracts.map { "- 【" + $0.label + "】" + $0.text + ($0.comment.isEmpty ? "" : "\n  " + $0.comment) }
            return (["## " + row.article.title, row.article.source, row.article.summary] + notes).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString("# 读书笔记\n\n" + report, forType: .string)
    }

    func export(_ item: Article, _ workspace: Workspace) {
        guard !running else { return }
        let generation = workspace.local?.generation
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.prompt = "选择文件夹"
        panel.message = "请选择资料库之外的文件夹。导出包含私人批注，不含附件。"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            guard workspace.local?.generation == generation,
                  let current = workspace.articles.first(where: { $0.id == item.id }) else { throw LibraryIssue.changed }
            let plan = try ReviewMarkdownExport(article: current, journal: workspace.journal, source: workspace.local?.location, folder: folder)
            let alert = NSAlert()
            alert.messageText = "导出《\(current.title)》的完整 Markdown？"
            alert.informativeText = plan.confirmation
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "导出含私人批注的文件")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            guard workspace.local?.generation == generation else { throw LibraryIssue.changed }
            running = true
            Task {
                defer { running = false }
                do {
                    try await Task.detached(priority: .userInitiated) { try plan.write() }.value
                    message = "已导出独立文件，不含附件。\n" + plan.url.path
                } catch { message = error.localizedDescription }
            }
        } catch { message = error.localizedDescription }
    }
}

extension View {
    func notesExport(_ exporter: NotesExporter) -> some View {
        alert("导出含批注的 Markdown", isPresented: Binding(get: { !exporter.message.isEmpty }, set: { if !$0 { exporter.message = "" } })) {
            Button("好") { exporter.message = "" }
        } message: { Text(verbatim: exporter.message) }
    }
}
