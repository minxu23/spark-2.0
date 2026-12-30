import Foundation
import Testing
@testable import SparkCore

struct ResearchEvidenceTests {
    @Test func factualObservationsStaySeparateFromAdvice() {
        let mixed = "【事实】试点限制了开放范围。为核对实际等待时间，建议按用途记录授权日期。[E2]"
        let claim = ResearchArchive.Claim(id:"x",chapter:"政策",paragraph:mixed,pending:false)
        #expect(claim.kind == .unknown && claim.needsReview)
        #expect(claim.text == mixed && claim.citations == [2])
        for text in ["【事实】监管机构建议按日期登记。[E2]","【事实】原文写道「已完成。建议先试点」。[E2]",
                     "【假设】建议先收集数据。[E2]","【事实】政策公布了建议书。[E2]"] {
            #expect(!ResearchArchive.Claim.mixesAdvice(text))
        }
    }

    private func source(_ id:String, _ text:String, _ key:String? = nil, limited:Bool = false) -> ResearchEvidence.Source {
        .init(id:id,carrier:key,paragraphs:[text],restricted:limited)
    }

    @Test func reprintsDoNotMultiplyObservations() throws {
        let passages = ["直接测量","访谈复述","摘要线索"]
        let corpus = try ResearchCorpus(passages.map { .init(title:"标题",paragraphs:[$0]) })
        let sources = [source("a",passages[0]),source("b",passages[1]),source("c",passages[2],limited:true)]
        let claim = ResearchArchive.Claim(id:"C1",chapter:"实验",paragraph:"【事实】观察 [E1][E2][E3]",pending:false)
        let graph = try ResearchEvidence(corpus:corpus,sources:sources,claims:[claim],
                                         reviewedOrigins:[1:"实验一",2:"实验一",3:"实验二"])
        #expect(graph.anchors.count == 3)
        #expect(graph.observations(for:"C1").count == 1)
        #expect(graph.unlocated.contains("C1"))
        let blank = try ResearchEvidence(corpus:corpus,sources:sources,claims:[claim])
        #expect(blank.observations(for:"C1").isEmpty)
        #expect(throws:ResearchFailure.self) {
            try ResearchEvidence(corpus:corpus,sources:Array(sources.reversed()),claims:[claim])
        }
    }

    @Test func revisionAndRevocationInvalidateOnlyDependentClaims() throws {
        let text = String(repeating:"中🌏文 ", count:640)
        let sources = [source("a",text,"paper"),source("b","另一次实验")]
        let corpus = try ResearchCorpus([.init(title:"一",paragraphs:[text]),.init(title:"二",paragraphs:["另一次实验"])])
        let claims = [ResearchArchive.Claim(id:"C1",chapter:"一",paragraph:"【事实】结果 [E2]",pending:false),
                      ResearchArchive.Claim(id:"C2",chapter:"二",paragraph:"【观点】解释 [E3]",pending:false)]
        let graph = try ResearchEvidence(corpus:corpus,sources:sources,claims:claims)
        let anchor = try #require(graph.anchors.first)
        #expect(anchor.offset == 2240)
        #expect(anchor.matches([text]))
        #expect(!anchor.matches([text + " 更正"]))
        #expect(!anchor.matches([text + "变化"].map { String($0.dropFirst()) }))
        let version = ResearchVersions.Version(status:.published,markdown:"",sections:[],
            lead:[.init(id:"I",section:0,kind:"观点",text:"导读",evidence:[],dependencies:["C1"],revision:0)],pending:[])
        let revised = graph.compare([source("a","修订","paper"),sources[1]],version:version)
        #expect(revised.affected == ["C1","I"])
        #expect(graph.compare([sources[0]]).affected == ["C2"])
        let delta = graph.compare(sources + [source("c","转载","paper"), source("d","另一次实验"),
                                             source("e","新观察"),source("f","受限",limited:true)])
        #expect(delta.repeats.count == 1)
        #expect(delta.revised.count == 1)
        #expect(delta.added.count == 1)
        let batch = graph.compare(sources + [source("x","报道甲","同一会议"),source("y","报道乙","同一会议")])
        #expect(batch.added.count == 1)
        #expect(batch.repeats.count == 1)
        let archive = ResearchArchive(question:"主题",markdown:"终稿",claims:claims,baseline:[],evidence:graph)
        let bytes = try JSONEncoder().encode(archive)
        #expect(!String(decoding:bytes,as:UTF8.self).contains("中🌏文"))
        #expect(try JSONDecoder().decode(ResearchArchive.self,from:bytes).evidence?.anchors == graph.anchors)
        #expect(throws:ResearchFailure.self) { try archive.calibration([claims[0],claims[0]],passage:"新材料") }
    }
}

extension ResearchEvidenceTests {
    @Test func reverseIndexCanBeRebuiltWithoutImportingPrivateText() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let paragraphs = ["private-sentinel-0123456789"]
        let corpus = try ResearchCorpus([.init(title:"私人原文",paragraphs:paragraphs)])
        let entry = ResearchEvidence.Source(id:"私人路径",carrier:"访谈",paragraphs:paragraphs)
        let claim = ResearchArchive.Claim(id:"C1",chapter:"结论",paragraph:"【事实】观察 [E1]",pending:false)
        let graph = try ResearchEvidence(corpus:corpus,sources:[entry],claims:[claim])
        let archive = ResearchArchive(question:"题目",markdown:"正式报告",claims:[claim],baseline:[],evidence:graph)
        try archive.save(in:folder)
        try archive.save(in:folder)
        let refs = try ResearchEvidenceStore.references(to:entry,in:folder)
        #expect(refs.map(\.report) == [archive.id])
        let data = try Data(contentsOf:folder.appendingPathComponent("evidence.sqlite3"))
        for word in ["私人路径","私人原文","正式报告",paragraphs[0]] {
            #expect(data.range(of:Data(word.utf8)) == nil)
        }
        try ResearchEvidenceStore.index([],in:folder,rebuilding:true)
        #expect(try ResearchEvidenceStore.references(to:entry,in:folder).isEmpty)
        try ResearchEvidenceStore.index(ResearchArchive.load(in:folder),in:folder,rebuilding:true)
        #expect(try ResearchEvidenceStore.references(to:entry,in:folder) == refs)
    }
}
