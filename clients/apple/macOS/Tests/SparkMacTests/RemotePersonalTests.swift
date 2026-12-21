import Foundation
import Testing
@testable import SparkMac

struct RemotePersonalTests {
    private func sample(_ version: Int, index: Int = 1) -> PersonalReader {
        PersonalReader(kind:"job",id:"j",body:"甲\n\n乙",summary:"摘要",section:"body",
                       rev:3,version:version,paragraph:index,marks:[
                        .init(section:"summary",paragraph:0,note:""),
                        .init(section:"body",paragraph:1,note:"核对")
                       ])
    }

    @Test func progressKeepsBothSectionsAndChecksReceipt() throws {
        let item = sample(4)
        #expect(item.matches(.init(kind:"job",id:"j",rev:3)))
        #expect(!item.matches(.init(kind:"job",id:"j",rev:4)))
        #expect(!sample(4,index:2).matches(.init(kind:"job",id:"j",rev:3)))
        let payload = item.payload("summary",0)
        let marks = try #require(payload["marks"] as? [[String:Any]])
        #expect(marks.count == 2)
        #expect(marks[0]["section"] as? String == "summary")
        #expect(marks[0]["note"] as? String == "")
        #expect(marks[1]["note"] as? String == "核对")
        #expect(payload["version"] as? Int == 4)
        #expect(sample(5).confirms(item,"body",1))
        #expect(!sample(6).confirms(item,"body",1))
        #expect(!sample(5).confirms(item,"summary",0))
    }

    @Test func retriesOnlyLocallyEditedFields() {
        let base = PersonalFields(starred:false,remark:"旧")
        let local = PersonalFields(starred:true,remark:"旧",tags:["甲","乙"])
        let remote = PersonalFields(starred:false,later:true,read:true,remark:"新")
        let next = local.rebased(from:base,onto:remote)
        #expect(next.remark == "新")
        #expect(next.later == true && next.read == true)
        #expect(next.changes(from:remote).keys.sorted() == ["starred","tags"])
        #expect(!PersonalFields(tags:["甲","甲"]).valid)
        #expect(!PersonalFields(remark:String(repeating:"甲",count:4001)).valid)
    }

    @Test func rejectsAccountChangeRevocationAndUnknownVersion() throws {
        let data = Data("""
        {"version":1,"workspace":"w","service":"team","member":"a","role":"member",
        "paired":false,"episode":false,"remaining":0,
        "continuity":{"version":1,"review":false,"recent":true,"handoff":true,"personal":true}}
        """.utf8)
        let original = try JSONDecoder().decode(ServiceConnection.Info.self,from:data)
        func accepts(_ member: String, _ version: Int, _ enabled: Bool) -> Bool {
            PersonalAccess(version:1,workspace:"w",member:member,service:"team",role:"member",
                           paired:false,continuity:.init(version:version,personal:enabled)).accepts(original)
        }
        #expect(accepts("a",1,true))
        #expect(!accepts("b",1,true))
        #expect(!accepts("a",2,true))
        #expect(!accepts("a",1,false))
    }

    @Test func oldRevisionKeepsFieldsWithoutRestoringPositions() throws {
        let data = Data("""
        {"version":7,"sourceRev":1,"fields":{"starred":true,"remark":"保留","tags":["甲"],
        "positions":{"old":{"rev":1,"section":"summary","paragraph":99}}}}
        """.utf8)
        let state = try JSONDecoder().decode(PersonalStateReply.self,from:data)
        #expect(state.version == 7)
        #expect(state.fields == PersonalFields(starred:true,remark:"保留",tags:["甲"]))
    }
}
