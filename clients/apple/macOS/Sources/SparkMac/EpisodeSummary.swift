import Foundation
import SparkIngestion

extension EpisodeWriter {
    static func pendingSummary(_ original:String) -> Bool {
        guard original.hasPrefix("---\n"),let end=original.range(of:"\n---\n") else {return false}
        let header=original[..<end.lowerBound].split(separator:"\n")
        return header.contains("spark_summary: pending") && header.contains("spark_subtitles: true")
    }

    static func summaryFailure(_ error:Error) -> String {
        if let failure=error as? LibraryWriter.Failure {return failure.localizedDescription}
        if error is URLError {return "本机模型连接失败，请检查 Ollama。"}
        return "未能更新摘要，请检查稿件是否有改动。"
    }

    static func completeSummary(library:LocalLibrary,path:String,original:String,model:String,
        progress:@escaping @MainActor @Sendable (String)->Void = {_ in},
        generate:@Sendable (EpisodeNotes,String,@MainActor @Sendable (String)->Void) async throws -> String? = {
            try await $0.localSummary(model:$1,progress:$2)
        }) async throws {
        guard pendingSummary(original),let end=original.range(of:"\n---\n"),
              let extract=original.range(of:"\n## 内容摘要（原文摘录）\n"),
              let body=original.range(of:"\n## 整理稿\n"),
              end.upperBound < extract.lowerBound,extract.upperBound < body.lowerBound else {throw LibraryIssue.changed}
        try Task.checkCancellation()
        let notes=EpisodeNotes(String(original[body.upperBound...]))
        guard let summary=try await generate(notes,model,progress),!summary.isEmpty else {
            throw LibraryWriter.Failure("请在订阅设置中指定已安装的本机摘要模型。")
        }
        try Task.checkCancellation()
        let tldr=String(decoding:try JSONEncoder().encode(String(summary.prefix(280))),as:UTF8.self)
        let header=original[..<end.lowerBound].components(separatedBy:"\n").map { line in
            if line=="spark_summary: pending" {return "spark_summary: complete"}
            if line.hasPrefix("tldr: ") {return "tldr: "+tldr}
            return line
        }.joined(separator:"\n")
        let updated=header+original[end.lowerBound..<extract.lowerBound]
            + "\n## 内容摘要（本机模型分段总结）\n\n"+summary+"\n\n## 原文摘录\n"
            + original[extract.upperBound...]
        try LibraryWriter.write(library.location,path:path,text:updated,expected:original)
    }
}

extension LibraryJobs {
    var episodeModel:String {
        let chosen=summaryModel.trimmingCharacters(in:.whitespacesAndNewlines)
        return chosen.isEmpty && provider == .local ? model:chosen
    }

    func retrySummary(_ row:FeedResult,workspace:Workspace) {
        guard row.needsSummary==true, let library=workspace.local, accepts(library.location),
              let source=subscriptions.first(where:{ feed in
                  presentedFeeds.contains(feed.id) && results[feed.id]?.contains(where:{$0.path==row.path})==true
              }),let i=results[source.id]?.firstIndex(where:{$0.path==row.path}) else {return}
        busy=true
        importSummary=""
        importProgress="正在核对整理稿"
        task=Task {
            defer {busy=false;importProgress="";task=nil}
            do {
                guard let original=library.articles.first(where:{$0.originals[row.path] != nil})?.originals[row.path],
                      try LibraryWriter.latest(library.location,path:row.path)==original else {throw LibraryIssue.changed}
                try await EpisodeWriter.completeSummary(library:library,path:row.path,original:original,model:episodeModel,
                    progress:{[self] step in self.importProgress=step})
                results[source.id]?[i].needsSummary=false
                results[source.id]?[i].error=nil
                importSummary="已补齐摘要"
                if let fresh=try? await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library),
                   workspace.jobs === self {workspace.reload(fresh)}
            } catch {
                if Task.isCancelled {return}
                results[source.id]?[i].error=EpisodeWriter.summaryFailure(error)
            }
            updateSummary(source)
        }
    }
}
