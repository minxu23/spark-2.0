import Foundation
import Testing
@testable import SparkMac

@MainActor struct ContentRelationsTests {
    private let paperID = "51ab2222-0000-4000-8000-000000000001"
    private let talkID = "51ab2222-0000-4000-8000-000000000002"

    private func article(_ path: String, _ kind: String, _ header: String, _ body: String) -> Article {
        let entry = LibraryPreview.Entry(relative: path, date: Date(timeIntervalSince1970: 1), inode: 1)
        return Article.local(entry, text: "---\nkind: \(kind)\n\(header)\n---\n\(body)")
    }

    private func workspace(_ articles: [Article]) throws -> Workspace {
        let location = try LibraryLocation(WorkflowTests().root())
        let preferences = try #require(UserDefaults(suiteName: testSuite("ContentRelationsTests.\(UUID())")))
        return Workspace(local: LocalLibrary(location: location, articles: articles, skipped: 0),
                         defaults: preferences)
    }

    @Test func renamedPaperUsesStableIDWithBidirectionalDeduplication() throws {
        let paper = article("论文/新位置.md", "论文", "spark_id: \(paperID)", "论文正文")
        for field in ["related: '\(paperID)'", "related: [\"\(paperID.uppercased())\", \(paperID), \(talkID)]",
                      "related:\n  - \(paperID) # 论文\n  - \(paperID)"] {
            let talk = article("会议/讨论.md", "会议", "spark_id: \(talkID)\n" + field,
                               "[同一篇](../论文/新位置.md)")
            let graph = try ContentRelations([talk, paper])
            let links = graph.related(to: talk.id)
            #expect(links.map(\.id) == [paper.id])
            #expect(links.first?.reason.contains("显式关联") == true)
            #expect(graph.related(to: paper.id).map(\.id) == [talk.id])
            #expect(graph.related(to: paper.id).first?.reason.contains("对方") == true)
            #expect(links.first?.item.documents.count == 1)
        }
    }

    @Test func groupedMeetingKeepsOneRouteAcrossDraftsAndReferences() throws {
        var talk = article("会议/小结.md", "会议", "spark_id: \(talkID)", "小结")
        let otherID = UUID().uuidString.lowercased()
        let speech = article("会议/整理稿.md", "会议", "spark_id: \(otherID)\nrelated: \(paperID)", "演讲")
        talk.documents += speech.documents
        talk.originals.merge(speech.originals) { first, _ in first }
        talk.sparkID = nil
        let paper = article("论文/实验.md", "论文", "spark_id: \(paperID)\nrelated: [\(otherID), \(talkID)]", "数据")
        let graph = try ContentRelations([paper, talk])
        #expect(graph.related(to: paper.id).map(\.id) == [talk.id])
        #expect(graph.related(to: talk.id).map(\.id) == [paper.id])
        #expect(graph.related(to: paper.id).first?.item.documents.count == 2)
    }

    @Test func ambiguousOrInvalidReferencesDoNotResolveByTitleOrPath() async throws {
        let paper = article("论文/原件.md", "论文", "spark_id: \(paperID)\ntitle: Common Topic", "相同主题")
        let copy = article("论文/副本.md", "论文", "spark_id: \(paperID)", "相同主题")
        let talk = article("会议/讨论.md", "会议", "related: \(paperID)\ntitle: Common Topic", "相同主题")
        let ambiguous = try ContentRelations([paper, copy, talk])
        #expect(ambiguous.related(to: talk.id).isEmpty)
        #expect(ambiguous.suggestions(for: [talk], excluding: [copy.id]).isEmpty)
        let fallback = await PeriodicReview.related(talk, in: [paper], semantic: false)
        #expect(fallback.isEmpty)
        for field in ["related: \(paper.id)", "related: \(talkID)", "related: \(paperID)\nrelated: \(talkID)",
                      "nested:\n  related: \(paperID)", "related: [\(paperID), {bad}]"] {
            let note = article("笔记/讨论.md", "随手记", field, "related: \(paperID)")
            let graph = try ContentRelations([note, paper])
            #expect(graph.related(to: note.id).isEmpty)
        }
    }

    @Test func duplicateDraftIDDoesNotDisableOtherMeetingRelations() throws {
        let uniqueID = "51ab2222-0000-4000-8000-000000000003"
        var talk = article("会议/小结.md", "会议", "spark_id: \(talkID)", "小结")
        let speech = article("会议/整理稿.md", "会议", "spark_id: \(uniqueID)\nrelated: \(paperID)", "演讲")
        talk.documents += speech.documents
        talk.originals.merge(speech.originals) { first, _ in first }
        talk.sparkID = nil
        let duplicate = article("会议/副本.md", "会议", "spark_id: \(talkID)", "重复 ID")
        let ambiguous = article("笔记/重复引用.md", "随手记", "related: \(talkID)", "重复引用")
        let incoming = article("笔记/唯一引用.md", "随手记", "related: \(uniqueID)", "唯一引用")
        let paper = article("论文/实测.md", "论文", "spark_id: \(paperID)", "实测")
        let graph = try ContentRelations([talk, duplicate, ambiguous, incoming, paper])
        #expect(Set(graph.related(to: talk.id).map(\.id)) == [paper.id, incoming.id])
        #expect(graph.related(to: paper.id).map(\.id) == [talk.id])
        #expect(graph.related(to: incoming.id).map(\.id) == [talk.id])
        #expect(graph.related(to: ambiguous.id).isEmpty)
        #expect(graph.related(to: duplicate.id).isEmpty)
    }

    @Test func legacyMatchNeedsUniqueTitleVenueAndYearAndRefreshesAfterRescan() async throws {
        let header = "title: Adaptive Robot Control\nvenue: SynConf\nyear: 2026"
        let talk = article("talk.md", "会议", header, "演讲记录")
        let paper = article("paper.md", "论文", header, "论文原文")
        let copy = article("copy.md", "论文", header, "另一稿")
        let location = try LibraryLocation(WorkflowTests().root())
        let index = ContentRelationIndex()
        let library = LocalLibrary(location: location, articles: [talk, paper], skipped: 0)
        let graph = try await index.graph(for: library)
        #expect(graph.related(to: talk.id).map(\.id) == [paper.id])
        #expect(graph.related(to: paper.id).first?.reason.contains("届次") == true)
        let refreshed = LocalLibrary(location: location, articles: [talk, paper, copy], skipped: 0)
        let ambiguous = try await index.graph(for: refreshed)
        #expect(ambiguous.related(to: talk.id).isEmpty)
        for changed in [header.replacingOccurrences(of: "2026", with: "2025"),
                        header.replacingOccurrences(of: "SynConf", with: "OtherConf"),
                        header + "\nrelated: \(talkID)"] {
            let different = article("different.md", "会议", changed, "另一场")
            let mismatch = try ContentRelations([different, paper])
            #expect(mismatch.related(to: different.id).isEmpty)
        }
    }

    @Test func onlyUniqueLocalDestinationsAndExactScholarlyIdentifiersAreSuggested() throws {
        let paper = article("papers/a b.md", "论文", "doi: 10.1234/Case\narxiv: 2601.01234v2", "研究结果")
        for body in ["[论文](../papers/a%20b.md#results)", "[研究](https://doi.org/10.1234/case)",
                     "[预印本](https://arxiv.org/pdf/2601.01234v2.pdf)"] {
            let talk = article("talks/t.md", "会议", "", body)
            let graph = try ContentRelations([talk, paper])
            #expect(graph.related(to: talk.id).map(\.id) == [paper.id])
            #expect(graph.related(to: paper.id).first?.reason.contains("本机建议") == true)
        }
        let wrong = article("talks/x.md", "会议", "", """
            [其他版本](https://arxiv.org/abs/2601.01234v1)
            [错误域名](https://doi.org.invalid/10.1234/case)
            [越界](../../papers/a%20b.md)
            \u{60}[代码](../papers/a%20b.md)\u{60}
            """)
        let other = article("papers/other.md", "论文", "doi: 10.1234/case", "另一个版本")
        let meeting = article("talks/s.md", "会议", "doi: 10.1234/case", "讨论")
        let unique = try ContentRelations([meeting, paper])
        #expect(unique.related(to: meeting.id).map(\.id) == [paper.id])
        let graph = try ContentRelations([paper, other, wrong, meeting])
        #expect(graph.related(to: wrong.id).isEmpty)
        #expect(graph.related(to: meeting.id).isEmpty)
    }

    @Test func arxivReferencesUseExactVersionOrUnambiguousUnversionedMatch() throws {
        let base = "2601.01234"
        let unversioned = article("papers/base.md", "论文", "arxiv: \(base)", "未标版本")
        let v1 = article("papers/v1.md", "论文", "arxiv: \(base)v1", "第一版")
        let v2 = article("papers/v2.md", "论文",
                         "arxiv_id: \(base)v2\nurl: https://arxiv.org/abs/\(base)", "第二版")
        let duplicateV2 = article("papers/copy.md", "论文", "arxiv: \(base)v2", "第二版副本")
        let cases: [(String, [Article], Article?)] = [
            (base, [v1], v1),
            (base, [v2], v2),
            (base, [v1, v2], nil),
            (base, [unversioned, v1], nil),
            (base + "v2", [unversioned], unversioned),
            (base + "v2", [v1], nil),
            (base + "v2", [unversioned, v1], nil),
            (base + "v2", [unversioned, v1, v2], v2),
            (base + "v2", [v2, duplicateV2], nil),
            (base + "v3", [v2], nil),
        ]
        for (key, candidates, expected) in cases {
            let metadata = article("talks/meta.md", "会议", "arxiv: \(key)", "讨论")
            let body = article("talks/body.md", "会议", "", "[论文](https://arxiv.org/pdf/\(key).pdf)")
            for talk in [metadata, body] {
                let graph = try ContentRelations([talk] + candidates)
                #expect(graph.related(to: talk.id).map(\.id) == (expected.map { [$0.id] } ?? []))
                for candidate in candidates {
                    #expect(graph.related(to: candidate.id).map(\.id) == (candidate.id == expected?.id ? [talk.id] : []))
                }
            }
        }
    }

    @Test func localAnswerUsesRelatedEvidenceAndReplaysCitations() async throws {
        let talk = article("talk.md", "会议", "related: \(paperID)", "Quasar discussion")
        let paper = article("paper.md", "论文", "spark_id: \(paperID)\nrelated: \(talkID)", "Independent measurement")
        let secondHop = article("other.md", "信息", "spark_id: \(talkID)", "Excluded evidence")
        let ws = try workspace([talk, paper, secondHop])
        ws.selection = [talk.id]
        var references = [String: EvidenceAnchor]()
        var reasons = [String: String]()
        let answer = try await ReviewAgent.answer("Quasar", workspace: ws, discoveries: { reasons = $0 },
            references: { references = $0 }, progress: { _ in }) { _, context in
            if context.isEmpty { return "Quasar" }
            #expect(context.contains("[2] Independent measurement"))
            #expect(context.contains("显式关联"))
            #expect(!context.contains("Excluded evidence"))
            return "讨论 [1]，实测数据 [2]"
        }
        #expect(answer.1.map(\.id) == [talk.id, paper.id])
        #expect(ws.selection == [talk.id])
        let turn = ReviewTurn(text: answer.0, sources: answer.1.map(\.id), references: references, relationReasons: reasons)
        let saved = try JSONDecoder().decode(ReviewTurn.self, from: JSONEncoder().encode(turn))
        #expect(saved.relationReasons?[paper.id]?.contains(talk.title) == true)
        let citation = try #require(saved.citations(1).first?.1?.locate(in: paper))
        ws.go(.review)
        ws.cite(paper, citation)
        #expect(ws.selected?.id == paper.id)
        #expect(ws.pendingCitation?.text == "Independent measurement")
        ws.back()
        #expect(ws.route.space == .review && ws.selected == nil)
        let report = ReviewReport.draft(answer.1, workspace: ws, turn: saved, path: "reports/test.md")
        #expect(report.contains("[2] [打开原文](<../paper.md>)"))
    }

    @Test func localRetrievalHonorsVisibilityLimitsAndExplicitScope() async throws {
        let ids = (0..<6).map { _ in UUID().uuidString.lowercased() }
        let talk = article("seed.md", "会议", "related: [\(ids.joined(separator: ", "))]", "Quasar")
        let papers = ids.enumerated().map { index, id in
            article(index == 0 ? "保险箱/secret.md" : "paper\(index).md", "论文", "spark_id: \(id)", "Measurement \(index)")
        }
        let ws = try workspace([talk] + papers)
        let jobs = try #require(ws.jobs)
        jobs.organization.entries[papers[1].id] = .init(folded: true)
        let full = try await ReviewAgent.retrieve("Quasar", workspace: ws, selected: [], discover: true, includeSelection: false)
        #expect(full.items.count == 3)
        #expect(full.reasons.count == 2)
        #expect(Set(full.items.map(\.id)).isDisjoint(with: [papers[0].id, papers[1].id]))
        let onlyRelated = try await ReviewAgent.retrieve("Measurement", workspace: ws, selected: [talk],
                                                         discover: true, includeSelection: false)
        #expect(onlyRelated.items.count == 2 && onlyRelated.reasons.count == 2)
        let scoped = try await ReviewAgent.retrieve("Measurement", workspace: ws, selected: [talk],
                                                    discover: false, includeSelection: false)
        #expect(scoped.items.isEmpty)
        for provider in [ModelService.local, .router] {
            jobs.provider = provider
            let answer = try await ReviewAgent.answer("Quasar", workspace: ws, selection: [talk],
                discoverLocally: provider == .local ? nil : true, progress: { _ in }) { _, context in
                #expect(!context.contains("Measurement"))
                return context.isEmpty ? "Quasar" : "仅选材 [1]"
            }
            #expect(answer.1.map(\.id) == [talk.id])
        }
    }

    @Test func rescanDuringPlanningStopsBeforeSendingExcerpts() async throws {
        let talk = article("talk.md", "会议", "related: \(paperID)", "Quasar")
        let paper = article("paper.md", "论文", "spark_id: \(paperID)", "Measurement")
        let ws = try workspace([talk, paper])
        ws.selection = [talk.id]
        let location = try #require(ws.local?.location)
        var calls = 0
        do {
            _ = try await ReviewAgent.answer("Quasar", workspace: ws, progress: { _ in }) { _, context in
                calls += 1
                #expect(context.isEmpty)
                ws.reload(LocalLibrary(location: location, articles: [talk], skipped: 0))
                return "Quasar"
            }
            Issue.record("资料库重扫后仍使用了旧的关联资料")
        } catch LibraryIssue.changed {}
        #expect(calls == 1)
    }

    @Test func eightSelectedSourcesKeepTheirSlotsAndOldTurnsDecode() async throws {
        let paper = article("extra.md", "论文", "spark_id: \(paperID)", "更多数据")
        let seeds = (0..<8).map { article("seed\($0).md", "会议", "related: \(paperID)", "Quasar") }
        let ws = try workspace(seeds + [paper])
        let graph = try ContentRelations(ws.articles)
        #expect(graph.suggestions(for: seeds, excluding: []).map(\.id) == [paper.id])
        let result = try await ReviewAgent.retrieve("Quasar", workspace: ws, selected: seeds,
                                                    discover: true, includeSelection: true)
        #expect(Set(result.items.map(\.id)) == Set(seeds.map(\.id)))
        #expect(result.reasons.isEmpty)
        let legacy = Data(#"{"id":"51ab2222-0000-4000-8000-000000000001","text":"历史问答","sources":["seed"]}"#.utf8)
        let turn = try JSONDecoder().decode(ReviewTurn.self, from: legacy)
        #expect(turn.relationReasons == nil)
        #expect(turn.citations(0).first?.0 == "1")
    }
}
