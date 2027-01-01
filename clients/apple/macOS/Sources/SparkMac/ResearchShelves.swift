import SwiftUI
import SparkMobile

extension ShelfPage {
    func news(_ items:[Article],_ all:[Article])->some View {
        let day = Calendar.current.startOfDay(for:catalog.now)
        let sorted = items.sorted { ($0.meta.published ?? $0.modified ?? .distantPast) > ($1.meta.published ?? $1.modified ?? .distantPast) }
        let folding = ShelfTimeline.folded(sorted, sources:foldedHere)
        let dates = Dictionary(grouping:folding.rows.prefix(view.limit)) { Calendar.current.startOfDay(for:$0.meta.published ?? $0.modified ?? .distantPast) }
        let remaining = all.filter { ws.countsAsUnread($0) }
        let groups = Dictionary(grouping:remaining,by:\.shelfSubject)
        let names = orderedUnique(all.map(\.source))
        let pins = (catalog.feeds.isEmpty ? Array(names.prefix(5)) : catalog.feeds).filter { names.contains($0) }
        return columns {
            if view.filtered || width<770 {
                HStack {
                    if !view.source.isEmpty || !view.group.isEmpty {
                        chip(view.source.isEmpty ? view.group:view.source){ change { $0.source=""; $0.group="" } }
                    }
                    if !view.status.isEmpty { chip(view.status){ change { $0.status="" } } }
                    if !view.month.isEmpty { chip(ShelfTimeline.title(view.month)+"起"){ change { $0.month="" } } }
                    if width<770 { link("浏览来源"){ catalog.directory=true } }
                }.padding(.bottom,14)
            }
            HStack { Spacer(); monthMenu(all) }
            ForEach(dates.keys.sorted(by:>),id:\.self) { date in
                let entries = dates[date] ?? []
                // Also those that a folded row stands for.
                let unseen = sorted.filter { Calendar.current.startOfDay(for:$0.meta.published ?? $0.modified ?? .distantPast) == date && ws.countsAsUnread($0) }
                let yesterday = Calendar.current.date(byAdding:.day,value:-1,to:day)
                let label = date == Calendar.current.startOfDay(for:.distantPast) ? "日期未知" : date == day ? "今天" : date == yesterday ? "昨天" : ""
                let parts = Calendar.current.dateComponents([.year,.month,.day],from:date)
                let prefix = Calendar.current.isDate(date,equalTo:day,toGranularity:.year) ? "" : "\(parts.year ?? 0)年"
                heading(label,label=="日期未知" ? "" : prefix+"\(parts.month ?? 0)月\(parts.day ?? 0)日") {
                    if !unseen.isEmpty { link("标为已读 · \(unseen.count)"){catalog.mark(unseen)} }
                }
                ForEach(entries){ x in
                    if let count = folding.counts[x.source] { foldedRow(x, count:count).id(x.id) }
                    else { details(x).id(x.id) }
                }
                Color.clear.frame(height:28)
            }
            more(folding.rows.count,"篇")
        } rail:{
            heading("订阅来源"){link("查看全部 \(names.count)　›"){catalog.directory=true}}
            HStack { Text("分组"); Spacer(); Text("未读") }.font(.system(size:12)).foregroundStyle(Theme.muted)
                .padding(.horizontal,9).padding(.top,17).padding(.bottom,8)
            railItem("全部信息",remaining.count,on:view.source.isEmpty && view.group.isEmpty) {
                change { $0.source=""; $0.group="" }
            }
            ForEach(topicsForShelf(all),id:\.self) { name in
                railItem(name,groups[name]?.count ?? 0,on:name==view.group) {
                    change { $0.source=""; $0.group=name }
                }
            }
            HStack {
                Text(catalog.feeds.isEmpty ? "近期更新" : "固定来源").font(.system(size:12)).foregroundStyle(Theme.muted)
                Spacer()
                link("管理"){ catalog.directory=true }
            }.padding(.top,14).padding(.leading,9)
            ForEach(pins,id:\.self) { name in
                railItem(name,remaining.filter{$0.source==name}.count,on:view.source==name) {
                    change { $0.source=name; $0.group="" }
                }
            }
        }
    }

    func papers(_ matches:[Article],_ all:[Article])->some View {
        let items = matches.sorted { a,b in
            if view.orderByYear && a.meta.year != b.meta.year { return a.meta.year>b.meta.year }
            return (a.meta.collected ?? a.modified ?? .distantPast) > (b.meta.collected ?? b.modified ?? .distantPast)
        }
        let groups = Dictionary(grouping:all,by:\.shelfSubject)
        let resume = ws.recentlyRead.lazy.compactMap { id in all.first { $0.id==id } }.first ?? all.first { !ws.extracts($0).isEmpty }
        return columns {
            heading("研究论文","\(items.count) 篇"){
                link(view.orderByYear ? "发表年份 ↓":"收录时间 ↓"){change { $0.orderByYear.toggle() }}
                link(catalog.dense ? "展开摘要":"紧凑列表"){ catalog.toggleDensity() }
            }
            if view.filtered {
                ViewThatFits {
                    HStack { paperChips }
                    ScrollView(.horizontal){ HStack { paperChips } }.scrollIndicators(.never)
                }.padding(.top,12)
            }
            ForEach(Array(items.prefix(view.limit).enumerated()),id:\.element.id) { i,x in
                PaperLine(ws:ws,x:x,index:i+1).id(x.id)
            }
            more(items.count,"篇")
        } rail:{
            heading("研究主题"){EmptyView()}.padding(.bottom,15)
            railItem("全部论文",all.count,on:view.group.isEmpty){ change { $0.group="" } }
            ForEach(topicsForShelf(all),id:\.self) { name in
                railItem(name,groups[name]?.count ?? 0,on:view.group==name) {change { $0.group=name }}
            }
            if let resume {
                rule.padding(.vertical,22)
                Text(ws.recentlyRead.contains(resume.id) ? "接着读":"精读笔记").font(.headline)
                Button {
                    if !ws.recentlyRead.contains(resume.id),let note=ws.extracts(resume).first { ws.cite(resume,note) }
                    else { ws.open(resume) }
                } label:{
                    VStack(alignment:.leading,spacing:6) {
                        Text(resume.title).font(.system(size:14,weight:.semibold)).lineLimit(2)
                        Text(ws.extracts(resume).first.map { QuoteMarkup.plain($0.text) } ?? (resume.remark.isEmpty ? resume.summary:resume.remark))
                            .font(.system(size:12)).foregroundStyle(Theme.muted).lineLimit(2)
                    }.multilineTextAlignment(.leading).padding(10)
                }.padding(.top,12)
            }
        }
    }
    @ViewBuilder var paperChips:some View {
        if !view.group.isEmpty { chip(view.group){change { $0.group="" }} }
        if !view.year.isEmpty { chip(view.year){change { $0.year="" }} }
        if !view.venue.isEmpty { chip(view.venue){change { $0.venue="" }} }
        if !view.status.isEmpty { chip(view.status){change { $0.status="" }} }
    }
}

private struct PaperLine:View {
    let ws:Workspace
    let x:Article
    let index:Int
    @Environment(ReaderPreferences.self) var prefs
    @State private var hover=false
    var body:some View {
        let dense = ws.catalog.dense
        VStack(spacing:0) {
            HStack(alignment:.top,spacing:14) {
                Text(String(format:"%02d",index)).font(.custom("Georgia-Italic",size:18)).foregroundStyle(Theme.muted)
                    .lineLimit(1).minimumScaleFactor(0.6).frame(width:36,alignment:.leading)
                Button { ws.open(x) } label:{
                    VStack(alignment:.leading,spacing:dense ? 3:6) {
                        Text(x.title).font(dense ? .system(size:16,weight:.semibold):.system(size:20,weight:.bold))
                            .lineSpacing(3).fixedSize(horizontal:false,vertical:true).frame(minHeight:dense ? 22:26)
                        HStack {
                            Text([x.meta.author,x.meta.venue,x.meta.year].filter{!$0.isEmpty}.joined(separator:"　·　"))
                                .foregroundStyle(Theme.muted).lineLimit(1)
                            if ws.noted(x) { Text("有笔记").foregroundStyle(prefs.accent) }
                        }.font(.system(size:12)).frame(minHeight:18)
                        if !dense && !x.summary.isEmpty { Text(x.summary).font(.system(size:14)).lineLimit(2).lineSpacing(4).foregroundStyle(Theme.muted).frame(minHeight:25).padding(.top,2) }
                    }.multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }
                MaterialButton(workspace:ws,article:x)
            }.padding(.vertical,dense ? 11:18)
            Rectangle().fill(Theme.rule).frame(height:1)
        }.background(hover ? Theme.sidebar:Color.clear,in:.rect(cornerRadius:7)).onHover {hover=$0}
            .contextMenu { ShelfFlags(ws:ws,x:x) }
    }
}

struct ShelfDirectory:View {
    let ws:Workspace
    let items:[Article]
    let podcast:Bool
    @State private var query=""
    @State private var group=""
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) var prefs
    var body:some View {
        let catalog = ws.catalog
        let pins = podcast ? catalog.shows : catalog.feeds
        let limit = podcast ? 4:5
        let grouped = Dictionary(grouping:items,by:{podcast ? $0.showName:$0.source})
        let names = grouped.keys.filter { name in
            (group.isEmpty || grouped[name]?.contains { $0.shelfSubject==group } == true) &&
            (query.isEmpty || name.replacingOccurrences(of:" ",with:"").localizedCaseInsensitiveContains(query.replacingOccurrences(of:" ",with:"")))
        }.sorted { a,b in
            if podcast && pins.contains(a) != pins.contains(b) { return pins.contains(a) }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(podcast ? "固定节目":"订阅来源").font(.title2.bold())
                Text("\(grouped.count) 个").foregroundStyle(Theme.muted)
                Spacer()
                Button("关闭",systemImage:"xmark"){dismiss()}.labelStyle(.iconOnly).keyboardShortcut(.cancelAction)
            }
            TextField(podcast ? "搜索节目":"搜索来源名称",text:$query).textFieldStyle(.roundedBorder).controlSize(.large)
                .onSubmit { if let name=names.first { select(name) } }
            ScrollView(.horizontal) {
                HStack {
                    ForEach([""]+orderedUnique(items.map(\.shelfSubject)),id:\.self) { name in
                        Button(name.isEmpty ? "全部":name){group=name}.buttonStyle(.plain).padding(7)
                            .background(name==group ? Theme.sidebar:Color.clear,in:.rect(cornerRadius:7))
                    }
                }
            }.scrollIndicators(.never).fixedSize(horizontal:false,vertical:true)
            HStack { Text("\(names.count) 个匹配"); Spacer(); Text("已固定 \(pins.count) / \(limit)") }.foregroundStyle(Theme.muted)
            ScrollView {
                LazyVStack(spacing:0) {
                    if names.isEmpty { Text("未找到匹配项").padding(26) }
                    ForEach(names,id:\.self){ name in
                        let fixed = pins.contains(name)
                        Divider()
                        HStack(spacing:20) {
                            Button { select(name) } label:{
                                HStack {
                                    Text(name).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(grouped[name]?.first?.shelfSubject ?? "").font(.caption).foregroundStyle(Theme.muted)
                                }.frame(height:42).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button(fixed ? "取消固定":"固定"){catalog.pin(name,podcast:podcast)}
                                .buttonStyle(.link).disabled(!fixed && pins.count>=limit).frame(width:72)
                        }
                    }
                }
            }.id(query+group)
        }.padding(28).frame(width:640,height:558).background(Theme.soft)
    }
    func select(_ name:String) {
        dismiss()
        if podcast { ws.catalog.drill(name,workspace:ws) }
        else { ws.catalog.view.source=name; ws.catalog.view.group=""; ws.catalog.view.limit=24; ws.catalog.view.anchor=nil }
    }
}
