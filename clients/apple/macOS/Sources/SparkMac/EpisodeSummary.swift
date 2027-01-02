import Foundation
import SparkIngestion
import SparkMobile

extension EpisodeWriter {
    static func pendingSummary(_ original:String) -> Bool {
        guard original.hasPrefix("---\n"),let end=original.range(of:"\n---\n") else {return false}
        let header=original[..<end.lowerBound].split(separator:"\n")
        return header.filter{$0.hasPrefix("spark_summary:")} == ["spark_summary: pending"]
            && header.filter{$0.hasPrefix("spark_subtitles:")} == ["spark_subtitles: true"]
            && !header.contains(where:{$0.hasPrefix("spark_edition:")})
    }

    static func summaryFailure(_ error:Error) -> String {
        if let failure=error as? LibraryWriter.Failure {return failure.localizedDescription}
        if let truncated=error as? ModelConnection.Truncated {return truncated.localizedDescription}
        if error is DecodingError {return "节目小结格式不完整，请继续整理。"}
        if error is URLError {return "模型连接失败，请检查服务或网络。"}
        return "未能完成节目整理，请检查稿件是否有改动。"
    }

    static func completeSummary(library:LocalLibrary,path:String,original:String,model:String,
        progress:@escaping @MainActor @Sendable (String)->Void = {_ in},
        translationRoot:URL? = nil, approvedCloud:ModelConnection? = nil,
        podcastPrompt:(@Sendable (String,String) async throws -> String)? = nil,
        speakerAsk: EpisodeSpeakers.Ask? = nil,
        checkPodcastWrite: @MainActor @Sendable () throws -> Void = {},
        generate:@Sendable (EpisodeNotes,String,@MainActor @Sendable (String)->Void) async throws -> String? = {
            try await $0.localSummary(model:$1,progress:$2)
        }) async throws {
        let draft = try EpisodeDraft(original).withoutTranslations
        try Task.checkCancellation()
        guard try Data(LibraryWriter.latest(library.location,path:path).utf8) == Data(original.utf8) else {
            throw LibraryWriter.Conflict()
        }
        let transcript = draft.transcript
        let notes=EpisodeNotes(transcript)
        guard !library.articles.contains(where: {
            $0.originals[path] != nil && ($0.legacyEntry != nil || $0.documents.count > 1)
        }) else {
            throw LibraryWriter.Failure("这期节目包含独立稿件，请在阅读器中切换原有稿件。")
        }
        if ["播客","会议"].contains(where: { draft.header.contains("kind: \"" + $0 + "\"") || library.records[path]?.article.kind == $0 }) {
            try await checkPodcastWrite()
            let edition = try PodcastEdition(body:transcript)
            if let approvedCloud {
                guard approvedCloud.provider != .local, approvedCloud.podcast, !approvedCloud.model.isEmpty else {
                    throw LibraryWriter.Failure("请检查节目整理模型。")
                }
                try draft.requireUnchangedTranscript()
            }
            // Edited titles are not covered by the consent check for sending caption text.
            let localTitle = approvedCloud == nil && podcastPrompt == nil ? draft.titleHint : ""
            let selectedModel = (approvedCloud?.description ?? model) +
                (localTitle.isEmpty ? "" : "/title-v2/" + LibraryWriter.hash(localTitle))
            let store = translationRoot.map {
                TranslationStore(root:$0,location:library.location,path:path,model:PodcastEdition.version + "/" + selectedModel,parts:edition.source)
            }
            let chapters = translationRoot.map {
                TranslationStore(root:$0,location:library.location,path:path,
                    model:PodcastEdition.version + "/chapters/" + selectedModel,parts:PodcastEdition.chunks(edition.source))
            }
            func assemble(_ prompt:PodcastEdition.Prompt) async throws -> String {
                let translations = try await edition.translations(store:store,progress:progress,using:prompt)
                let (overview,sections) = try await edition.recap(duration:draft.duration,store:chapters,progress:progress,using:prompt)
                return try edition.document(original:original,overview:overview,sections:sections,translations:translations)
            }
            let updated:String
            let budget = CallBudget.current ?? CallBudget()
            if podcastPrompt != nil || approvedCloud != nil {
                updated = try await CallBudget.$current.withValue(budget) { try await assemble { instruction,part in
                    try Task.checkCancellation()
                    try await checkPodcastWrite()
                    guard try LibraryWriter.latest(library.location,path:path).utf8.elementsEqual(original.utf8)
                    else { throw LibraryWriter.Conflict() }
                    if let podcastPrompt { return try await podcastPrompt(instruction,part) }
                    guard let approvedCloud else { throw LibraryIssue.changed }
                    return try await approvedCloud.generateJSON(instruction,part)
                } }
            } else {
                updated = try await notes.processLocal(model:model,limit:3000,json:true) { generate in
                    try await assemble { instruction, material in
                        try await generate(instruction + localTitle, material)
                    }
                }
            }
            // Only a cloud model is asked who speaks. Without an answer the episode is kept without names,
            // so that what was paid for the translation and the summary is not lost.
            var named = updated
            let ask:EpisodeSpeakers.Ask? = speakerAsk ?? (podcastPrompt != nil ? nil : approvedCloud.map { cloud in
                { prompt,limit,timeout in try await cloud.manuscriptText(prompt,maxTokens:limit,timeout:timeout) }
            })
            if let ask, draft.header.contains("kind: \"播客\"") || library.records[path]?.article.kind == "播客" {
                try await checkPodcastWrite()
                guard try LibraryWriter.latest(library.location,path:path).utf8.elementsEqual(original.utf8)
                else { throw LibraryWriter.Conflict() }
                await progress("正在区分发言人")
                do { named = try await CallBudget.$current.withValue(budget) { try await SpeakerMarks.added(to:updated,ask:ask) } }
                catch { try Task.checkCancellation() }
            }
            try await MainActor.run {
                try Task.checkCancellation()
                try checkPodcastWrite()
                try LibraryWriter.write(library.location,path:path,text:named,expected:original)
            }
            return
        }
        try await checkPodcastWrite()
        let result: String?
        if let approvedCloud {
            try draft.requireUnchangedTranscript()
            result = try await CallBudget.$current.withValue(CallBudget.current ?? CallBudget()) {
                try await ContentProcessing.summarize(notes,target:approvedCloud,approval:approvedCloud,
                    progress:progress,check:{
                        try checkPodcastWrite()
                        guard try LibraryWriter.latest(library.location,path:path).utf8.elementsEqual(original.utf8)
                        else { throw LibraryWriter.Conflict() }
                    })
            }
        } else {
            result = try await generate(notes,model,progress)
        }
        guard let summary=result,!summary.isEmpty else {
            throw LibraryWriter.Failure("请在订阅设置中指定已安装的本机摘要模型。")
        }
        try Task.checkCancellation()
        let tldr=String(decoding:try JSONEncoder().encode(String(summary.prefix(280))),as:UTF8.self)
        let header=draft.header.map { line in
            if line=="spark_summary: pending" {return "spark_summary: complete"}
            if line.hasPrefix("tldr: ") {return "tldr: "+tldr}
            return line
        }.joined(separator:"\n")
        let label = approvedCloud == nil ? "本机模型分段总结" : "云端模型分段总结"
        let updated=header+draft.preface
            + "\n## 内容摘要（\(label)）\n\n"+summary+"\n\n## 原文摘录\n"
            + draft.extracts + "\n## 整理稿\n" + draft.transcript
        try await MainActor.run {
            try Task.checkCancellation()
            try checkPodcastWrite()
            try LibraryWriter.write(library.location,path:path,text:updated,expected:original)
        }
    }
}

extension LibraryJobs {
    func checkPodcastWrite(_ workspace:Workspace, location:LibraryLocation, path:String) throws {
        guard workspace.jobs === self, service.permits(location) else {throw LibraryIssue.changed}
        if let journal = workspace.journal, journal.annotated(path) || !journal.marks(path).isEmpty {
            throw LibraryWriter.Failure("这篇稿件已有本机划线或批注，自动整理会改变标注位置。")
        }
    }

    var episodeModel:String {
        let chosen=summaryModel.trimmingCharacters(in:.whitespacesAndNewlines)
        if !chosen.isEmpty { return chosen }
        let local = savedLocalModel.trimmingCharacters(in:.whitespacesAndNewlines)
        return local.isEmpty ? "qwen3.8:27b-mlx" : local
    }

    /// Several manuscripts whose summary stopped, one after another, each with its own count.
    func retrySummaries(_ rows:[FeedResult],workspace:Workspace,approval:ModelConnection?=nil,
                        podcastPrompt:(@Sendable (String,String) async throws -> String)?=nil) {
        guard !busy, !chain else {return}
        chain=true
        let board=board
        let run=board.begin(title:"继续整理",ceiling:approval.map{CallBudget.notice(episodes:rows.count,target:$0)},items:rows.map{($0.id,$0.title)})
        Task {
            var done=0, outcome=BatchRun.State.done, why:String?
            for row in rows {
                if board.asksPause(run) {outcome = .paused;break}
                // Another model than the one that was agreed to ends the whole of it.
                if let approval, target(.episode) != approval {outcome = .stopped;why="节目整理的模型变了，请重新确认。";break}
                retryRun=run
                retrySummary(row,workspace:workspace,approval:approval,podcastPrompt:podcastPrompt)
                retryRun=nil
                // One that is done or has changed does not start, and the others still do.
                guard let running=task else {continue}
                await running.value
                if running.isCancelled {outcome = .stopped;break}
                if !results.values.contains(where:{ $0.contains { $0.id==row.id && $0.needsSummary==true } }) {done+=1}
            }
            board.finish(run,outcome,note:why)
            chain=false
            if outcome != .done { board.holdAll("上一批暂停或停止了，点继续再开始。") }
            pump()
            importSummary="继续整理\(rows.count)期 · 补齐\(done) · 未完成\(rows.count-done)"
        }
    }

    func retrySummary(_ row:FeedResult,workspace:Workspace,approval:ModelConnection?=nil,
                      podcastPrompt:(@Sendable (String,String) async throws -> String)?=nil,sources:Set<UUID>?=nil) {
        let sources=sources ?? Set(presentedFeeds)
        guard row.needsSummary==true, let library=workspace.local, accepts(library.location),
              let source=subscriptions.first(where:{ feed in
                  sources.contains(feed.id) && results[feed.id]?.contains(where:{$0.id==row.id && $0.path==row.path})==true
              }) else {return}
        func pendingIndex() -> Int? {
            results[source.id]?.firstIndex {
                $0.id == row.id && $0.path == row.path && $0.episodeSparkID == row.episodeSparkID && $0.needsSummary == true
            }
        }
        guard pendingIndex() != nil else {return}
        let role: ModelRole = source.usesEpisodeModel ? .episode : .summary
        let selected = target(role)
        let cloud = selected.provider != .local ? selected : nil
        guard cloud == approval else { importSummary="模型已变化，请重新确认。";return }
        let localModel = selected.model
        busy=true
        importSummary=""
        importProgress="正在核对整理稿"
        let board=board, alone=retryRun == nil, meter=CostMeter()
        let run=retryRun ?? board.begin(title:"继续整理",ceiling:cloud.map{CallBudget.notice(episodes:1,target:$0)},canPause:false,items:[(row.id,row.title)])
        board.start(row.id,of:run,meter:meter)
        let budget=board.budget(row.id,of:run)
        task=Task {
            defer {
                busy=false;importProgress="";task=nil
                if alone {board.finish(run,Task.isCancelled ? .stopped : .done)}
            }
            await CallBudget.$current.withValue(budget) {
            await ModelUsage.$meter.withValue(meter) {
            do {
                guard let article=library.articles.first(where:{$0.originals[row.path] != nil}),
                      let original=article.originals[row.path],
                      row.episodeSparkID.map({MarkdownIdentity(original).id == $0}) ?? true,
                      row.video.map({EpisodeIndex.video(article.meta.episodeURL?.absoluteString ?? "")==$0}) ?? true else {
                    throw LibraryIssue.changed
                }
                try await EpisodeWriter.completeSummary(library:library,path:row.path,original:original,model:localModel,
                    progress:{[self] step in self.importProgress=step;board.step(step,row.id,of:run)},translationRoot:translationRoot,approvedCloud:cloud,
                    podcastPrompt:podcastPrompt,checkPodcastWrite:{
                        guard self.target(role) == selected, self.subscriptions.contains(source),
                              self.results[source.id]?.contains(where: { current in
                                  current.id == row.id && current.path == row.path && current.video == row.video &&
                                  current.episodeSparkID == row.episodeSparkID && current.needsSummary == true
                              }) == true else { throw LibraryIssue.changed }
                        try self.checkPodcastWrite(workspace,location:library.location,path:row.path)
                    })
                guard let i = pendingIndex() else {return}
                results[source.id]?[i].needsSummary=false
                results[source.id]?[i].error=nil
                board.end(row.id,of:run,.done)
                importSummary="已补齐整理稿与小结"
                if let fresh=try? await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library),
                   workspace.jobs === self {workspace.reload(fresh)}
            } catch {
                guard !Task.isCancelled, let i = pendingIndex() else {return}
                results[source.id]?[i].error=EpisodeWriter.summaryFailure(error)
                board.end(row.id,of:run,.failed,reason:EpisodeWriter.summaryFailure(error),
                          kind:["网络","到了确认的次数"].contains(BatchRun.kind(of:error)) ? BatchRun.kind(of:error) : "模型没整理完")
            }
            updateSummary(source)
            }
            }
        }
    }
}
