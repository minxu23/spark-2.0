import Foundation
import Testing
@testable import SparkMac

struct ArticleInputPrivacyRetryTests {
    private enum Failure: Error { case interrupted }

    private actor Stub {
        var calls = [String]()
        func reply(_ prompt: String) throws -> String {
            calls.append(prompt)
            if calls.count == 2 { throw Failure.interrupted }
            let lines = try JSONDecoder().decode([String:String].self,from:Data(prompt.utf8))
            return String(decoding:try JSONEncoder().encode(lines.mapValues { _ in "这是已核对的译文。" }),as:UTF8.self)
        }
    }

    @Test func onlyVisibleLabelsLeaveTheDocument() async throws {
        let prose = String(repeating:"This is the visible article body. ",count:12)
        let body = prose + #"<span data-token="x > private">[Reference][private-id] [[private/folder#part|Alias]] https://private.invalid/token </span><!--private-->"#
            + "![image][private-image]\n\n[private-id]: private/path \"private title\"\n[private-image]: private.jpg"
        let summary = try #require(ArticleSummaryInput(markdown:body,kind:"剪藏"))
        #expect(summary.text == prose + "Reference Alias")
        let input = try #require(ArticleTranslationInput(body[...]))
        let target = ModelConnection(provider:.router,model:"fixture",podcast:true)
        let output = try await input.translated(selected:target,approval:target,check:{},progress:{ _ in }) { _, prompt in
            let lines = try JSONDecoder().decode([String:String].self,from:Data(prompt.utf8))
            #expect(Array(lines.values) == [prose + "Reference Alias"])
            return String(decoding:try JSONEncoder().encode(lines.mapValues { _ in "这是正文译文。" }),as:UTF8.self)
        }
        #expect(output.contains("[Reference][private-id] [[private/folder#part|Alias]]"))
        #expect(output.contains("[private-image]: private.jpg"))
    }

    @Test func referenceDefinitionAfterExcerptDoesNotEnableSummary() throws {
        let url = try #require(URL(string:"https://sample.substack.com/p/story"))
        let text = String(repeating:"Opening paragraph. ", count:25)
        let tail = "\n\n[Read more](\(url.absoluteString))\n\n[ref]: https://example.org"
        #expect(InformationBody.isExcerpt(text + tail,article:url))
        #expect(!InformationBody.isExcerpt(text + tail + "\n\nFull body.",article:url))
    }

    @Test func partialRetryRequiresSameSessionRevisionPathAndApproval() async throws {
        let paragraph = String(repeating:"The article discusses its experimental results. ",count:80)
        let body = paragraph + "\n\n" + paragraph
        let session = UUID()
        func make(_ path: String = "a.md", _ id: UUID = session, _ text: String = body) throws -> ArticleTranslationInput {
            try #require(ArticleTranslationInput(text[...],path:path,session:id))
        }
        let target = ModelConnection(provider:.router,model:"fixture",podcast:true)
        let other = ModelConnection(provider:.router,model:"another",podcast:true)
        let stub = Stub()
        func run(_ input: ArticleTranslationInput, _ model: ModelConnection, _ approval: ModelConnection?) async throws -> String {
            try await input.translated(selected:model,approval:approval,check:{},progress:{ _ in }) { _, prompt in
                try await stub.reply(prompt)
            }
        }
        await #expect(throws:Failure.self) { _ = try await run(make(),target,target) }
        await #expect(throws:(any Error).self) { _ = try await run(make(),target,nil) }
        await #expect(throws:(any Error).self) { _ = try await run(make(),target,other) }
        #expect(await stub.calls.count == 2)
        _ = try await run(make("b.md"),target,target)
        _ = try await run(make("a.md",UUID()),target,target)
        _ = try await run(make("a.md",session,body + " changed"),target,target)
        _ = try await run(make(),other,other)
        #expect(await stub.calls.count == 10)
        let result = try await run(make(),target,target)
        let calls = await stub.calls
        #expect(calls.count == 11)
        #expect(calls.last == calls[1])
        #expect(result.components(separatedBy:"这是已核对的译文。").count == 3)
        _ = try await run(make(),target,target)
        #expect(await stub.calls.count == 11)
        await (try make()).published(using:target)
        _ = try await run(make(),target,target)
        #expect(await stub.calls.count == 13)
    }
}
