import Foundation
import Testing
@testable import SparkCore

/// The exact JSON read by both client teams is emitted by the Swift contracts.
@MainActor struct BrainClientContractTests {
    private struct Example: Codable, Equatable {
        let schema: Int
        let waiting, resumed: BrainTaskEvent
        let edition: BrainEditionContract
        let allowed, changed, denied: BrainEvidenceContract
        let boundary: SparkBrain.Measurement.Relation
    }

    @Test func withdrawalOfAddressedCounterHidesOldObjectionAndDisablesSigning() throws {
        let texts = ["原始测试吞吐提升。","保密反证原句。"]
        let sources = texts.enumerated().map { ResearchEvidence.Source(id:String($0.offset),carrier:nil,paragraphs:[$0.element]) }
        let corpus = try ResearchCorpus(texts.map { .init(title:"原始观测",paragraphs:[$0]) })
        var journal = ResearchVersions()
        let old = ResearchVersions.Item(id:"C1.1", section:1, kind:"观点", text:"改造有效。", evidence:[1], dependencies:[], revision:1)
        let row = ResearchVersions.Item(id:old.id,section:1,kind:"事实",text:"原始测试吞吐提升。",evidence:[1],
            dependencies:[],revision:2,anchors:[.init(passage:1,sentence:1)],
            counterAnchors:[.init(passage:2,sentence:1)],confidence:.verified)
        for item in [old,row] {
            journal.versions.append(.init(status:item.revision == 1 ? .draft : .published,markdown:item.text,
                sections:[.init(number:1,task:"实验",title:"测试",items:[item])],lead:[],pending:[]))
        }
        journal.issues = [.init(target:old,objection:texts[1],decision:.init(id:old.id,action:.narrow,reason:texts[1]),
                                result:row.text,closed:true)]
        journal.directPending = []
        journal.scannedClaims = [row.id]
        journal.signingComplete = true
        let claims = [ResearchArchive.Claim(id:row.id,chapter:"结果",paragraph:row.line,pending:false)]
        let graph = try ResearchEvidence(corpus:corpus,sources:sources,claims:claims,versions:journal)
        var archive = ResearchArchive(question:"实验",markdown:"样例",claims:claims,baseline:[],versions:journal,evidence:graph)
        var trace = ResearchTrace()
        trace.support = [.init(claim:row.id,signature:ResearchTrace.Support.key(row),part:1,alternatives:[[1]],
                               spans:[1:ResearchArchive.fingerprint("passage",[texts[0]])])]
        archive.trace = trace
        var scope = Dictionary(uniqueKeysWithValues: zip(sources,texts).map { ($0.document,[$1]) })
        let valid = BrainEvidenceContract(archive,claim:row.id,permitted:scope)
        #expect(valid.canConfirm && valid.cards.last?.counterSentences == [1])
        #expect(valid.clauses[0].alternatives == [[valid.cards[0].id]])
        scope[sources[1].document] = nil
        let version = BrainEditionContract(archive,permitted:scope)
        #expect(version.state == .partial && version.direct == [row.id])
        #expect(!valid.revalidate(in:archive,permitted:scope) && version.changes.count == 1)
        #expect(try !String(decoding:JSONEncoder().encode(version),as:UTF8.self).contains(texts[1]))
    }

    @Test func jointAcceptanceFixture() throws {
        let topic = "sample-topic", task = "sample-task"
        let texts = ["原始记录八小时。","转载显示八小时。","独立复测十小时。"]
        let corpus = try ResearchCorpus(texts.enumerated().map { .init(title:"实验\($0.offset)",paragraphs:[$0.element]) })
        let sources = texts.enumerated().map { ResearchEvidence.Source(id:"doc\($0.offset)",carrier:nil,paragraphs:[$0.element]) }
        let ids = (1...39).map { "C1.\($0)" }
        var journal = ResearchVersions()
        journal.taskKey = task
        journal.topicKey = topic
        journal.scannedClaims = ids
        journal.signingComplete = false
        journal.directPending = Array(ids.prefix(24))
        let rows = (1...39).map { n in
            let depends = (25...32).contains(n)
            return ResearchVersions.Item(id:ids[n-1],section:1,kind:depends ? "观点" : "事实",
                text:"合成判断。", evidence:[1,2,3], dependencies:depends ? [ids[0]] : [], revision:1,
                anchors:(1...3).map { .init(passage:$0,sentence:1) })
        }
        let section = ResearchVersions.Section(number:1,task:"测量",title:"样本",items:rows)
        let draft = ResearchVersions.Version(status:.draft,markdown:"样稿",sections:[section],lead:[],pending:[])
        let partial = ResearchVersions.Version(status:.partial,markdown:"阶段稿",sections:[section],lead:[],pending:["有待复核"])
        journal.versions = [draft,partial]
        let claims = rows.map { ResearchArchive.Claim(id:$0.id,chapter:"样本",paragraph:$0.line,pending:false) }
        var graph = try ResearchEvidence(corpus:corpus,sources:sources,claims:claims,
            reviewedOrigins:[1:"同一实验",2:"同一实验",3:"复测"],versions:journal)
        for i in graph.anchors.indices {
            graph.anchors[i].sharedSample = graph.anchors[i].source == 3 ? "B" : "A"
        }
        var archive = ResearchArchive(question:"样本",markdown:"",claims:claims,baseline:[],versions:journal,evidence:graph)
        var trace = ResearchTrace()
        let digests = Dictionary(uniqueKeysWithValues: graph.anchors.prefix(3).map { ($0.evidence,$0.digest) })
        trace.support = rows.suffix(7).map { item in
            .init(claim:item.id,signature:ResearchTrace.Support.key(item),part:1,alternatives:[[1,2],[3]],spans:digests)
        }
        archive.trace = trace
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        var object = try #require(JSONSerialization.jsonObject(with: encoder.encode(archive)) as? [String:Any])
        object["id"] = "00000000-0000-4000-8000-000000000074"
        archive = try JSONDecoder().decode(ResearchArchive.self,from:JSONSerialization.data(withJSONObject:object))
        var scope = Dictionary(uniqueKeysWithValues: zip(sources,texts).map { ($0.document,[$1]) })
        let edition = BrainEditionContract(archive,permitted:scope)
        #expect(edition.direct.count == 24 && edition.affected.count == 8 && edition.supported.count == 7)
        #expect(edition.state == .partial)
        let allowed = BrainEvidenceContract(archive,claim:ids[38],permitted:scope)
        #expect(allowed.links.map(\.relation) == ["repeated","separateObservation","separateObservation"])
        #expect(allowed.canConfirm)
        scope[sources[0].document] = ["原文修订。"]
        let changed = BrainEvidenceContract(archive,claim:ids[38],permitted:scope)
        #expect(!allowed.revalidate(in:archive,permitted:scope))
        scope[sources[0].document] = nil
        let denied = BrainEvidenceContract(archive,claim:ids[38],permitted:scope)
        #expect(!denied.canConfirm && denied.clauses.first?.alternatives.count == 1)
        let stream = ResearchStream()
        stream.taskKey = task
        stream.topicKey = topic
        stream.start([:],resumed:false)
        stream.readDraft(draft)
        stream.begin(1,stage:"核验原文和推论",detail:"不会暴露的提示词")
        let waiting = try #require(stream.event)
        stream.end(1)
        stream.restored = draft
        stream.start([:],resumed:true)
        stream.stop()
        let resumed = try #require(stream.event)
        #expect(waiting.task == resumed.task && resumed.latest == edition.parent)
        func measurement(_ name:String,_ metric:String) -> SparkBrain.Measurement {
            .init(origin:name,sample:name,subject:"周期",period:"季度",baseline:"旧工序",metric:metric,unit:"小时",value:"8")
        }
        let boundary = try #require(measurement("B","全程").compare(to:measurement("A","单步")))
        #expect(boundary == .boundary)
        let sample = Example(schema:1,waiting:waiting,resumed:resumed,edition:edition,
                             allowed:allowed,changed:changed,denied:denied,boundary:boundary)
        // The fixture fixes wall time. All other fields must be identical across runs.
        let encoded = try encoder.encode(sample)
        var value = String(decoding:encoded,as:UTF8.self)
        value = value.replacing(/"sinceMS"\s*:\s*[0-9]+/, with: #""sinceMS" : 1700000000000"#)
        #expect(!value.contains("八小时") && !value.contains("提示词"))
        let data = Data((value + "\n").utf8)
        if let dir = ProcessInfo.processInfo.environment["SPARK_BRAIN_CONTRACT_FIXTURES"] {
            try data.write(to: URL(fileURLWithPath:dir).appending(path:"brain-v1.json"))
        } else {
            var root = URL(fileURLWithPath:#filePath)
            for _ in 0..<6 { root.deleteLastPathComponent() }
            let file = root.appending(path:"contracts/schemas/brain/brain-v1.json")
            let stored = try JSONDecoder().decode(Example.self,from:Data(contentsOf:file))
            #expect(try JSONDecoder().decode(Example.self,from:data) == stored)
        }
    }
}
