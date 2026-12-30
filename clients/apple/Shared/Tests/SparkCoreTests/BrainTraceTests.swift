import Foundation
import Testing
@testable import SparkCore

struct BrainTraceTests {
    @Test func untrustedMentionsAreNotPassages() throws {
        let c = try ResearchCorpus([.init(title:"题",paragraphs:["甲乙丙丁","戊己庚辛","壬癸🌎","没有出现"])])
        let byID = Dictionary(uniqueKeysWithValues:c.batches.flatMap{$0}.map{($0.id,$0)})
        let window = ResearchTrace.Window(try #require(byID[3]))
        #expect(window.quote(["甲乙丙丁","戊己庚辛","壬癸🌎","没有出现"]) == "壬癸🌎")
        #expect(window.quote(["甲乙丙丁","戊己庚辛","壬癸🌏"]) == nil)
        #expect(window.quote([]) == nil)
        let context = byID[1]!.citation+"\n"+byID[2]!.citation.dropLast(2)+"\n[E3] 只提编号"
        let delivery = ResearchTrace.Delivery(stage:"审阅",target:"第1章",context:context,passages:byID)
        #expect(delivery.inclusion(1) == .full)
        #expect(delivery.inclusion(2) == .partial)
        #expect(delivery.inclusion(3) == .reference)
        #expect(delivery.inclusion(4) == .absent)
    }
    @Test func traceSeparatesPermissionsRankingAndModelLoss() throws {
        let lane = ["beforeMerge","ranked","shown","nominated","accepted"]
        let sel = ResearchTrace.Selection(rounds:[.init(route:"反证",lanes:[lane],displayed:Array(lane.suffix(3)),proposed:Array(lane.suffix(2)),open:[1])], questions:["是否可复现"],selected:["accepted"],stop:"轮次")
        #expect(sel.fate(id:"accepted",permitted:false,indexed:true) == .restricted)
        #expect(sel.fate(id:"other",permitted:true,indexed:false) == .unreadable)
        #expect(sel.fate(id:"other",permitted:true,indexed:true) == .missed)
        #expect(sel.fate(id:"ranked",permitted:true,indexed:true) == .rankedOut)
        #expect(sel.fate(id:"shown",permitted:true,indexed:true) == .declined)
        #expect(sel.fate(id:"nominated",permitted:true,indexed:true) == .superseded)
        #expect(sel.fate(id:"accepted",permitted:true,indexed:true) == .selected)
        let data = try JSONEncoder().encode(sel)
        #expect(!String(decoding:data,as:UTF8.self).contains("beforeMerge"))
        #expect(try JSONDecoder().decode(ResearchTrace.Selection.self,from:data) == sel)
    }
}
