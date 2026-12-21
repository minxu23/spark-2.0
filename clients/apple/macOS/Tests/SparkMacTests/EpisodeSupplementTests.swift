import Foundation
import Testing
@testable import SparkMac

struct EpisodeSupplementTests {
    let path = "episode.md"
    let source = "First paragraph.\n\nSecond paragraph."
    let cloud = ModelConnection(provider:.router,model:"fixture",podcast:true)

    func article(_ raw:String) -> Article {
        var result = Article.podcast
        result.originals = [path:raw]
        result.documents = [.init(path:path,markdown:raw)]
        return result
    }

    var pending:String {
        "---\nspark_summary: pending\nspark_subtitles: true\nspark_transcript: \"original.vtt\"\nspark_transcript_sha256: "
        + LibraryWriter.hash(source) + "\n---\n# Title\n\n## 内容摘要（原文摘录）\n\n- First\n\n## 整理稿\n\n" + source + "\n"
    }

    @Test func missingOnly() async throws {
        let raw = pending.replacingOccurrences(of:"First paragraph.",with:"First paragraph.\n\n> 已译")
        let draft = try EpisodeSupplement.Manuscript(article(raw))
        let output = try await draft.updated(.translate,target:cloud,approval:cloud,progress:{_ in},check:{}) { _,input in
            #expect(input.contains("Second paragraph."))
            #expect(!input.contains("First"))
            return #"{"1":"第二段"}"#
        }
        #expect(output == String(raw.dropLast()) + "\n\n> 第二段\n")
        #expect(EpisodeSupplement.available(article(output)) == [.summary])
        let translated = try EpisodeSupplement.Manuscript(article(output))
        let complete = try await translated.updated(.summary,target:cloud,approval:cloud,progress:{_ in},check:{}) { instruction,input in
            #expect(!input.contains("已译"))
            if instruction.contains("tldr") {
                return #"{"tldr":"结论","guests":[],"topics":[],"points":["要点"],"views":["观点"]}"#
            }
            return #"{"title":"章节","points":["内容"]}"#
        }
        #expect(complete.contains("spark_summary: complete"))
        #expect(complete.contains("original.vtt"))
        #expect(complete.hasSuffix("First paragraph.\n\n> 已译\n\nSecond paragraph.\n\n> 第二段\n"))
        #expect(EpisodeSupplement.available(article(complete)).isEmpty)
    }

    @Test func rssAndLegacy() async throws {
        let rss = pending.replacingOccurrences(of:"## 内容摘要（原文摘录）",with:"## 内容摘要（本机模型分段总结）\n\n原有小结\n\n## 原文摘录")
        #expect(EpisodeSupplement.available(article(rss)) == [.translate])
        var legacy = article("# 标题\n\n" + source)
        legacy.documents[0].tab = "speech_en"
        legacy.documents.append(.init(path:"note.md",markdown:"小结",tab:"note"))
        #expect(EpisodeSupplement.available(legacy) == [.translate])
        let draft = try EpisodeSupplement.Manuscript(legacy)
        let local = ModelConnection(provider:.local,model:"fixture",podcast:true)
        let result = try await draft.updated(.translate,target:local,approval:nil,progress:{_ in},check:{}) { _,_ in
            #"{"1":"第一段","2":"第二段"}"#
        }
        #expect(result == "# 标题\n\nFirst paragraph.\n\n> 第一段\n\nSecond paragraph.\n\n> 第二段")
        #expect(EpisodeSupplement.available(article(pending + "==划线==")).isEmpty)
    }

    @Test func refuseBeforeSending() async throws {
        for raw in [pending,pending.replacingOccurrences(of:"Second",with:"Edited")] {
            let draft = try EpisodeSupplement.Manuscript(article(raw))
            let approval = raw == pending ? ModelConnection(provider:.router,model:"other",podcast:true) : cloud
            await #expect(throws:(any Error).self) {
                _ = try await draft.updated(.translate,target:cloud,approval:approval,progress:{_ in},check:{}) { _,_ in
                    Issue.record("不应调用模型")
                    return ""
                }
            }
        }
    }

    @Test func firstLineSummaryIsNeverTranscript() async throws {
        let existing = "## 小结\n\nExisting summary.\n\n"
        var old = article(existing + source)
        old.documents[0].tab = "speech"
        #expect(EpisodeSupplement.available(old).isEmpty)
        let raw = existing + "## 整理稿\n\n" + source
        old.originals[path] = raw
        #expect(EpisodeSupplement.available(old) == [.translate])
        let draft = try EpisodeSupplement.Manuscript(old)
        let output = try await draft.render(.translate,progress:{_ in}) { _,input in
            #expect(!input.contains("Existing summary"))
            return #"{"1":"第一段","2":"第二段"}"#
        }
        #expect(output == existing + "## 整理稿\n\nFirst paragraph.\n\n> 第一段\n\nSecond paragraph.\n\n> 第二段")
    }

    @Test func storedSummaryAndPendingSeed() async throws {
        let saved = "tldr: \"自写摘要\"\n"
        let raw = pending.replacingOccurrences(of:"spark_summary: pending\n",with:saved)
        for text in [raw, raw.replacingOccurrences(of:saved,with:saved + "spark_summary: pending\n")] {
            #expect(EpisodeSupplement.available(article(text)) == [.translate])
            let draft = try EpisodeSupplement.Manuscript(article(text))
            let result = try await draft.render(.translate,progress:{_ in}) { _,_ in
                #"{"1":"第一段","2":"第二段"}"#
            }
            #expect(result == text.replacingOccurrences(of:source,with:"First paragraph.\n\n> 第一段\n\nSecond paragraph.\n\n> 第二段"))
        }
        let seeded = pending.replacingOccurrences(of:"spark_summary:",with:"tldr: \"First\"\nspark_summary:")
        #expect(EpisodeSupplement.available(article(seeded)) == [.summary,.translate])
    }

    @Test func localNewsWithoutGuestsOrOpinions() async throws {
        let local = ModelConnection(provider:.local,model:"fixture",podcast:true)
        let raw = pending.replacingOccurrences(of:"spark_summary:",with:"tldr: \"First\"\nspark_summary:")
        let draft = try EpisodeSupplement.Manuscript(article(raw))
        let text = try await draft.updated(.summary,target:local,approval:nil,progress:{_ in},check:{}) { instruction,input in
            #expect(instruction.contains("新闻只写事实"))
            #expect(input.contains("Second paragraph."))
            return "本期报道播客行业新闻。"
        }
        #expect(text.contains("## 单集小结\n\n本期报道播客行业新闻。"))
        #expect(!text.contains("观点与分歧"))
        #expect(text.contains("tldr: \"First\"\n"))
        #expect(text.hasSuffix("## 原文摘录\n\n- First\n\n## 整理稿\n\n" + source + "\n"))
        #expect(EpisodeSupplement.available(article(text)) == [.translate])
        for invalid in ["", "English only", "## 伪造标题"] {
            await #expect(throws:(any Error).self) {
                _ = try await draft.updated(.summary,target:local,approval:nil,progress:{_ in},check:{}) { _,_ in invalid }
            }
        }
    }
}
