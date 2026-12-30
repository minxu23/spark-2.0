import Foundation
import Testing
@testable import SparkCore

struct BrainReceiptTests {
    typealias Brain = SparkBrain
    let scope = Brain.Scope(space:"study",member:"owner")

    @Test func concurrentReservationsUseOneBudget() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let zone = try #require(TimeZone(secondsFromGMT:0))
        let noon = Date(timeIntervalSince1970:43200)
        @Sendable func run(_ day:Int, _ event:String, _ grant:String = "ok", _ delay:Double = 0) throws -> Int {
            let time = noon.addingTimeInterval(Double(day*86400)+delay)
            let scope = Brain.Scope(space:"study",member:"owner")
            var state = Brain.Tracking(scope:scope)
            state.check("doc",status:.complete,at:time,revision:"ok")
            let card = Brain.Signal(scope:scope,event:event,version:"1",source:"doc",revision:"ok",topic:"topic",
                intent:.change,observed:time,received:time,basis:"表",baseline:"旧",change:"新",uncertainty:"待查",next:"复核")
            let brief = state.preview([card],expected:["doc"],grants:["doc":"ok"],at:time,freshness:60)
            return try Brain.ReceiptStore(folder:dir).claim(brief,using:state,grants:["doc":grant],enabled:true,
                device:"test",executor:"test",at:time,zone:zone,quietStart:22,quietEnd:7,
                allowance:2,cost:1,spacing:60).count
        }
        #expect(try run(0,"a","revoked") == 0)
        let count = try await withThrowingTaskGroup(of:Int.self) { group in
            for _ in 0..<6 { group.addTask { try run(0,"a") } }
            var count = 0
            for try await n in group { count += n }
            return count
        }
        #expect(count == 1)
        #expect(try run(0,"b","ok",45) == 0)
        #expect(try run(0,"b","ok",61) == 1)
        #expect(try run(0,"c","ok",121) == 0)
        #expect(try run(1,"a") == 0)
        #expect(try run(1,"c") == 1)
    }

    @Test func sixDayCoverageAndDiversity() throws {
        var watch = Brain.Tracking(scope:scope)
        watch.follows = ["关注"]
        for day in 1...6 {
            let time = Date(timeIntervalSince1970:Double(day*86400))
            watch.check("source",status:day == 3 ? .offline : .complete,at:time,revision:"v")
            let cards = ["关注","关注","探索"].enumerated().map { i,topic in
                Brain.Signal(scope:scope,event:String(i),version:String(day),source:"source",revision:"v",
                             topic:topic,intent:i==2 ? .explore : .information,observed:time,received:time,
                             basis:"原文",baseline:"上周",change:"新增",uncertainty:"待查",next:"检查")
            }
            let brief = watch.preview(cards,expected:["source"],grants:["source":"v"],at:time,freshness:60,limit:2,ranking:.diverse)
            #expect(!brief.quiet)
            if day == 3 { #expect(brief.cards.isEmpty && brief.incomplete == ["source"]) }
            else { #expect(brief.cards.map(\.topic) == ["关注","探索"]) }
        }
    }
}
