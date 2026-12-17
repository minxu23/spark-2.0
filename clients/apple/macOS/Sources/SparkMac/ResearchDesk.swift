import SwiftUI

struct ResearchDesk: View {
    let workspace:Workspace
    @Bindable var jobs:LibraryJobs
    let name:String
    var compact = false
    @State private var approved = [Article]()
    private var current: ReviewTurn? { jobs.turns.first { $0.id == jobs.activeTurn } }
    private var reportUsesAnswer: Bool { page == "问答" && !jobs.sources.isEmpty && (items.isEmpty || Set(items.map(\.id)) == Set(jobs.sources.map(\.id))) }
    @State private var related=[PeriodicReview.Related]()
    @State private var cloud=false
    @State private var organizing=false
    @State private var followUp=false
    @State private var pending = false
    @State private var failure = ""
    @State private var step = ""
    @State private var work:Task<Void,Never>?

    @Environment(ReaderPreferences.self) private var prefs
    @State private var page = "问答"
    @State private var settings = false
    @State private var history = false
    @FocusState private var composing: Bool
    private var items:[Article] { workspace.selectedMaterials }
    private var reports:[Article] { workspace.articles.filter{$0.kind=="报告"} }
    private var emptyQuestion:Bool { jobs.question.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private var reviewContent: some View {
        VStack(alignment:.leading,spacing:25) {
            if page=="问答" { dialogue }
            else if page=="阅读摘录" { LocalReview(workspace:workspace) }
            else { reportList }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,28).padding(.bottom,compact ? 24:48)
    }
    var body:some View {
        GeometryReader { geo in
            let margin:CGFloat = geo.size.width<900 ? 30:48
            let rail:CGFloat = min(305,max(213,geo.size.width*0.26))
            VStack(alignment:.leading,spacing:0) {
                HStack {
                    Text("复盘").font(.system(size:34,weight:.bold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { organizing=true } label:{Label("整理资料",systemImage:"tray.full")}.disabled(pending)
                    Button { makeReport() } label:{Label("整理成报告",systemImage:"doc.badge.plus")}
                        .padding(.leading,15).foregroundStyle(prefs.accent)
                        .disabled(pending || (!reportUsesAnswer && items.isEmpty))
                }.font(.system(size:14,weight:.medium)).buttonStyle(.plain).padding(.top,32).padding(.bottom,20)
                SectionTabs(categories:["问答","阅读摘录","复盘报告"],choice:$page,inset:10)
                Divider().padding(.top,10)
                if compact {
                    ScrollView {
                        reviewContent
                        Divider()
                        materials.padding(.vertical,24)
                    }.id(page)
                } else {
                    HStack(alignment:.top,spacing:0) {
                        ScrollView { reviewContent }.id(page).padding(.trailing,margin*0.78)
                        Divider()
                        ScrollView { materials.padding(.top,28).padding(.bottom,32) }
                            .frame(width:rail).padding(.leading,margin*0.65)
                    }
                }
            }.padding(.horizontal,margin).frame(maxWidth:1320).frame(maxWidth:.infinity)
        }.onDisappear { work?.cancel() }
        .sheet(isPresented:$organizing){OrganizationSheet(ws:workspace,jobs:jobs)}
        .sheet(isPresented:$cloud) {
            VStack(alignment:.leading,spacing:16) {
                Text("确认发送到 "+jobs.provider.rawValue).font(.title2.bold())
                Text("将发送问题、以下 \(approved.count) 篇资料的正文与批注节选"+(followUp && current != nil ? "、当前分支最近六轮对话节选":"")+"。最多调用三次，费用未知。")
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        ForEach(approved) { item in Text(item.title).fixedSize(horizontal:false,vertical:true) }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(maxHeight:245)
                HStack {
                    Spacer()
                    Button("取消"){cloud=false}.keyboardShortcut(.cancelAction)
                    Button("发送并问答"){cloud=false;run(true,selection:approved)}
                        .disabled(approved.isEmpty || jobs.provider == .local)
                }
            }.padding(26).frame(width:490).background(Theme.paper)
        }
    }
    @ViewBuilder private var dialogue:some View {
        HStack(spacing:9) {
            SparkMark().fill(prefs.signal).frame(width:23,height:23)
            Text(name).font(.system(size:21,weight:.semibold)).lineLimit(1)
            Spacer()
            if !jobs.answer.isEmpty {
                Button("新对话"){jobs.answer="";jobs.question="";jobs.sources=[];jobs.activeTurn=nil;followUp=false;composing=true}
                    .buttonStyle(.plain).foregroundStyle(prefs.accent).disabled(pending)
            }
            Button { history.toggle() } label: {Label("历史",systemImage:"clock.arrow.circlepath")}
                .buttonStyle(.plain).foregroundStyle(Theme.muted).disabled(jobs.turns.isEmpty || pending)
                .popover(isPresented:$history) {
                    ScrollView {
                        VStack(alignment:.leading,spacing:14) {
                            Text("对话历史").font(.headline)
                            ForEach(jobs.turns){turn in
                                Button {
                                    jobs.activeTurn=turn.id
                                    jobs.answer=turn.text
                                    let index=Dictionary(uniqueKeysWithValues:workspace.articles.map{($0.id,$0)})
                                    jobs.sources=turn.sources.compactMap{index[$0]}
                                    jobs.question="";followUp=true;history=false
                                } label:{
                                    Text(turn.text.components(separatedBy:"\n").first ?? "").lineLimit(2).multilineTextAlignment(.leading)
                                }.buttonStyle(.plain)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(18)
                    }.frame(width:330,height:min(400,CGFloat(jobs.turns.count)*48+68))
                }
        }
        VStack(alignment:.leading,spacing:14) {
            TextField(items.isEmpty ? "从资料库中找一个问题的答案…" : "想从这 \(items.count) 篇资料中了解什么？",text:$jobs.question,axis:.vertical)
                .textFieldStyle(.plain).font(.system(size:17)).lineLimit(2...6).focused($composing)
                .frame(minHeight:62,alignment:.topLeading).disabled(pending)
            if !jobs.answer.isEmpty {
                Toggle("接续上次回答",isOn:$followUp).font(.callout).disabled(pending).help("只带入当前分支最近六轮的节选")
            }
            HStack(spacing:14) {
                Button { settings=true } label:{
                    HStack(spacing:5){
                        Image(systemName:"slider.horizontal.3")
                        Text(jobs.model.isEmpty ? "选择模型" : jobs.model).lineLimit(1).truncationMode(.middle)
                    }.foregroundStyle(Theme.muted)
                }.buttonStyle(.plain).disabled(pending).popover(isPresented:$settings) {
                    Form {ModelPanel(jobs:jobs)}.formStyle(.grouped).frame(width:390,height:jobs.provider == .local ? 210:345)
                }
                Spacer(minLength:0)
                if pending {
                    ProgressView().controlSize(.small)
                    Button("停止"){work?.cancel()}
                } else {
                    Button("找资料"){run(false)}.buttonStyle(.plain).foregroundStyle(prefs.accent).disabled(emptyQuestion).fixedSize()
                    Button {
                        if jobs.model.isEmpty { settings=true }
                        else if jobs.provider == .local { run(true) } else if items.count>8 { failure="云端提问一次最多发送 8 篇，请减少选材。" } else { approved=items;cloud=true }
                    } label:{
                        HStack(spacing:6){
                            Text(jobs.provider == .local ? "提问":"云端提问")
                            Image(systemName:"arrow.up")
                        }.font(.system(size:14,weight:.medium)).padding(.horizontal,14).frame(height:33)
                        .foregroundStyle(Theme.onControl).background(prefs.control,in:.rect(cornerRadius:8))
                    }.buttonStyle(.plain).fixedSize().disabled(emptyQuestion || (jobs.provider != .local && items.isEmpty))
                    .keyboardShortcut(.return,modifiers:.command)
                }
            }
        }.padding(18).background(Theme.soft,in:.rect(cornerRadius:14))
        .overlay(RoundedRectangle(cornerRadius:14).stroke(composing ? prefs.signal.opacity(0.55):Theme.rule))
        if pending { Text(step).foregroundStyle(Theme.muted) }
        if !failure.isEmpty { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
        if jobs.provider != .local {
            Text(items.isEmpty ? "云端问答需要先从书架选择资料。" : "确认后将向 \(jobs.provider.rawValue) 发送所选资料的标题、批注与正文节选。")
                .font(.callout).foregroundStyle(Theme.muted)
        }
        if jobs.answer.isEmpty {
            VStack(alignment:.leading,spacing:0) {
                Text("从这里开始").font(.system(size:15,weight:.semibold)).foregroundStyle(Theme.muted).padding(.bottom,8)
                ForEach(["最近读过的资料有哪些共同主题？","这些观点有哪些分歧，证据在哪里？","哪些问题还需要进一步核实？"],id:\.self){ prompt in
                    Button {jobs.question=prompt;composing=true} label:{
                        HStack(spacing:8) {
                            Text(prompt).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName:"arrow.up.left").foregroundStyle(Theme.muted)
                        }.font(.system(size:15)).padding(.vertical,15).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(pending)
                    Divider()
                }
            }
        } else {
            VStack(alignment:.leading,spacing:18) {
                Text(jobs.answer).textSelection(.enabled).lineSpacing(6).font(.system(size:16))
                let ids = current?.sources ?? jobs.sources.map(\.id)
                if !ids.isEmpty {Divider();Text("引用资料").font(.headline)}
                ForEach(ids.indices,id:\.self){ i in
                    if let article=jobs.sources.first(where:{$0.id==ids[i]}) {
                        let links = current?.citations(i) ?? [(String(i+1),nil)]
                        ForEach(links.indices,id:\.self) { j in
                        let (number,anchor)=links[j]
                        Button {
                            if let mark=anchor?.locate(in:article) {workspace.cite(article,mark)}
                            else {workspace.open(article)}
                        } label:{
                            VStack(alignment:.leading,spacing:5) {
                                Text("[\(number)]  "+article.title).foregroundStyle(prefs.accent)
                                if let anchor {Text(anchor.preview).foregroundStyle(Theme.muted).lineLimit(2)}
                                if anchor != nil && anchor?.locate(in:article)==nil {Text("段落已变化或有重复，打开全文核对").font(.caption)}
                            }.multilineTextAlignment(.leading)
                        }.buttonStyle(.plain)
                        }
                    } else { Text("[\(i+1)]  原资料已不在当前库中").foregroundStyle(Theme.muted) }
                }
            }
        }
    }
    private var materials:some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {
                Text("本次选材").font(.system(size:18,weight:.semibold))
                Text("\(items.count)").foregroundStyle(Theme.muted)
                Spacer()
                Button { workspace.go(.library) } label:{Label("选材",systemImage:"plus")}.buttonStyle(.plain).foregroundStyle(prefs.accent)
            }
            if items.isEmpty {
                Text("从书架点 ＋ 加入资料。未选材时，可在本机检索整个资料库。").foregroundStyle(Theme.muted).lineSpacing(5)
                if !workspace.recentlyRead.isEmpty {
                    Button("加入最近阅读的 \(min(7,workspace.recentlyRead.count)) 篇"){workspace.selection=Set(workspace.recentlyRead.prefix(7))}
                        .buttonStyle(.link)
                }
            }
            ForEach(items) { item in
                HStack(alignment:.top,spacing:8) {
                    Button {workspace.open(item)} label:{
                        VStack(alignment:.leading,spacing:7) {
                            Text(item.title).font(.system(size:14,weight:.semibold)).fixedSize(horizontal:false,vertical:true).multilineTextAlignment(.leading)
                            Text("\(item.kind)   ·   \(workspace.extracts(item).count) 条笔记").font(.system(size:12)).foregroundStyle(Theme.muted)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.buttonStyle(.plain)
                    Button {workspace.selection.remove(item.id)} label:{
                        Image(systemName:"minus.circle").foregroundStyle(Theme.muted).frame(width:24,height:24)
                    }.buttonStyle(.plain).help("移出本次复盘").accessibilityLabel("移出 "+item.title)
                }
                Divider()
            }
            if let focus=items.first {
                DisclosureGroup("相关资料") {
                    ForEach(related){ x in
                        Button {workspace.open(x.item)} label:{VStack(alignment:.leading,spacing:4){Text(x.item.title);Text(x.reason).font(.caption).foregroundStyle(Theme.muted)}}.buttonStyle(.plain).multilineTextAlignment(.leading).padding(.vertical,6)
                    }
                    if related.isEmpty {Text("暂无相关资料").font(.caption)}
                }.task(id:focus.id){
                    let result=await PeriodicReview.related(focus,in:workspace.articles)
                    if !Task.isCancelled {related=result}
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private var reportList:some View {
        VStack(alignment:.leading,spacing:18) {
            Text("复盘报告").font(.title2.bold())
            if reports.isEmpty {Text("选好资料后，点右上角「整理成报告」创建第一份草稿。").foregroundStyle(Theme.muted)}
            ForEach(reports) { article in
                HStack {
                    ArticleRow(article:article){workspace.open(article)}
                    Button("追加选材…"){makeReport(target:article)}
                        .disabled(!items.contains(where:{$0.id != article.id}) || article.documents.count != 1)
                }
            }
        }
    }
    private func makeReport(target:Article?=nil) {
        guard let library=workspace.local else {return}
        let currentItems=Dictionary(uniqueKeysWithValues:workspace.articles.map{($0.id,$0)})
        let chosen = reportUsesAnswer ? jobs.sources.compactMap{currentItems[$0.id]} : items.filter{$0.id != target?.id}
        guard !chosen.isEmpty else {return}
        let path = target?.documents.first?.path ?? LibraryWriter.path(library,kind:"报告",title:"复盘")
        jobs.reportTarget=target
        jobs.report=ReviewReport.draft(chosen,workspace:workspace,turn:reportUsesAnswer ? current:nil,path:path)
        workspace.tools(target == nil ? "收录":"编辑")
    }
    private func run(_ model:Bool, selection:[Article]? = nil) {
        let generation=workspace.local?.generation
        let question = jobs.question, modelName = jobs.model
        let selected = selection ?? workspace.selectedMaterials
        let provider=jobs.provider
        let planner=jobs.planner.isEmpty ? modelName:jobs.planner
        let parent = model && followUp ? jobs.turns.first { $0.id == jobs.activeTurn } : nil
        let prompt = question + (parent.map { "\n历史对话（仅供理解问题）\n" + $0.context(in: jobs.turns) } ?? "")
        pending = true; failure = ""
        step = "检索资料"
        work = Task {
            defer { pending = false; work = nil }
            do {
                let result: (String,[Article])
                var paragraphs=[String:Int]()
                var references=[String:EvidenceAnchor]()
                if model {
                    var first=true
                    result = try await ReviewAgent.answer(prompt, workspace:workspace, selection:selected, evidence:{paragraphs=$0}, references:{references=$0}, progress:{ step = $0 }) { q,c in
                        let name=first ? planner:modelName
                        first=false
                        return try await provider.ask(q,context:c,model:name)
                    }
                } else {
                    let items = await LocalTasks.evidence(question,items:selected.isEmpty ? workspace.articles : selected)
                    guard !items.isEmpty else { failure = "没有找到相关资料。请更换关键词或调整选材。"; return }
                    result = (items.enumerated().map { "[\($0.offset+1)] " + $0.element.summary }.joined(separator:"\n\n"), items)
                }
                try Task.checkCancellation()
                guard workspace.local?.generation == generation else {
                    throw LibraryWriter.Failure("资料库已更新，请重新提问以核对引用。")
                }
                jobs.sources = result.1
                jobs.answer = question + "\n\n" + result.0
                var anchors=[String:EvidenceAnchor]()
                for article in jobs.sources where !model || paragraphs[article.id] != nil {
                    let block=paragraphs[article.id] ?? article.sections.firstIndex(where:{$0.localizedCaseInsensitiveContains(question)}) ?? 0
                    anchors[article.id]=EvidenceAnchor(article,block:block)
                }
                let turn = ReviewTurn(text:jobs.answer,sources:jobs.sources.map(\.id),parent:parent?.id,paragraphs:paragraphs,anchors:anchors,references:references)
                jobs.activeTurn = turn.id
                jobs.turns=Array(([turn]+jobs.turns).prefix(30))
            } catch {
                if !Task.isCancelled { failure = (error as? LibraryWriter.Failure)?.errorDescription ?? (provider == .local ? "本机问答失败，请检查 Ollama 和模型名称。" : "云端问答失败，请检查网络、服务和模型配置。") }
            }
        }
    }
}
