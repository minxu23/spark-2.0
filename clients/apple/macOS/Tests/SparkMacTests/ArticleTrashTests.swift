import Foundation
import SparkMobile
import Testing
@testable import SparkMac

@MainActor @Suite(.serialized)
struct ArticleTrashTests {
    private func setUp() async throws -> (Workspace, LibraryLocation) {
        let location = try LibraryLocation(WorkflowTests().root())
        for name in ["留下", "移走"] {
            try LibraryWriter.write(location, path: "Spark/剪藏/\(name).md", text: LibraryWriter.document(name, kind: "剪藏", source: "example.com", body: "正文"))
        }
        return (Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)), defaults: nil), location)
    }

    @Test func aTrashedArticleLeavesTheShelfAndItsFileGoesToTheTrash() async throws {
        let (workspace, location) = try await setUp()
        let article = try #require(workspace.articles.first { $0.title == "移走" })
        workspace.open(article)
        var moved = [String]()
        try workspace.trash(article) { file in moved.append(file.lastPathComponent); try FileManager.default.removeItem(at: file) }
        #expect(moved == ["移走.md"])
        #expect(workspace.articles.map(\.title) == ["留下"])
        #expect(workspace.route.articleID == nil)
        let again = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(again.articles.map(\.title) == ["留下"])
    }

    @Test func theQuestionNamesMarksAndThoughts() async throws {
        let (workspace, location) = try await setUp()
        #expect(workspace.trashNotes(try #require(workspace.articles.first { $0.title == "移走" })) == "")
        try LibraryWriter.write(location, path: "Spark/剪藏/划过.md", text: "# 划过\n\n这里有==重要==的话。\n\n## 读后感\n\n记一笔。\n")
        let again = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)), defaults: nil)
        #expect(again.trashNotes(try #require(again.articles.first { $0.title == "划过" })) == "1 处划线或批注和笔记")
    }

    @Test func aFileThatCannotBeMovedStays() async throws {
        let (workspace, _) = try await setUp()
        let article = try #require(workspace.articles.first { $0.title == "移走" })
        #expect(throws: LibraryWriter.Failure.self) {
            try workspace.trash(article) { _ in throw LibraryWriter.Failure("不让动") }
        }
        #expect(workspace.articles.count == 2)
    }

    @Test func aPostOnXIsReadWithoutOpeningItsPage() async throws {
        let answer = #"{"tweet":{"text":"第一句话在这里。\n第二句。","author":{"name":"某人"},"created_timestamp":1782000000}}"#
        let url = try #require(URL(string: "https://x.com/someone/status/123?s=20"))
        let page = try await WebCapture().read(url) { request in
            #expect(request.url?.absoluteString == "https://api.fxtwitter.com/i/status/123")
            return .init(Data(answer.utf8), request.url!)
        }
        #expect(page.title == "第一句话在这里。" && page.markdown == "第一句话在这里。\n\n第二句。")
        #expect(page.author == "某人" && page.published.hasPrefix("2026-06-") && page.url == url)
    }
}
