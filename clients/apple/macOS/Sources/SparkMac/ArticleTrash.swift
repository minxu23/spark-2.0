import SwiftUI

/// The person moves an article of this Mac's library to the trash. Phones and tablets learn of it when they next sync.
extension Workspace {
    func canTrash(_ article: Article) -> Bool {
        isLocal && local?.articles.contains { $0.id == article.id && !$0.documents.isEmpty } == true
    }

    /// The files that go with the article. One that another article shows as well stays.
    func trashFiles(_ article: Article) -> [String] {
        guard let local else { return [] }
        let others = Set(local.articles.lazy.filter { $0.id != article.id }.flatMap { $0.documents.map(\.path) })
        var seen = Set<String>()
        return article.documents.map(\.path).filter { !others.contains($0) && seen.insert($0).inserted }
    }

    /// What the person wrote or marked on it, in words for the question. Empty when there is nothing.
    func trashNotes(_ article: Article) -> String {
        guard let local else { return "" }
        let notes = journal.flatMap { PersonalNotes.all([article], in: $0)[article.id] } ?? .init()
        let state = PersonalLook(article, in: local, notes: notes).state
        let marks = state.marks.isEmpty ? "" : "\(state.marks.count) 处划线或批注"
        let thoughts = state.reflection.isEmpty && !article.hasNotes ? "" : "笔记"
        return [marks, thoughts].filter { !$0.isEmpty }.joined(separator: "和")
    }

    func trash(_ article: Article, discard: (URL) throws -> Void = PersonalCatalog.trash) throws {
        guard let library = local, canTrash(article) else { throw LibraryIssue.changed }
        var gone = Set<String>()
        // What was moved leaves the shelf, also when a later file could not be moved.
        defer { if !gone.isEmpty { forget(article, files: gone) } }
        for path in trashFiles(article) {
            // Refuses a path that leads out of the library.
            _ = try LibraryWriter.directory(library.location, path, create: false)
            let file = library.location.folder.appendingPathComponent(path)
            // Spark 1.0 works in the same folder and may have removed it already.
            if FileManager.default.fileExists(atPath: file.path) { try discard(file) }
            gone.insert(path)
        }
    }

    /// The watch on the folder does not report what Spark does itself, so the shelf is changed here.
    private func forget(_ article: Article, files: Set<String>) {
        guard var next = local else { return }
        if route.articleID == article.id { back() }
        next.articles.removeAll { $0.id == article.id }
        for path in files { next.records[path] = nil }
        // The search index counts by position.
        next.index = nil
        reload(next)
        indexText()
    }
}

struct TrashArticleButton: View {
    let ws: Workspace
    let x: Article
    var body: some View {
        if ws.canTrash(x) {
            Button("移到废纸篓…", systemImage: "trash", role: .destructive) { ws.trashing = x }
        }
    }
}

/// Asks before an article is moved, and says why it could not be.
struct TrashQuestion: ViewModifier {
    @Bindable var workspace: Workspace

    func body(content: Content) -> some View {
        content
            .confirmationDialog("把这一篇移到废纸篓？", isPresented: Binding(get: { workspace.trashing != nil }, set: { if !$0 { workspace.trashing = nil } }),
                                presenting: workspace.trashing) { article in
                Button("移到废纸篓", role: .destructive) {
                    do { try workspace.trash(article) } catch { workspace.trashProblem = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: { article in
                let count = workspace.trashFiles(article).count, notes = workspace.trashNotes(article)
                Text((notes.isEmpty ? "" : "这一篇带有\(notes)，会一起从书架上消失。")
                     + "「\(article.title)」" + (count > 1 ? "的 \(count) 个文件" : "") + "会移到这台 Mac 的废纸篓，可以在访达里放回原处。Spark 1.0 里也会没有这一篇。同步过它的手机和平板，稍后也会把它移进那边的废纸篓；那边改过正文的会保留。")
            }
            .alert("没有移到废纸篓", isPresented: Binding(get: { workspace.trashProblem != nil }, set: { if !$0 { workspace.trashProblem = nil } })) {
                Button("好") { workspace.trashProblem = nil }
            } message: { Text(workspace.trashProblem ?? "") }
    }
}
