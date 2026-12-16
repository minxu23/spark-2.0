import SwiftUI

struct ResearchDesk: View {
    let workspace:Workspace
    @Bindable var jobs:LibraryJobs
    let name:String
    @State private var pending = false
    @State private var failure = ""
    @State private var step = ""
    @State private var work:Task<Void,Never>?

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                SparkMark().frame(width:18,height:18).foregroundStyle(Theme.signalBlue)
                Text(name).font(.title2.bold())
                Spacer()
                Text(workspace.selection.isEmpty ? "全库检索" : "已选 \(workspace.selection.count) 篇").foregroundStyle(Theme.muted)
            }
            TextField("输入问题或关键词",text:$jobs.question,axis:.vertical).lineLimit(1...5)
                .textFieldStyle(.plain).padding(14).background(Theme.soft,in:RoundedRectangle(cornerRadius:10))
            HStack {
                Button("找资料") { run(false) }
                TextField("本机 Ollama 模型名",text:$jobs.model).frame(maxWidth:200)
                Button("本机问答") { run(true) }.disabled(jobs.model.isEmpty)
                if pending { ProgressView().controlSize(.small) }
            }.disabled(pending || jobs.question.isEmpty)
            if pending {
                HStack { Text(step); Button("停止") { work?.cancel() } }
            }
            Text("本机问答使用前 8 篇相关资料的节选。只连接本机 11434 端口。").font(.caption).foregroundStyle(.secondary)
            if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            if !jobs.answer.isEmpty {
                Text(jobs.answer).textSelection(.enabled).lineSpacing(5)
                ForEach(jobs.sources.indices,id:\.self) { i in
                    Button("[\(i+1)] " + jobs.sources[i].title) { workspace.open(jobs.sources[i]) }.buttonStyle(.link)
                }
            }
            Button("整理复盘报告…") {
                let items = jobs.sources.isEmpty ? workspace.selectedMaterials : jobs.sources
                let body = items.enumerated().map { index,item in
                    let notes = workspace.extracts(item).map { "> " + $0.text + "\n\n" + $0.comment }.joined(separator:"\n\n")
                    let path = item.documents.first?.path ?? ""
                    return "## [\(index+1)] " + item.title + "\n\n" + item.summary + "\n\n" + notes + "\n\n来源文件　" + path
                }.joined(separator:"\n\n")
                jobs.report = jobs.answer + "\n\n" + body
                workspace.tools("收录")
            }.disabled(pending || (jobs.sources.isEmpty && workspace.selection.isEmpty))
        }.onDisappear { work?.cancel() }
    }
    private func run(_ model:Bool) {
        let question = jobs.question, modelName = jobs.model
        let selected = workspace.selectedMaterials
        pending = true; failure = ""; jobs.answer = ""; jobs.sources = []
        step = "检索资料"
        work = Task {
            defer { pending = false; work = nil }
            do {
                let result: (String,[Article])
                if model {
                    result = try await ReviewAgent.answer(question, workspace:workspace, progress:{ step = $0 }) {
                        try await LocalTasks.ask($0,context:$1,model:modelName)
                    }
                } else {
                    let items = await LocalTasks.evidence(question,items:selected.isEmpty ? workspace.articles : selected)
                    guard !items.isEmpty else { failure = "没有找到相关资料。"; return }
                    result = (items.enumerated().map { "[\($0.offset+1)] " + $0.element.summary }.joined(separator:"\n\n"), items)
                }
                try Task.checkCancellation()
                jobs.sources = result.1
                jobs.answer = question + "\n\n" + result.0
            } catch {
                if !Task.isCancelled { failure = (error as? LibraryWriter.Failure)?.errorDescription ?? "本机问答失败，请检查 Ollama 和模型名称。" }
            }
        }
    }
}

struct LocalBrief: View {
    let workspace:Workspace
    var body:some View {
        let calendar = Calendar.current
        let fresh = workspace.articles.filter { article in article.modified.map { calendar.isDateInToday($0) } == true }
        let items = fresh.isEmpty ? Array(workspace.articles.prefix(3)) : Array(fresh.prefix(3))
        if !items.isEmpty {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    SparkMark().fill(Theme.signalBlue).frame(width:16,height:16)
                    Text(fresh.isEmpty ? "最近更新" : "今日简报").font(.headline)
                    Spacer()
                    Text(fresh.isEmpty ? "今天暂无更新" : "今天更新 \(fresh.count) 篇").foregroundStyle(Theme.muted)
                }
                ForEach(items) { item in
                    Button { workspace.open(item) } label: {
                        VStack(alignment:.leading,spacing:5) {
                            Text(item.title).font(.system(size:17,weight:.semibold)).lineLimit(1)
                            Text(item.summary).foregroundStyle(Theme.muted).lineLimit(2)
                        }.frame(maxWidth:.infinity,alignment:.leading).multilineTextAlignment(.leading)
                    }.buttonStyle(.plain)
                }
                Button("加入复盘") { workspace.selection.formUnion(items.map(\.id)); workspace.go(.review) }.buttonStyle(.link)
            }.padding(20).background(Theme.soft,in:RoundedRectangle(cornerRadius:12))
        }
    }
}
