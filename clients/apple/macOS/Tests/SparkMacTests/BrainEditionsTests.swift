import Foundation
import SparkCore
import Testing
@testable import SparkMac

struct BrainEditionsTests {
    private func archive() -> ResearchArchive {
        let claim = ResearchArchive.Claim(id:"C1",chapter:"周期",paragraph:"【事实】RSI 交付时间缩短 [E1]",pending:false)
        return ResearchArchive(question:"RSI 交付时间",markdown:"旧稿",claims:[claim],baseline:[],
                               inputs:.init(ids:["a"],references:[],chapters:1,separate:false,parent:nil,tracking:true))
    }

    @Test func firstDraftIsNeverAnImplicitBaseline() throws {
        let note = archive()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(try BrainEditions.baselines([note],folder:folder).isEmpty)
        #expect(BrainEditions.root(note,in:[note]) == note.id)
    }

    @Test func changedCitationsNeverFollowAStaleParagraphNumber() throws {
        let old = ["旧版研究判断和依据。"]
        let corpus = try ResearchCorpus([.init(title:"报告",paragraphs:old)])
        let source = ResearchEvidence.Source(id:"a",carrier:nil,paragraphs:old)
        let graph = try ResearchEvidence(corpus:corpus,sources:[source],claims:archive().claims)
        let anchor = try #require(graph.anchors.first)
        #expect(ResearchCalibration.windows(old,anchors:[anchor]).isEmpty)
        let shifted = ["新增的序言。","更正后的研究判断。"]
        #expect(ResearchCalibration.windows(shifted,anchors:[anchor]).contains(shifted[1]))
    }

    @Test func lateRebuttalIsNotLost() throws {
        let support = "RSI 交付时间缩短了两个小时。"
        let contrary = "计入返工后，RSI 交付时间其实没有缩短。"
        let filler = String(repeating:"无关材料。",count:3000)
        var article = Article(id:"b",kind:"论文",source:"期刊",title:"新发现",summary:"新记录",sections:[support,filler,contrary])
        article.documents = [.init(path:"论文/2026/b.md",markdown:"")]
        let note = archive()
        let first = ResearchCalibration.evaluate(note,articles:[article])
        let item = try #require(first.candidates.first)
        #expect(item.passage.contains(support))
        #expect(item.passage.contains(contrary))
        #expect(!item.passage.contains(filler))
        #expect(ResearchCalibration.evaluate(note,articles:[article],hidden:["b"]).candidates.isEmpty)
        article.sections = [support, "RSI 交付时间"+filler, contrary]
        let huge = ResearchCalibration.evaluate(note,articles:[article])
        let large = try #require(huge.candidates.first)
        let windows = try #require(ResearchCalibration.split(large.passage))
        #expect(windows.count == 2)
        #expect(windows.allSatisfy { $0.count <= 12000 })
        #expect(windows[0].suffix(400) == windows[1].prefix(400))
        #expect(windows.last?.contains(contrary) == true)
        let veryLong = "开头" + String(repeating:"甲",count:96000) + "结尾反证"
        let longWindows = try #require(ResearchCalibration.split(veryLong))
        #expect(longWindows.count == 9)
        #expect(longWindows.allSatisfy { $0.count <= 12000 })
        #expect(longWindows[0] + longWindows.dropFirst().map { String($0.dropFirst(400)) }.joined() == veryLong)
        var checked = note
        let yes = #"[{"claim":"C1","effect":"supports","quote":"缩短了两个小时","reason":"局部耗时下降","proposed":"局部缩短"}]"#
        let no = #"[{"claim":"C1","effect":"weakens","quote":"其实没有缩短","reason":"包括返工","proposed":"总耗时未缩短"}]"#
        #expect(throws: (any Error).self) {
            try checked.recordWindows([yes,yes],selected:note.claims,passages:windows,key:"v",title:"试验",model:"本地")
        }
        #expect(checked.unseen("v"))
        try checked.recordWindows([yes,no],selected:note.claims,passages:windows,key:"v",title:"试验",model:"本地")
        #expect(checked.reviews.last?.changes.first?.effect == .insufficient)
        #expect(checked.reviews.last?.readings?.count == 2)
        #expect(checked.affectedClaims == ["C1"])
    }
}
