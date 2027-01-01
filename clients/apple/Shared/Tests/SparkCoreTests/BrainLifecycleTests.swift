import Foundation
import Testing
@testable import SparkCore

struct BrainLifecycleTests {
    typealias Brain = SparkBrain
    let scope = Brain.Scope(space:"personal",member:"one")
    let other = Brain.Scope(space:"personal",member:"two")
    let now = Date(timeIntervalSince1970:1_795_045_000)

    @Test(arguments:0...3) func fourModes(_ flags:Int) throws {
        var frame = ResearchDialogue()
        frame.question = "交付变化"
        frame.clarify = flags & 1 != 0
        frame.debate = flags & 2 != 0
        frame.advance()
        if frame.clarify {
            #expect(frame.step == .clarify)
            frame.draft = "包含返工"
            frame = try JSONDecoder().decode(ResearchDialogue.self,from:JSONEncoder().encode(frame))
            #expect(frame.draft == "包含返工")
            frame.advance()
            #expect(frame.brief.contains("包含返工"))
        }
        if frame.debate {
            #expect(frame.step == .debate)
            frame.advance(skip:true)
        }
        #expect(frame.step == .writing)
        let text = "# 稿\n## 摘要\n同等质量\n## 洞见\n### 返工\n抵消\n## 全文\n十小时\n## 引用索引\nE1"
        #expect(ResearchDialogue.Page.insights.text(in:text) == "### 返工\n抵消")
        #expect(ResearchDialogue.Page.body.text(in:text) == "十小时")
    }

    private func signal(_ intent:Brain.Intent, _ version:String = "1", source:String = "a",
                        topic:String = "实验", event:String = "paper", lag:Double = 0,
                        expires:Date? = nil, owner:Brain.Scope? = nil, target:String = "") -> Brain.Signal {
        .init(scope:owner ?? scope,event:event,version:version,source:source,revision:"v",
              topic:topic,intent:intent,observed:now.addingTimeInterval(lag),received:now.addingTimeInterval(lag),
              expires:expires,basis:"原始表格",baseline:"8+2",change:"5+5",uncertainty:"未跨代",next:"复核",target:target)
    }

    @Test func oneEventCanAffectTwoClaims() {
        var tracker = Brain.Tracking(scope:scope)
        tracker.check("a",status:.complete,at:now,revision:"v")
        let cards = ["C1","C2","C1"].map { signal(.challenge,target:$0) }
        let result = tracker.preview(cards,expected:["a"],grants:["a":"v"],at:now,freshness:60)
        #expect(Set(result.cards.map(\.target)) == ["C1","C2"])
        #expect(result.cards.count == 2)
        tracker.mark(cards[0],confirm:true)
        #expect(!tracker.confirmed.contains(cards[1].id))
    }

    @Test func noFalseQuietOrPreviewAndNoLostChallenge() throws {
        var tracking = Brain.Tracking(scope:scope)
        tracking.personal = true
        tracking.less = ["实验"]
        tracking.check("a",status:.complete,at:now,revision:"v")
        tracking.check("b",status:.complete,at:now,revision:"v")
        let challenge = signal(.challenge,lag:-10)
        let stream = [signal(.information,"2",expires:now),signal(.information,lag:1),
                      signal(.information,owner:other),challenge,signal(.information,source:"b",lag:-10)]
        func compare(_ state:Brain.Tracking, _ grants:[String:String]) -> Brain.Tracking.Brief {
            state.preview(stream,expected:["a","b"],grants:grants,at:now,freshness:60,limit:0,ranking:.diverse)
        }
        let grants = ["a":"v","b":"v"]
        let valid = compare(tracking,grants)
        #expect(valid.cards.map(\.id) == [challenge.id])
        #expect(!valid.quiet)
        tracking.mark(challenge)
        #expect(compare(tracking,grants).cards.count == 1)
        tracking.mark(challenge,confirm:true)
        #expect(compare(tracking,grants).cards.isEmpty)
        let obsolete = compare(tracking,["a":"v2"])
        #expect(!obsolete.quiet && obsolete.incomplete == ["a","b"])
        tracking.check("b",status:.offline,at:now.addingTimeInterval(30))
        tracking.check("b",status:.complete,at:now.addingTimeInterval(29),revision:"v")
        #expect(tracking.checks["b"]?.lastSuccess == now)
        tracking.deadlines["反馈期"] = now
        let missed = tracking.preview([],expected:["a","b"],grants:grants,at:now.addingTimeInterval(40),freshness:60)
        #expect(missed.incomplete == ["b"] && missed.due == ["反馈期"] && !missed.quiet)
        tracking.deadlines.removeAll()
        tracking.check("b",status:.complete,at:now.addingTimeInterval(45),revision:"v")
        #expect(tracking.preview([],expected:["a","b"],grants:grants,at:now.addingTimeInterval(50),freshness:60).quiet)
    }

    @Test func quietRequiresTheExactSuccessfulRevisionEvenWithNoCandidates() {
        var state = Brain.Tracking(scope:scope)
        state.check("a",status:.complete,at:now,revision:"old")
        let empty = state.preview([],expected:["a"],grants:["a":"new"],at:now,freshness:10)
        #expect(!empty.quiet && empty.incomplete == ["a"])
        state.check("a",status:.complete,at:now,revision:"new")
        #expect(state.checks["a"]?.status == .failed)
        #expect(!state.preview([],expected:["a"],grants:["a":"new"],at:now,freshness:10).quiet)
    }

    @Test func dryRunBudgetMidnightAndReceipts() throws {
        var tracker = Brain.Tracking(scope:scope)
        tracker.check("a",status:.complete,at:now,revision:"v")
        let all = Brain.Intent.allCases.map { signal($0,event:$0.rawValue) }
        let summary = tracker.preview(all + all,expected:["a"],grants:["a":"v"],at:now,freshness:172800,limit:10)
        #expect(summary.cards.count == 8)
        let zone = try #require(TimeZone(secondsFromGMT:0))
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let midnight = calendar.startOfDay(for:now).addingTimeInterval(86400)
        func run(_ at:Date,_ enabled:Bool,_ device:String,_ remaining:Int) -> [String] {
            tracker.simulate(summary,enabled:enabled,device:device,executor:"Mac",at:at,zone:zone,
                             quietStart:22,quietEnd:7,remaining:remaining,cost:2)
        }
        #expect(run(midnight,true,"Mac",3).isEmpty)
        let noon = midnight.addingTimeInterval(43200)
        #expect(run(noon,false,"Mac",3).isEmpty)
        #expect(run(noon,true,"iPad",3).isEmpty)
        #expect(run(noon,true,"Mac",1).isEmpty)
        #expect(run(noon,true,"Mac",2).count == 8)
        #expect(run(noon,true,"Mac",2).isEmpty)
        var changed = Brain.Tracking(scope:scope)
        changed.check("a",status:.denied,at:noon)
        #expect(changed.simulate(summary,enabled:true,device:"Mac",executor:"Mac",at:noon,zone:zone,
            quietStart:22,quietEnd:7,remaining:10,cost:2).isEmpty)
        var second = Brain.Tracking(scope:other)
        second.mergeReceipts(tracker)
        #expect(second.delivered.isEmpty)
    }

    @Test(arguments:0..<60) func distinguishObservations(_ i:Int) throws {
        let metric = ["完整周期","返工工时","验收耗时","单轮延迟","吞吐","并发数"][i/10]
        let unit = i/10 < 4 ? "时" : "次"
        func m(_ origin:String = "a", _ sample:String = "set", _ value:String = "1",
               period:String = "T",subject:String = "甲",measure:String? = nil) -> Brain.Measurement {
            .init(origin:origin,sample:sample,subject:subject,period:period,baseline:"旧方案",
                  metric:measure ?? metric,unit:unit,value:value)
        }
        let cases:[(Brain.Measurement,Brain.Measurement.Relation?)] = [
            (m("a","set","1.0"),.same),(m("a","set","2"),.correction),
            (m("b","set","2"),.shared),(m("b","other","1.00"),.consistent),
            (m("c","other","2"),.different),(m("d",period:"T+1"),.boundary),
            (m("e",subject:"另一研究"),nil),(m("f",measure:"其他指标"),.boundary),
            (m(" ","other"),.unknown),(m("g"," "),.unknown)]
        let (new,expected) = cases[i%10]
        #expect(new.compare(to:m()) == expected)
    }

    @Test func correctionsSurviveRebuildAndAmbiguityStaysUnknown() throws {
        var subjects = Brain.Subjects()
        subjects.aliases = [.init("RSI",topic:"甲"),.init("rsi",topic:"乙",until:now),.init("反例",topic:"丙")]
        #expect(subjects.topics(for:"a",terms:["rsi"],on:now.addingTimeInterval(-1)).isEmpty)
        #expect(subjects.topics(for:"a",terms:["rsi","反例"],on:now) == ["甲","丙"])
        subjects.corrections["a"] = []
        let copy = try JSONDecoder().decode(Brain.Subjects.self,from:JSONEncoder().encode(subjects))
        #expect(copy.topics(for:"a",terms:["rsi"],on:now).isEmpty)
    }

    @Test func newEvidenceRepeatedSourceAndUserDecision() throws {
        let prior = ["实验周期预计将缩短。"]
        let old = ResearchEvidence.Source(id:"a",carrier:nil,paragraphs:prior)
        let corpus = try ResearchCorpus([.init(title:"研究",paragraphs:prior)])
        let claim = ResearchArchive.Claim(id:"C",chapter:"实验周期",paragraph:"【假设】实验周期缩短 [E1]",pending:false)
        let graph = try ResearchEvidence(corpus:corpus,sources:[old],claims:[claim])
        let note = ResearchArchive(question:"实验周期",markdown:"初始",claims:[claim],baseline:[],
            inputs:.init(ids:["a"],references:[],chapters:1,separate:false,parent:nil,tracking:true),evidence:graph)
        let duplicate = ResearchEvidence.Source(id:"b",carrier:nil,paragraphs:prior)
        #expect(try Brain.proposals(source:duplicate,paragraphs:prior,in:[note]).isEmpty)
        let add = ["其他研究","实验周期没有缩短，返工抵消收益。"]
        let fresh = ResearchEvidence.Source(id:"b",carrier:nil,paragraphs:add)
        let card = try #require(try Brain.proposals(source:fresh,paragraphs:add,in:[note]).first)
        #expect(!card.changedCitation && card.direct == ["C"])
        var decisions = Brain.Decisions(scope:scope,root:note.id)
        #expect(throws:ResearchFailure.self) { try decisions.decide(card,in:scope,permitted:[:],accepting:nil) }
        let permitted = [fresh.document:fresh.revision]
        try decisions.decide(card,in:scope,permitted:permitted,accepting:nil,reason:"适用对象不同")
        #expect(decisions.entries.last?.reason == "适用对象不同")
        #expect(decisions.active == note.id)
        #expect(throws:ResearchFailure.self) { try decisions.decide(card,in:scope,permitted:permitted,accepting:nil) }
        #expect(note.markdown == "初始")
    }
}
