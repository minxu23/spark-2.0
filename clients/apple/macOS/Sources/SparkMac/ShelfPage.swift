import SwiftUI

struct ShelfPage:View {
    @Environment(ReaderPreferences.self) var prefs
    let ws:Workspace
    let width:CGFloat
    /// What the page around this one takes off the width, left and right together.
    let insets:CGFloat
    var catalog:ShelfCatalog { ws.catalog }
    var view:ShelfCatalog.Browse { catalog.view }
    var kind:String { ws.libraryScope }
    var railWidth:CGFloat {
        if kind == "播客" || kind == "会议" { return min(244, max(204, width * 0.2)) }
        return min(302,max(224,(width+(width>=940 ? 212:176))*0.20))
    }
    @State var podcastTopicsExpanded = false
    @State var meetingEditor: MeetingSelection?
    @State var podcastFilters = false
    @State var podcastBackfill = false
    @State var showWriting: ShowWritingRequest?
    var gap:CGFloat { min(68,max(32,railWidth*0.2)) }
    @State private var found:Set<String>?
    @State private var lookup:SearchKey?
    static func prompt(_ kind:String)->String {
        switch kind {
        case "播客": "搜索节目、单集或嘉宾"
        case "会议": "搜索会议、年份、演讲或嘉宾"
        case "论文": "搜索论文、作者、年份或研究问题"
        default: "搜索标题、正文或关键词"
        }
    }
    var body:some View {
        let all = ws.categoryItems
        let q = ws.shelfQuery.trimmingCharacters(in:.whitespacesAndNewlines)
        let key=SearchKey(kind:kind, names:kind == "会议" ? catalog.meetingNames : [:],change:ws.jobs?.organization.history.first?.id,q:q,gen:ws.local?.generation,place:ws.place,owner:ws.ownership)
        let items = all.filter { (q.isEmpty || found?.contains($0.id)==true) && catalog.accepts($0,workspace:ws) }
        Group {
            if !q.isEmpty && (lookup != key || found == nil) {
                ProgressView("正在搜索…").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                switch kind {
                case "会议": conferences(items,all)
                case "播客": podcasts(items,all)
                case "论文": papers(items,all)
                case "信息": news(items,all)
                default: archive(items,all)
                }
            }
        }
        .foregroundStyle(Theme.ink).buttonStyle(.plain)
        .task(id:key) {
            guard !q.isEmpty else { found = nil; return }
            do {
                try await Task.sleep(for:.milliseconds(110))
                let ids = try await Self.search(all,q, names: key.names)
                try Task.checkCancellation()
                lookup = key; found = ids
            } catch {}
        }
        .onChange(of:ws.shelfQuery) { _,_ in
            if !catalog.restoring { catalog.view.limit = 24; catalog.view.anchor = nil }
            catalog.restoring = false
        }
        .sheet(isPresented: Binding(get: { catalog.quickReadID != nil }, set: { if !$0 { catalog.quickReadID = nil } })) {
            if let id = catalog.quickReadID, let article = ws.articles.first(where: { $0.id == id && ws.visibleMedia($0) }) {
                MediaQuickRead(ws: ws, item: article).id(id)
            } else {
                Text("资料已不可用").padding(32).onAppear { catalog.quickReadID = nil }
            }
        }
        .sheet(isPresented: Binding(get: { kind != "播客" && catalog.directory },
                                    set: { if kind != "播客" { catalog.directory = $0 } })) {
            if kind == "论文" { ShelfFilters(ws:ws) }
            else { ShelfDirectory(ws:ws,items:all,podcast:kind=="播客") }
        }
    }
    private struct SearchKey:Hashable { let kind:String; let names:[String:String]; let change:UUID?; let q:String; let gen:UUID?; let place:String; let owner:String }
    nonisolated static func search(_ items:[Article],_ q:String) async throws ->Set<String> {
        try await search(items, q, names: [:])
    }

    nonisolated static func search(_ items:[Article],_ q:String, names: [String:String]) async throws ->Set<String> {
        var aliases = [String: String]()
        var result = Set<String>()
        for x in items {
            try Task.checkCancellation()
            if x.kind == "会议" {
                let series = x.seriesName
                let alias = aliases[series] ?? [names[series] ?? "", MeetingCoverName.automatic(series).singleLine].joined(separator: " ")
                aliases[series] = alias
                if x.shelfMatch(q, meetingAlias: alias) { result.insert(x.id) }
            } else if x.shelfMatch(q) {
                result.insert(x.id)
            }
        }
        return result
    }
    func scrolling<Content:View>(@ViewBuilder _ content:()->Content)->some View {
        return ScrollView {
            LazyVStack(alignment:.leading,spacing:0) { content() }
                .scrollTargetLayout().padding(.horizontal,10).padding(.bottom,40)
        }.padding(.horizontal,-10).scrollIndicators(.never)
            .scrollPosition(id:Binding(get:{catalog.scrollID},set:{catalog.scrollID=$0}),anchor:.top)
            .onScrollGeometryChange(for:Bool.self) { $0.contentOffset.y + $0.contentInsets.top < 1 } action: { _,top in catalog.atTop=top }
            .onAppear { catalog.atTop=true }
    }
    @ViewBuilder func columns<Left:View,Right:View>(@ViewBuilder _ left:()->Left,@ViewBuilder rail:()->Right)->some View {
        if width>=770 {
            HStack(alignment:.top,spacing:gap) {
                scrolling { left() }
                ScrollView {
                    VStack(alignment:.leading,spacing:0) { rail() }.padding(.horizontal,4).padding(.bottom,30)
                }.padding(.horizontal,-4).frame(width:railWidth).scrollIndicators(.never)
            }
        } else {
            scrolling { left(); rail().padding(.top,28) }
        }
    }
    func link(_ title:String,_ action:@escaping ()->Void)->some View {
        Button(title,action:action).font(.system(size:13,weight:.semibold)).foregroundStyle(prefs.accent)
            .fixedSize().padding(.horizontal,6).frame(minHeight:30)
    }
    var rule:some View { Rectangle().fill(Theme.rule).frame(height:1) }
    func heading<T:View>(_ title:String,_ hint:String = "",@ViewBuilder tools:()->T)->some View {
        VStack(spacing:12) {
            HStack(spacing:10) {
                Text(title).font(.system(size:18,weight:.bold)).lineLimit(1)
                if !hint.isEmpty { Text(hint).font(.system(size:12)).foregroundStyle(Theme.muted) }
                Spacer(minLength:0)
                tools()
            }.frame(minHeight:30)
            rule
        }
    }
    func railItem(_ label:String,_ count:Int,on:Bool,action:@escaping ()->Void)->some View {
        Button(action:action) {
            HStack {
                Text(label).font(.system(size:14,weight:on ? .semibold:.regular)).foregroundStyle(on ? prefs.accent:Theme.ink).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(count)").font(.system(size:12).monospacedDigit()).foregroundStyle(Theme.muted)
            }.padding(.horizontal,10).frame(height:36)
                .background(on ? Theme.soft:Color.clear,in:.rect(cornerRadius:7)).contentShape(Rectangle())
        }.help(label).padding(.vertical,0.5)
    }
    func change(_ edit:(inout ShelfCatalog.Browse)->Void) {
        var next = view; edit(&next); next.limit = 24; next.anchor = nil; catalog.view = next
    }
    func choice(_ title:String,_ values:[String],_ key:WritableKeyPath<ShelfCatalog.Browse,String>)->some View {
        let value = view[keyPath:key]
        let label = value.isEmpty ? title:value
        let w:CGFloat = title=="全部系列" ? 178:title=="全部主题" ? 125:98
        return Menu {
            Button(title) { change { $0[keyPath:key] = "" } }
            ForEach(values,id:\.self) { v in Button(v) { change { $0[keyPath:key] = v } } }
        } label: { Text(label).frame(width:w,height:35) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .frame(width:w,height:35)
        .overlay {
            HStack {
            Text(label).lineLimit(1).font(.system(size:13))
            Spacer(minLength:2)
            Image(systemName:"chevron.down").font(.system(size:10,weight:.medium))
        }.padding(.horizontal,12).frame(width:w,height:35)
        .background(Theme.sidebar,in:.rect(cornerRadius:7))
        .allowsHitTesting(false).accessibilityHidden(true)
        }.accessibilityLabel(title).accessibilityValue(label).help(label)
    }
    func topicsForShelf(_ items:[Article]) -> [String] {
        let preferred = switch kind {
        case "播客": ["科技","商业","人文","社会","科学","设计"]
        case "论文": ["注意力机制","训练与推理","长上下文","多模态","智能体","模型评测","系统与硬件","科学计算"]
        default: ["人工智能","芯片与算力","商业与产业","产品设计","科学与社会"]
        }
        let present = orderedUnique(items.map(\.shelfSubject))
        return preferred.filter(present.contains) + present.filter { !preferred.contains($0) }
    }
    @ViewBuilder func more(_ count:Int,_ unit:String) -> some View {
        if count==0 {
            VStack(spacing:14) {
                Text("没有匹配的资料").foregroundStyle(Theme.muted)
                link("清除筛选"){ ws.resetFilters() }
            }.frame(maxWidth:.infinity).padding(.vertical,50)
        } else if count>view.limit {
            link("再显示 \(min(24,count-view.limit)) \(unit)　·　共 \(count) \(unit)") { catalog.view.limit += 24 }
                .frame(maxWidth:.infinity).padding(.vertical,22)
        }
    }
    func chip(_ title:String,_ action:@escaping ()->Void)->some View {
        Button(action:action) {
            HStack { Text(title).lineLimit(1); Image(systemName:"xmark").font(.caption) }
                .font(.system(size:13)).foregroundStyle(prefs.accent).padding(.horizontal,10)
                .frame(height:30).background(Theme.soft,in:.rect(cornerRadius:6))
        }
    }
    func details(_ x:Article)->some View {
        ShelfLine(ws:ws,item:x,number:kind=="会议" ? (catalog.order[x.id] ?? 0):0)
    }
}

struct ShelfFilters:View {
    let ws:Workspace
    @State private var draft:ShelfCatalog.Browse
    @State private var place:String
    @State private var owner:String
    init(ws:Workspace) {
        self.ws=ws
        _draft=State(initialValue:ws.catalog.view)
        _place=State(initialValue:ws.place)
        _owner=State(initialValue:ws.ownership)
    }
    @Environment(\.dismiss) var dismiss
    var body:some View {
        let catalog = ws.catalog
        let all = ws.categoryItems
        let paper = ws.libraryScope=="论文"
        VStack(alignment:.leading,spacing:17) {
            Text("筛选"+ws.libraryScope).font(.title2.bold())
            if paper {
                Picker("研究主题",selection:$draft.group) {
                    Text("全部").tag("")
                    ForEach(orderedUnique(all.map(\.shelfSubject)),id:\.self) { Text($0) }
                }.secondaryPicker()
                Picker("发表年份",selection:$draft.year) {
                    Text("全部").tag("")
                    ForEach(orderedUnique(all.map(\.meta.year)).sorted(by:>),id:\.self) { Text($0) }
                }.secondaryPicker()
                Picker("期刊与会议",selection:$draft.venue) {
                    Text("全部").tag("")
                    ForEach(orderedUnique(all.map(\.meta.venue)).sorted(),id:\.self) { Text($0) }
                }.secondaryPicker()
            }
            Picker("阅读状态",selection:$draft.status) {
                Text("全部").tag("")
                ForEach(["未读","已读","有笔记"],id:\.self) { Text($0) }
            }.secondaryPicker()
            if !ws.isLocal {
                Picker("位置",selection:$place) { ForEach(["全部"]+Article.places,id:\.self){ Text($0) } }.secondaryPicker()
                Picker("归属",selection:$owner) { ForEach(["全部","仅自己","与我共享","公共订阅"],id:\.self){ Text($0) } }.secondaryPicker()
            }
            HStack {
                Button("重置条件") {
                    draft.source=""; draft.group=""; draft.year=""; draft.venue=""; draft.status=""; draft.family=""; draft.reportState=""
                    place="全部"; owner="全部"
                }.buttonStyle(.link)
                Spacer()
                Button("应用筛选") {
                    draft.limit=24; draft.anchor=nil
                    ws.place=place; ws.ownership=owner
                    catalog.view=draft
                    dismiss()
                }.buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width:paper ? 432:320)
    }
}
