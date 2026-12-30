import Foundation
import Testing
import SparkCore
@testable import SparkMac

struct ResearchRelationsTests {
  private func item(_ id:String, _ title:String, _ address:String, _ body:String) -> Article {
    var a = Article(id:id,kind:"论文",source:"样例",title:title,summary:body,sections:[body])
    a.meta.episodeURL = URL(string:address)
    a.documents = [.init(path:"论文/2026/\(id).md", markdown:"")]
    return a
  }
  @Test func versionsAndSharedConference() async throws {
    let a = item("1","原文","https://arxiv.org/abs/2401.12345v2","实验一")
    let b = item("2","翻译","https://arxiv.org/html/2401.12345v3","同一实验")
    let c = item("3","原文","https://arxiv.org/pdf/2502.22222.pdf","不同实验")
    #expect(ResearchIndex.work(a) == ResearchIndex.work(b))
    #expect(ResearchIndex.work(a) != ResearchIndex.work(c))
    let before = try await ResearchIndex.build([a,b])
    let after = try await ResearchIndex.build([b,c],previous:before)
    let delta = after.relations.changes(since:before.relations)
    #expect(before.relations.carriers.count == 1)
    #expect(delta.added.count == 1 && delta.removed.count == 1)
    let sessions = ["上午","下午"].map { title in
      var a = Article(id:title,kind:"会议",source:"会议",title:title,summary:"",sections:[title])
      a.meta.episodeURL = URL(string:"https://www.youtube.com/watch?v=abcdefghijk")
      return a
    }
    #expect(ResearchIndex.work(sessions[0]) != ResearchIndex.work(sessions[1]))
  }

  @Test func bilingualAndWithheld() async throws {
    let a = item("1","服务","https://arxiv.org/abs/2401.12345","Durable execution with checkpoints")
    let b = item("2","执行环境","https://arxiv.org/abs/2401.12346","持久化执行的检查点实现")
    var c = item("3","广告","https://arxiv.org/abs/2401.12347","持久化执行")
    c.originals["论文/2026/3.md"] = "---\n资料体检: 暂缓引用\n---\n"
    let index = try await ResearchIndex.build([a,b,c])
    let hits = try await index.search("持久化执行")
    #expect(hits.contains { $0.article.id == "1" })
    #expect(!hits.contains { $0.article.id == "3" })
    #expect(ResearchConcept.matches("uncheckpointing").isEmpty)
    let related = await PeriodicReview.related(b,in:[b,c,a],semantic:false)
    #expect(related.map(\.id) == ["1"])
    #expect(related.first?.reason.contains("持久化执行") == true)
  }

  @Test func calibrationProtectsOldConclusions() throws {
    let a = item("1","持续学习","https://arxiv.org/abs/2401.12345","原始实验")
    let m = ReviewScope.Material(a,localLibrary:true)
    let claim = ResearchArchive.Claim(id:"C1",chapter:"实验",paragraph:"【事实】结果 [E1]",pending:false)
    let corpus = try ResearchCorpus([.init(title:m.title,paragraphs:m.paragraphs)])
    let graph = try ResearchEvidence(corpus:corpus,sources:[m.evidenceSource],claims:[claim])
    let note = ResearchArchive(question:"研究",markdown:"不可改写",claims:[claim],baseline:[],evidence:graph)
    var changed = a
    changed.sections = ["修正先前实验"]
    let copy = item("2","转述","https://arxiv.org/abs/2401.12345v2","原始实验")
    let result = ResearchCalibration.evaluate(note,articles:[copy,changed])
    #expect(result.affected == ["C1"])
    #expect(result.candidates.map(\.article.id) == ["1"])
    #expect(ResearchCalibration.evaluate(note,articles:[]).missing == 1)
    #expect(note.markdown == "不可改写")
  }
}

extension ResearchRelationsTests {
  @Test func changedTailResumesAtSeventhClaim() throws {
    var original = item("tail","无标签","https://arxiv.org/abs/2601.00002","开头")
    original.sections = Array(repeating:"未更改的开头内容。", count:1600) + ["旧的最后一句。"]
    let m = ReviewScope.Material(original,localLibrary:true)
    let corpus = try ResearchCorpus([.init(title:m.title,paragraphs:m.paragraphs)])
    let claims = (1...8).map { n in
      ResearchArchive.Claim(id:"C\(n)",chapter:"一",paragraph:"【事实】观察 [E\(n == 8 ? 1 : 1601)]",pending:false)
    }
    let graph = try ResearchEvidence(corpus:corpus,sources:[m.evidenceSource],claims:claims)
    var note = ResearchArchive(question:"主题",markdown:"原文",claims:claims,baseline:[],evidence:graph)
    var updated = original
    updated.sections[1600] = "新的最后一句。"
    let first = ResearchCalibration.evaluate(note,articles:[updated])
    #expect(first.affected.count == 7)
    #expect(!first.affected.contains("C8"))
    let batch = try #require(first.candidates.first)
    #expect(batch.passage == "新的最后一句。")
    #expect(batch.claims.count == 6)
    let payload = batch.claims.map { ["claim":$0.id,"effect":"insufficient","reason":"新证据不足","quote":"","proposed":""] }
    let data = try JSONEncoder().encode(payload)
    try note.record(String(decoding:data,as:UTF8.self),selected:batch.claims,passage:batch.passage,
                    key:batch.key,title:m.title,model:"test")
    let next = ResearchCalibration.evaluate(note,articles:[updated])
    #expect(next.candidates.first?.claims.map(\.id) == ["C7"])
    #expect(note.matches("新的观察",excludingReviewedFor:batch.key).map(\.id) == ["C7","C8"])
    #expect(note.markdown == "原文")
  }

  @Test func sameCarrierNewDocumentAndHiddenDependency() throws {
    let old = item("a","实验记录","https://arxiv.org/abs/2601.11111v1","实验记录包含10次观测。")
    let next = item("b","新版","https://arxiv.org/pdf/2601.11111v2.pdf","实验记录包括12次观测。")
    let m = ReviewScope.Material(old,localLibrary:true)
    let corpus = try ResearchCorpus([.init(title:m.title,paragraphs:m.paragraphs)])
    let claim = ResearchArchive.Claim(id:"id",chapter:"章",paragraph:"【事实】实验记录 [E1]",pending:false)
    let graph = try ResearchEvidence(corpus:corpus,sources:[m.evidenceSource],claims:[claim])
    let note = ResearchArchive(question:"主题",markdown:"原文",claims:[claim],baseline:[],evidence:graph)
    #expect(ResearchCalibration.evaluate(note,articles:[old,next]).candidates.count == 1)
    let removed = ResearchCalibration.evaluate(note,articles:[old,next],hidden:["a"])
    #expect(removed.candidates.isEmpty)
    #expect(removed.affected == ["id"])
  }

  @Test func calibrationRequiresExplicitCloudScope() {
    func allowed(_ inputs: ResearchArchive.Inputs?) -> Bool {
      let note = ResearchArchive(question:"主题",markdown:"原文",claims:[],baseline:[],inputs:inputs)
      return ResearchCalibration.cloudAllowed(note,loaded:["a"])
    }
    #expect(!allowed(nil))
    #expect(!allowed(.init(ids:["a"],references:[],chapters:1,separate:false,parent:nil,localOnlyIDs:["a"])))
    #expect(!allowed(.init(ids:["b"],references:[],chapters:1,separate:false,parent:nil)))
    #expect(allowed(.init(ids:["a"],references:[],chapters:1,separate:false,parent:nil)))
  }

  @Test func conferenceProjectionDoesNotLeakPathOrTitle() async throws {
    var article = Article(id:"local:private",kind:"会议",source:"会议",title:"private",summary:"",sections:["内容"])
    article.meta.episodeURL = URL(string:"https://www.youtube.com/watch?v=abcdefghijk")
    let graph = ResearchRelations([article],catalog:ResearchCatalog())
    let text = String(decoding:try JSONEncoder().encode(graph),as:UTF8.self)
    #expect(!text.contains("private"))
    #expect(!text.contains("abcdefghijk"))
  }
}
