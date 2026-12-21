import Foundation
import Testing
@testable import SparkMac

struct PublicSubscriptionViewsTests {
    private func clip(_ id: String, path: String, origin: String = "https://example.invalid/article") -> Article {
        var article = Article(id: id, kind: "剪藏", source: "内部来源", title: "公开网页剪藏",
                              summary: "私密摘要标记", sections: ["私密正文标记"])
        article.meta.episodeURL = URL(string: origin)
        article.documents = [.init(path: path, markdown: "私密文稿标记", pdf: "私密附件.pdf")]
        article.remark = "私密备注标记"
        article.originals[path] = "私密原件标记"
        return article
    }

    @Test func localSubscriptionFilterUsesDisplayMetadataOnly() throws {
        let address = try #require(URL(string: "https://example.invalid/private-feed-sentinel?example=placeholder"))
        let news = Subscription(title: "机器学习周报", kind: "信息", url: address, automatic: true)
        let audio = Subscription(title: "研究者访谈", kind: "播客", url: address)
        let rows = [news, audio]

        #expect(PublicSubscriptionCatalog.sources(rows, query: " 周报 ", kind: "全部").map(\.id) == [news.id])
        #expect(PublicSubscriptionCatalog.sources(rows, query: "", kind: "播客").map(\.id) == [audio.id])
        #expect(PublicSubscriptionCatalog.sources(rows, query: "周报", kind: "播客").isEmpty)
        #expect(PublicSubscriptionCatalog.sources(rows, query: "private-feed-sentinel", kind: "全部").isEmpty)
    }

    @Test func clippingFilterExcludesOtherShelvesAndNeverSearchesPrivateFields() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PublicViews-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let location = try LibraryLocation(root)
        let eligible = clip("local:eligible", path: "Spark/剪藏/网页.md")
        let rows = [
            eligible,
            clip("local:vault", path: "Spark/保险箱/剪藏/网页.md"),
            clip("local:trash", path: "Spark/废纸篓/剪藏/网页.md"),
            clip("local:folder", path: "Spark/剪藏/私密文件夹/网页.md"),
            clip("local:hidden", path: "Spark/剪藏/.隐藏.md"),
            clip("local:notes", path: "Spark/笔记/网页.md"),
            clip("local:no-origin", path: "Spark/剪藏/无来源.md", origin: "file:///nowhere"),
            clip("reason", path: "Spark/剪藏/样例.md"),
            clip("diffusion", path: "Spark/剪藏/共享项.md")
        ]
        let library = LocalLibrary(location: location, articles: rows, skipped: 0, prefix: "Spark/")

        #expect(PublicSubscriptionCatalog.clips(in: library, query: "网页").map(\.id) == [eligible.id])
        #expect(PublicSubscriptionCatalog.clips(in: library, query: "私密").isEmpty)
        #expect(PublicSubscriptionCatalog.clips(in: library, query: "内部来源").isEmpty)
        #expect(PublicSubscriptionCatalog.clips(in: library, query: "example.invalid").isEmpty)
    }

    @Test func exampleContentRequiresExampleLibraryAndAllowlistedSample() {
        #expect(PublicSubscriptionCatalog.exampleArticle("reason", inExampleLibrary: true)?.id == "reason")
        #expect(PublicSubscriptionCatalog.exampleArticle("reason", inExampleLibrary: false) == nil)
        #expect(PublicSubscriptionCatalog.exampleArticle("note", inExampleLibrary: true) == nil)
        #expect(PublicSubscriptionCatalog.exampleArticle("diffusion", inExampleLibrary: true) == nil)
    }

    @Test func clipScopeRequiresExplicitRightsAndPreviewForEachPresentation() {
        var consent = PublicClipScopeConsent()
        consent.preview()
        #expect(!consent.showingScope)
        consent.setRights(true)
        #expect(!consent.showingScope)
        consent.preview()
        #expect(consent.showingScope)
        consent.setRights(false)
        #expect(!consent.showingScope)
        consent.setRights(true)
        #expect(!consent.showingScope)
        #expect(!PublicClipScopeConsent().showingScope)
    }
}
