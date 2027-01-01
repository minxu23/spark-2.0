import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainStreamTests {
    let fixture = ResearchVersionsTests()
    let team = ResearchVersionsTests.team

    @Test func publishesOnlyAfterFinalAndKeepsInitialEvidence() async throws {
        let engine = try fixture.engine()
        let stream = engine.stream
        let result = try await engine.runTeam(team, send:{ _,r in
            #expect(stream.result == nil)
            if r.stage == .read { #expect(stream.passages.count == 3) }
            if r.stage == .write {
                #expect(stream.plan.count == 2 && !stream.counter.isEmpty && !stream.findings.isEmpty)
                if r.context.contains("本章：证据") { #expect(stream.chapters.count == 1) }
            }
            if r.stage == .summary && stream.draft == nil { #expect(stream.chapters.count == 2) }
            if r.stage == .review { #expect(stream.phase == .review && stream.draft?.lead.count == 2) }
            if r.stage == .recheck {
                #expect(stream.changes.first?.outcome == .proposed)
                #expect(stream.changes.first?.evidenceOnly == true)
            }
            if r.stage == .crossCheck { #expect(stream.phase == .finalCheck) }
            return try fixture.reply(r)
        })
        #expect(stream.phase == .finished && stream.result?.status == .published)
        let timings = try #require(engine.trace.milestones)
        let checkpoints = [timings.firstNotesMS,timings.firstChapterMS,timings.draftMS,timings.completedMS].compactMap { $0 }
        #expect(!timings.resumed && checkpoints.count == 4 && checkpoints == checkpoints.sorted())
        #expect(engine.trace.deliveries.allSatisfy { $0.responseMS != nil })
        #expect(stream.draft?.items.first?.evidence == [1])
        #expect(stream.result?.items.first?.evidence == [1,2])
        #expect(stream.reviewed == ["C1.1","C2.1"])
        let journal = try #require(result.versions)
        let stored = try JSONDecoder().decode(ResearchVersions.self,from:JSONEncoder().encode(journal))
        #expect(stored.changes.first?.after?.evidence == [1,2])
        #expect(stored.changes.first?.outcome == .adopted)
        #expect(stored.changes.first?.reason.contains("补证") == true)
    }

    @Test func failureAtDifferentStagesRetainsOnlyValidatedResults() async throws {
        for stage in [ResearchPipeline.Stage.write,.review,.recheck,.crossCheck] {
            let dir = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:dir) }
            let original = try fixture.engine()
            do {
                _ = try await original.runTeam(team,directory:dir,send:{ _,r in
                    if r.stage == stage && (stage != .write || !original.stream.chapters.isEmpty) {
                        throw URLError(.timedOut)
                    }
                    return try fixture.reply(r)
                })
                Issue.record("预期暂停")
            } catch is URLError {}
            let next = try fixture.engine()
            let restored = try await next.readCheckpoint(team,directory:dir)
            let s = try #require(restored)
            #expect(next.calls == original.calls && s.milestones.resumed)
            let event = try #require(s.event)
            #expect(event.task == original.stream.event?.task && event.needsNewAuthorization)
            let again = try fixture.engine()
            let repeated = try await again.readCheckpoint(team,directory:dir)
            #expect(repeated?.event?.task == event.task && repeated?.event?.latest == event.latest)
            #expect(event.latest == original.stream.event?.latest)
            #expect(s.phase == .paused && s.result == nil)
            if stage == .write { #expect(s.chapters.count == 1 && s.draft == nil) }
            else { #expect(s.draft?.status == .draft) }
            if stage == .recheck { #expect(s.changes.first?.outcome == .proposed) }
            let wrong = try fixture.engine(new:true)
            let missing = try await wrong.readCheckpoint(team,directory:dir)
            #expect(missing == nil)
            let result = try await next.runTeam(team,directory:dir, send:{ _,r in
                #expect(r.stage != .read && r.stage != .challenge)
                return try fixture.reply(r)
            })
            #expect(result.versions?.current?.status == .published)
        }
    }

    @Test func noApprovalAfterHoldAndFailedClaimNotMarkedAdopted() async throws {
        for pass in [true,false] {
            let e = try fixture.engine()
            _ = try await e.runTeam(team,send:{ _,r in
                if r.stage == .crossCheck && !pass { return #"{"status":"hold","reason":"待核","chapters":[]}"# }
                return try fixture.reply(r,blocked:true)
            })
            #expect(e.stream.result?.status == (pass ? .partial : .draft))
            #expect(e.stream.changes.first?.outcome == .withheld)
            #expect(!e.stream.pending.isEmpty)
        }
    }

    @Test func parallelReadersKeepInputsAndProofIdentical() async throws {
        var baseline = Set<ResearchPipeline.Request>()
        var markdown = ""
        for overlap in [false,true] {
            let e = try fixture.engine()
            var inFlight = 0, peak = 0
            var requests = Set<ResearchPipeline.Request>()
            let start = ContinuousClock.now
            let report = try await e.runTeam(team,parallelReading:overlap,send:{ _,r in
                requests.insert(r)
                inFlight += 1
                defer { inFlight -= 1 }
                peak = max(peak,inFlight)
                if r.stage == .read || r.stage == .challenge {
                    try await Task.sleep(for:.milliseconds(r.stage == .read ? 130 : 100))
                }
                return try fixture.reply(r)
            })
            print("TwoReaderFixture overlap=\(overlap) calls=\(e.calls) elapsed=\(start.duration(to:.now))")
            #expect(peak == (overlap ? 2 : 1))
            #expect(e.trace.deliveries.allSatisfy { $0.answered == true })
            if !overlap { baseline = requests; markdown = report.markdown }
            else { #expect(baseline == requests && markdown == report.markdown) }
        }
    }

    @Test func sameModelOrReserveDoesNotOverlapAndHonorsBudget() async throws {
        for reserve in [true,false] {
            let t = ResearchPipeline.Team(research:"r",author:"w",critic:reserve ? "c" : "r",editor:"e",reserve:reserve ? "backup" : nil)
            let e = try fixture.engine(limit:2)
            var active = false
            do {
                _ = try await e.runTeam(t,parallelReading:true,send:{ _,r in
                    #expect(!active)
                    active = true
                    defer { active = false }
                    await Task.yield()
                    return try fixture.reply(r)
                })
                Issue.record("超过上限仍继续")
            } catch is ResearchFailure { #expect(e.calls == 2 && e.stream.phase == .paused) }
        }
    }

    @Test func groupedCombinedRequiresBothChallengeAndOriginalPerClause() async throws {
        let p = ResearchPipeline.ReviewPolicy.groupedCombined
        #expect(p.challenges && p.atomicChecks)
        let e = ResearchPipeline(question:"进展",corpus:try fixture.engine().corpus,limit:40,chapterLimit:2,tracking:true,policy:p)
        var sawBlind = false, checked = Set<String>()
        _ = try await e.runTeam(team,send:{ _,r in
            if r.prompt.contains("逐段质疑提纲") { sawBlind = true; return "[]" }
            if r.prompt.contains("对每项判断逐分句独立核查") {
                var rows = [String]()
                if r.context.contains("C2.1") {
                    checked.insert("C2.1")
                    rows.append(#"{"claim":"C2.1","part":1,"verdict":"pass","reason":"存在限制","evidence":3,"basis":"尚缺少对照"}"#)
                }
                if r.context.contains("C1.1") {
                    checked.insert("C1.1")
                    rows.append(#"{"claim":"C1.1","part":1,"verdict":"pass","reason":"已补足","evidence":2,"basis":"发布日期为周五"}"#)
                }
                return "["+rows.joined(separator:",")+"]"
            }
            return try fixture.reply(r)
        })
        #expect(sawBlind && checked == ["C1.1","C2.1"])
        #expect(e.stream.result?.status == .published)
    }

    @Test func changedContextAndMovedParagraphNeverNarrow() throws {
        let old = ["前提","旧判断","尾注"]
        let source = ResearchEvidence.Source(id:"a",carrier:nil,paragraphs:old)
        let graph = try ResearchEvidence(corpus:.init([.init(title:"实验",paragraphs:old)]),sources:[source],
            claims:[.init(id:"C1",chapter:"一",paragraph:"【事实】旧判断 [E2]",pending:false)])
        func single(_ list:[String]) -> String? { graph.singleCorrection(list,document:source.document,targets:graph.anchors) }
        #expect(single(["前提","新判断","尾注"]) == "新判断")
        #expect(single(["前提","序言","新判断","尾注"]) == nil)
        #expect(single(["证据","前提","尾注"]) == nil)
        #expect(single(["前提","新判断","关键反例"]) == nil)
    }
}

extension BrainStreamTests {
    @Test func failedBlindReaderCancelsTheOtherLaneAndNeverWrites() async throws {
        let e = try fixture.engine()
        var began = false, cancelled = false
        do {
            _ = try await e.runTeam(team,parallelReading:true,send:{ _,r in
                if r.stage == .challenge {
                    while !began { try Task.checkCancellation(); await Task.yield() }
                    throw URLError(.timedOut)
                }
                if r.stage == .read {
                    began = true
                    do { try await Task.sleep(for:.seconds(1)) }
                    catch { cancelled = true; throw error }
                }
                return try fixture.reply(r)
            })
            Issue.record("未停止")
        } catch is URLError {}
        #expect(cancelled && e.calls == 2 && e.stream.phase == .paused)
        #expect(e.stream.draft == nil && e.stream.result == nil)
    }

    @Test func onlyAnsweredLaneGetsCreditWhenOtherReaderFails() async throws {
        let e = try fixture.engine()
        do {
            _ = try await e.runTeam(team,parallelReading:true,send:{ _,r in
                if r.stage == .challenge {
                    while e.stream.findings.isEmpty { try Task.checkCancellation(); await Task.yield() }
                    throw URLError(.timedOut)
                }
                return try fixture.reply(r)
            })
            Issue.record("未停止")
        } catch is URLError {}
        let complete = e.trace.deliveries.filter { $0.answered == true }
        #expect(complete.map(\.stage) == [ResearchPipeline.Stage.read.rawValue])
        #expect(e.calls == 2)
        #expect(!e.stream.findings.isEmpty && e.stream.counter.isEmpty)
        let final = try await e.runTeam(team,parallelReading:true,send:{ _,r in
            #expect(r.stage != .read)
            return try fixture.reply(r)
        })
        #expect(final.versions?.current?.status == .published)
    }
}
