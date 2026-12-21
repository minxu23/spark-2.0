import Foundation
import Testing
@testable import SparkMac

struct ReviewMarkdownExportTests {
    private func article() -> Article {
        var item = Article(id: "local:fixture", kind: "播客", source: "合成节目",
                           title: "../合成 / 节目", summary: "仅供书架展示", sections: ["截短正文"])
        item.documents = [
            .init(path: "Spark/播客/示例/小结.md", markdown: "小结正文", label: "小结"),
            .init(path: "Spark/播客/示例/整理稿.md", markdown: "整理稿正文", label: "整理稿")
        ]
        item.originals[item.documents[0].path] = "# 旧标题\n\n==原有划线==[^note-1]\n\n[^note-1]: 旧批注"
        item.originals[item.documents[1].path] = "# 第二份标题\n\n完整段落\n\n![图](attachments/a.png)\n\n## 读后感\n\n末行感想"
        item.excerpts = ReviewExtract.parse(item.originals[item.documents[0].path] ?? "")
        return item
    }

    @Test func exportsOnlySelectedManuscriptsAndTheirJournalNotesAfterConfirmation() throws {
        let source = try LibraryLocation(WorkflowTests().root())
        let folder = try WorkflowTests().root()
        let item = article()
        var journal = ReadingJournal(source, defaults: nil)
        for (index, path) in (item.documents.map(\.path) + ["Spark/其他.md"]).enumerated() {
            let mark = LocalMark(id: "local-mark-\(index)", block: -1, start: 0, quote: "摘录\(index)\n下一行",
                                 comment: index == 1 ? "批注第一行\n\n## 第二行" : "",
                                 total: 1, before: "", after: "")
            try journal.save(mark, path: path)
        }
        for (path, text) in item.originals {
            try LibraryWriter.write(source, path: path, text: text)
        }
        let plan = try ReviewMarkdownExport(article: item, journal: journal, source: source, folder: folder)
        #expect(plan.confirmation.contains("2 条本机私人划线与批注"))
        #expect(plan.confirmation.contains("不含附件"))
        #expect(plan.confirmation.contains(plan.url.path))
        let selectedFolder = try LibraryLocation(folder)
        #expect(try LibraryLocation(plan.url.deletingLastPathComponent()) == selectedFolder)
        #expect(!FileManager.default.fileExists(atPath: plan.url.path))
        try plan.write()
        let text = try String(contentsOf: plan.url, encoding: .utf8)
        #expect(text.contains("## 小结\n\n# 旧标题"))
        #expect(text.contains("## 整理稿\n\n# 第二份标题"))
        #expect(text.contains("==原有划线==[^note-1]"))
        #expect(text.components(separatedBy: "旧批注").count == 2)
        #expect(text.contains("末行感想"))
        #expect(text.contains("### 小结\n\n> 摘录0\n> 下一行"))
        #expect(text.contains("### 整理稿\n\n> 摘录1\n> 下一行"))
        #expect(text.contains("> 批注第一行\n> \n> ## 第二行"))
        #expect(!text.contains("摘录2"))
        #expect(!text.contains("local-mark-"))
        #expect(!text.contains("截短正文"))
        #expect(text.contains("![图](attachments/a.png)"))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(files) == Set(["Spark", plan.url.lastPathComponent]))
        for (path, original) in item.originals {
            #expect(try LibraryWriter.latest(source, path: path) == original)
        }
    }

    @Test func refusesSourceTreeAndLinksBackIntoIt() throws {
        let source = try LibraryLocation(WorkflowTests().root())
        let outside = try WorkflowTests().root()
        let nested = source.folder.appendingPathComponent("Spark/多层/分场")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let alias = outside.appendingPathComponent("跳转")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: nested)
        for folder in [source.folder, nested, alias] {
            #expect(throws: LibraryWriter.Failure.self) {
                try ReviewMarkdownExport(article: article(), journal: nil, source: source, folder: folder)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: nested.path).isEmpty)
    }

    @Test func neverReplacesExistingOrConcurrentFiles() throws {
        let source = try LibraryLocation(WorkflowTests().root())
        let folder = try WorkflowTests().root()
        let first = try ReviewMarkdownExport(article: article(), journal: nil, source: source, folder: folder)
        try Data("并发文件".utf8).write(to: first.url, options: .withoutOverwriting)
        #expect(throws: LibraryWriter.Failure.self) { try first.write() }
        let second = try ReviewMarkdownExport(article: article(), journal: nil, source: source, folder: folder)
        #expect(second.url.lastPathComponent.hasSuffix("_2.md"))
        try second.write()
        #expect(try String(contentsOf: first.url, encoding: .utf8) == "并发文件")
        #expect(try String(contentsOf: second.url, encoding: .utf8) == second.markdown)
    }

    @Test func rejectsDestinationSwappedAfterConfirmation() throws {
        let source = try LibraryLocation(WorkflowTests().root())
        let folder = try WorkflowTests().root()
        let destination = folder.appendingPathComponent("导出")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let plan = try ReviewMarkdownExport(article: article(), journal: nil, source: source, folder: destination)
        try FileManager.default.moveItem(at: destination, to: folder.appendingPathComponent("原目录"))
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: source.folder)
        #expect(throws: LibraryIssue.self) { try plan.write() }
        #expect(!FileManager.default.fileExists(atPath: plan.url.path))
    }

    @Test func mergedManuscriptsCanExceedTheSingleDocumentLimit() throws {
        var item = article()
        let body = String(repeating: "a", count: LocalLibrary.perFile / 2)
        for document in item.documents {
            item.originals[document.path] = body + "\n末行 " + document.label
        }
        let plan = try ReviewMarkdownExport(article: item, journal: nil, source: nil, folder: WorkflowTests().root())
        try plan.write()
        let bytes = try Data(contentsOf: plan.url)
        #expect(bytes.count > LocalLibrary.perFile)
        #expect(bytes.elementsEqual(plan.markdown.utf8))
    }

    @Test func singleDocumentPreservesSourceAndFallsBackToReaderBody() throws {
        var item = article()
        item.documents = [item.documents[0]]
        let folder = try WorkflowTests().root()
        let original = try #require(item.originals[item.documents[0].path])
        let raw = try ReviewMarkdownExport(article: item, journal: nil, source: nil, folder: folder)
        #expect(raw.markdown == original + "\n")
        item.originals = [:]
        let fallback = try ReviewMarkdownExport(article: item, journal: nil, source: nil, folder: folder)
        #expect(fallback.markdown == "# " + item.title + "\n\n小结正文\n")
        item.documents = []
        #expect(throws: LibraryIssue.self) {
            try ReviewMarkdownExport(article: item, journal: nil, source: nil, folder: folder)
        }
    }
}
