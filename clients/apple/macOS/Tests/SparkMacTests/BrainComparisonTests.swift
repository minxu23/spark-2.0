import Foundation
import CryptoKit
import SparkCore
import Testing
@testable import SparkMac

/// Offline integration driver. No network or account access. An explicitly
/// started broker can service file requests under the isolated experiment root.
struct BrainComparisonTests {
    private struct Row:Codable {
        let id,title:String
        let windows:[ResearchIndex.Passage]
        let assessment:ResearchRetrieval.Appraisal
        let round:Int
    }
    private struct Trial:Sendable {
        private struct Resume:Decodable {
            let last:Int
            let response:Bool
        }
        let folder:URL
        private func recovery() throws -> Resume? {
            let info = folder.appending(path:"recover.json")
            guard FileManager.default.fileExists(atPath:info.path) else { return nil }
            return try JSONDecoder().decode(Resume.self,from:Data(contentsOf:info))
        }

        private func original(_ key:String) -> URL {
            folder.deletingLastPathComponent().appending(path:"interrupt").appending(path:folder.lastPathComponent).appending(path:key)
        }
        let question:String
        let policy:ResearchPipeline.ReviewPolicy
        func save<T:Encodable>(_ value:T,_ file:String) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
            try encoder.encode(value).write(to:folder.appending(path:file+".json"),options:.atomic)
        }
        func request(_ id:String, _ stage:String, _ prompt:String, _ context:String) async throws -> String {
            guard !FileManager.default.fileExists(atPath:folder.deletingLastPathComponent().appending(path:"halt").path)
                else { throw ResearchFailure("已暂停调用") }
            let base = folder.appending(path:id)
            let data = try JSONEncoder().encode([stage,prompt,context])
            if let info = try recovery(), id == "R\(info.last+1)" {
                let previous = "R\(info.last)"
                guard try Data(contentsOf:original(previous+".in")) == data else {
                    throw ResearchFailure("恢复时原始请求发生变化，未重复发送。")
                }
                if info.response {
                    guard try Data(contentsOf:original(previous+".usage")) == Data(contentsOf:folder.appending(path:previous+".usage")) else {
                        throw ResearchFailure("恢复时回执发生变化。")
                    }
                    return try String(contentsOf:original(previous+".out"),encoding:.utf8)
                }
            }
            let input = base.appendingPathExtension("in")
            if FileManager.default.fileExists(atPath:input.path) {
                guard try Data(contentsOf:input) == data else { throw ResearchFailure("请求已变化") }
            } else { try data.write(to:input,options:.atomic) }
            // Queue time is shared by all six studies. Never let a delayed
            // upstream turn consume another study's per-request allowance.
            for _ in 0..<72000 {
                try Task.checkCancellation()
                if let reply = try? String(contentsOf:base.appendingPathExtension("out"),encoding:.utf8) { return reply }
                if FileManager.default.fileExists(atPath:base.appendingPathExtension("failed").path) ||
                    FileManager.default.fileExists(atPath:folder.deletingLastPathComponent().appending(path:"halt").path) {
                    throw ResearchFailure("模型未返回可用结果，保留断点")
                }
                try await Task.sleep(for:.milliseconds(300))
            }
            throw ResearchFailure("等待模型超时")
        }

        actor Planner {
            var calls = 0
            let trial:Trial
            init(_ trial:Trial) { self.trial = trial }
            func ask(_ prompt:String,_ context:String) async throws -> String {
                calls += 1
                guard calls <= 24 else { throw ResearchFailure("选材调用已达上限") }
                return try await trial.request("S\(calls)","",prompt,context)
            }
        }

        func run(_ index:ResearchIndex, allowed:Set<String>) async throws {
            let started = Date()
            if try recovery() != nil {
                let saved = try Data(contentsOf:original("rows.json"))
                guard try Data(contentsOf:folder.appending(path:"rows.json")) == saved else {
                    throw ResearchFailure("已选原段发生变化。")
                }
                let rows = try JSONDecoder().decode([Row].self,from:saved)
                guard !rows.isEmpty, rows.allSatisfy({ row in
                    row.id.hasPrefix("local:") && allowed.contains(String(row.id.dropFirst(6)))
                }) else { throw LibraryIssue.changed }
                try await publish(rows)
                try save(-started.timeIntervalSinceNow,"resumedSeconds")
                return
            }
            let bridge = Planner(self)
            let study = try await ResearchRetrieval.investigate(question,index:index,
                coordinator:{ p,c in try await bridge.ask(p,c) },
                critic:{ p,c in try await bridge.ask(p,c) },questionRoutes:true)
            try save(study.plan,"plan")
            try save(study.rounds,"rounds")
            try save(study.stop,"stop")
            let rows:[Row] = try study.records.map { record in
                let a = record.hit.article
                guard !a.documents.isEmpty, a.documents.allSatisfy({ allowed.contains($0.path) }),
                      !a.hasNotes, a.remark.isEmpty, a.excerpts.isEmpty else { throw LibraryIssue.changed }
                for p in record.windows {
                    guard p.section > 0, p.offset >= 0, p.endSection <= a.sections.count, p.endSection >= p.section,
                          a.sections[(p.section-1)..<p.endSection].joined(separator:"\n\n").dropFirst(p.offset).hasPrefix(p.text)
                    else { throw LibraryIssue.changed }
                }
                return Row(id:a.id,title:a.title,windows:record.windows,assessment:record.assessment,round:record.round)
            }
            try save(rows,"rows")
            try save(-started.timeIntervalSinceNow,"selectionSeconds")
            guard !rows.isEmpty else { throw ResearchFailure("未找到可用原段") }
            try await publish(rows)
            try save(-started.timeIntervalSinceNow,"seconds")
        }

        @MainActor private func publish(_ rows:[Row]) async throws {
            let corpus = try ResearchCorpus(rows.map { row in
                .init(title:row.title,paragraphs:row.windows.map(\.text),
                      assessments:[1:row.assessment.origin.rawValue+" · "+row.assessment.direction.rawValue])
            })
            let model = "gpt-6.2-sol"
            let team = ResearchPipeline.Team(research:model,author:model,critic:model,editor:model)
            let engine = ResearchPipeline(question:question,corpus:corpus,limit:120,chapterLimit:3,tracking:true,policy:policy)
            defer { try? save(engine.trace,"trace") }
            let report = try await engine.runTeam(team,directory:folder.appending(path:"state"),
                identity:folder.lastPathComponent,sourceIDs:rows.map(\.id),send:{ _,req in
                    try await request("R\(engine.calls)",req.stage.rawValue,req.prompt,req.context)
                })
            try save(report.versions,"versions")
            try save(report.claims,"claims")
            try report.versions?.firstDraft?.markdown.write(to:folder.appending(path:"first.md"),atomically:true,encoding:.utf8)
            try report.markdown.write(to:folder.appending(path:"report.md"),atomically:true,encoding:.utf8)
            try report.notebook?.write(to:folder.appending(path:"notebook.md"),atomically:true,encoding:.utf8)
            try save(report.versions?.current?.status.rawValue ?? "待核","status")
        }
    }
    /// Freeze the coordinator's questions. Only recompute the native search lanes,
    /// never call a model or feed the comparison back into any trial.
    private func replay(_ index:ResearchIndex, root:URL, query:String) async throws {
        let seed = try await index.search(query)
        var anchors = [[ResearchIndex.Hit]]()
        for word in query.split(whereSeparator:{ !$0.isASCII || !$0.isLetter })
            where (2...8).contains(word.count) && word.allSatisfy(\.isUppercase) && word != query {
            anchors.append(try await index.search(String(word),limit:72,rerank:32))
        }
        let folder = root.appending(path:"eval")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let sink = Trial(folder:folder,question:query,policy:.baseline)
        for name in ["A1","B1","B2","A2","A3","B3"] {
            let rounds = try JSONDecoder().decode([ResearchRetrieval.Round].self,
                from:Data(contentsOf:root.appending(path:name+"/rounds.json")))
            var base = ResearchRetrieval.Fusion()
            var revised = ResearchRetrieval.Fusion()
            var exposed = [ResearchIndex.Hit]()
            for (n,round) in rounds.enumerated() where round.path != "遗漏复读" {
                var normal = [seed]+anchors
                var expanded = normal
                for q in round.questions {
                    let full = try await index.search(query,terms:q.terms,limit:42,rerank:16)
                    normal.append(full)
                    expanded.append(full)
                    expanded.append(try index.questionTitles(q.terms))
                    if n > 0 {
                        let more = try await index.search(q.terms.joined(separator:" "),limit:36,rerank:12)
                        normal.append(more)
                        expanded.append(more)
                    }
                }
                base.add(normal)
                revised.add(expanded)
                let fresh = normal.map { ResearchRetrieval.Fusion.excluding(exposed,from:$0) }
                let batch = base.batch(fresh,excluding:exposed,limit:24)
                exposed += ResearchRetrieval.Fusion.excluding(exposed,from:batch)
            }
            let original = Set(rounds.flatMap { ($0.routes ?? []).flatMap { $0 } })
            let observed = Set(revised.routes.flatMap { $0.map(\.article.id) })
            try sink.save(["base":Array(Set(base.routes.flatMap { $0.map(\.article.id) })).sorted(),
                           "batch":exposed.map(\.article.id),"withTitles":observed.sorted()],"routes-"+name)
            #expect(original == observed, "候选集漂移，不应据此归因")
        }
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_COMPARISON"] != nil))
    func independentRuns() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_COMPARISON"])
        let root = URL(fileURLWithPath:path).resolvingSymlinksInPath()
        let copy = root.appending(path:"vault").resolvingSymlinksInPath()
        guard root.deletingLastPathComponent().path == URL(fileURLWithPath:"/private/tmp").resolvingSymlinksInPath().path,
              root.lastPathComponent.hasPrefix("spark-six-"), copy.deletingLastPathComponent().path == root.path else {
            throw LibraryIssue.changed
        }
        let allow = try JSONDecoder().decode(Set<String>.self,from:Data(contentsOf:root.appending(path:"allowed.json")))
        let manifest = try JSONDecoder().decode([String:String].self,from:Data(contentsOf:root.appending(path:"manifest.json")))
        for path in allow {
            let url = copy.appending(path:path).resolvingSymlinksInPath()
            guard url.path.hasPrefix(copy.path+"/"), let digest = manifest[path],
                  SHA256.hash(data:try Data(contentsOf:url)).map({String(format:"%02x",$0)}).joined() == digest
            else { throw LibraryIssue.changed }
        }
        let snapshot = try await ResearchIndex.vaultSnapshot(LibraryLocation(copy),excluding:[])
        let pool = snapshot.items.filter { a in
            !a.documents.isEmpty && a.documents.allSatisfy { allow.contains($0.path) } && !a.hasNotes &&
            a.excerpts.isEmpty && a.remark.isEmpty && ReviewPermission.forArticle(a,localLibrary:true) == .modelAllowed &&
            ResearchInspection.access(a) == .normal
        }
        let index = try await ResearchIndex.build(pool,inspection:snapshot.coverage.inspection)
        let audit = Trial(folder:root,question:"面向RSI的Infra",policy:.baseline)
        if ProcessInfo.processInfo.environment["SPARK_COMPARE_REPLAY"] == "1" {
            try await replay(index,root:root,query:audit.question)
            return
        }
        try audit.save(["scanned":snapshot.coverage.scanned,"visible":snapshot.items.count,"eligible":pool.count,
                        "indexed":index.stats.documents,"windows":index.stats.passages],"counts")
        try audit.save(index.segments.flatMap { $0.items.map(\.id) },"indexed")
        await withTaskGroup(of:Void.self) { group in
            for name in ["A1","B1","B2","A2","A3","B3"] {
                let folder = root.appending(path:name)
                let run = Trial(folder:folder,question:audit.question,policy:name.hasPrefix("A") ? .baseline : .propositions)
                group.addTask {
                    do {
                        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                        if FileManager.default.fileExists(atPath:folder.appending(path:"done.json").path) { return }
                        if FileManager.default.fileExists(atPath:folder.appending(path:"failure.json").path) {
                            Issue.record("保留上次失败记录 \(name)")
                            return
                        }
                        try await run.run(index,allowed:allow)
                        try run.save(true,"done")
                    } catch {
                        try? run.save(error.localizedDescription,"failure")
                        Issue.record("实验未完成 \(name)")
                    }
                }
            }
        }
    }
}
