import SwiftUI

extension Workspace {
    func resumePodcastReading(_ article: Article) {
        // The local reader restores the full saved spot, including the edition and block offset.
        open(article)
    }
}

extension ShelfPage {
    func podcasts(_ items:[Article],_ all:[Article])->some View {
        let groups = Dictionary(grouping:all,by:\.showName)
        let topics = topicsForShelf(all)
        let names = orderedUnique(items.map(\.showName))
        let resume = view.mode=="首页" && !view.filtered && ws.shelfQuery.isEmpty
        let lead = resume ? catalog.podcastLead(items,library:ws.local,history:ws.recentlyRead,spots:ws.savedSpots) : nil
        let selected = groups[view.source]?.first
        let list = items.filter { $0.id != lead?.article.id }
        let pins = (catalog.shows.isEmpty ? Array(names.prefix(4)) : catalog.shows).compactMap { groups[$0]?.first }
        return Group {
            if selected==nil && view.mode=="节目" {
                scrolling {
                    PodcastChapterBackfillEntry(workspace: ws)
                    HStack {
                        link("‹　返回单集"){change { $0.mode="首页" }}
                        Text("\(names.count) 档节目").font(.system(size:12)).foregroundStyle(Theme.muted)
                        Spacer()
                        choice("全部主题",topics,\.group)
                        link(view.orderByName ? "按名称 ↑":"最近更新 ↓"){ change { $0.orderByName.toggle() } }
                    }.padding(.bottom,24)
                    let ordered = view.orderByName ? names.sorted { $0.localizedStandardCompare($1) == .orderedAscending } : names
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:137),spacing:22)],alignment:.leading,spacing:34) {
                        ForEach(Array(ordered.prefix(view.limit)),id:\.self) { name in
                            if let entries = groups[name],let first=entries.first { showTile(first,entries.count).id(name) }
                        }
                    }.scrollTargetLayout()
                    more(names.count,"档")
                }
            } else {
                columns {
                    PodcastChapterBackfillEntry(workspace: ws)
                    if let selected {
                        let on = catalog.shows.contains(selected.showName)
                        HStack {
                            link("‹　返回"){catalog.back(ws)}
                            Spacer()
                            // By folder: the episodes may name their programme differently from the summary.
                            let folders = Set((groups[selected.showName] ?? []).compactMap(\.showFolder))
                            if let summary = ws.articles.first(where: { $0.isShowSummary && folders.contains($0.showFolder ?? "") }) {
                                link("阅读节目总结") { ws.open(summary) }
                            }
                            link(on ? "取消固定":"固定节目") {
                                if !on && catalog.shows.count>=4 { catalog.directory=true }
                                else { catalog.pin(selected.showName,podcast:true) }
                            }
                        }.padding(.bottom,22)
                        HStack(spacing:20) {
                            ShowArt(ws:ws,x:selected).frame(width:82,height:82)
                            VStack(alignment:.leading,spacing:6) {
                                Text(selected.showName).font(.system(size:24,weight:.bold))
                                Text(selected.shelfSubject+"　·　共 \(groups[selected.showName]?.count ?? 0) 期").foregroundStyle(Theme.muted)
                            }
                        }.padding(.bottom,32)
                    } else if let lead {
                        heading(lead.heading) { MaterialButton(workspace:ws,article:lead.article) }
                        podcastFeature(lead).padding(.top,22).padding(.bottom,26)
                    } else if !resume {
                        HStack {
                            link("‹　全部节目"){ws.resetFilters()}
                            Spacer()
                            choice("全部主题",topics,\.group)
                        }.padding(.bottom,18)
                    }
                    if !list.isEmpty || lead==nil {
                    heading(resume ? "最近更新" : "\(list.count) 期单集"){
                        if resume && width>=770 { link("全部单集"){change { $0.mode="单集" }} }
                        else { link("节目目录"){change { $0.source="";$0.mode="节目" };catalog.parent=nil} }
                    }
                    ForEach(Array(list.prefix(view.limit))) { x in details(x).id(x.id) }
                    more(list.count,"期")
                    }
                    if let selected {
                        let folders = Set((groups[selected.showName] ?? []).compactMap(\.showFolder))
                        let roundups = ws.articles.filter { $0.isRoundup && folders.contains($0.showFolder ?? "") }
                            .sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
                        if !roundups.isEmpty {
                            heading("主题综述") { Text("\(roundups.count) 篇").font(.system(size:12)).foregroundStyle(Theme.muted) }.padding(.top,30)
                            ForEach(roundups) { x in details(x).id(x.id) }
                        }
                    }
                } rail:{
                    heading("我的节目"){link("全部 \(groups.count) 档　›"){change { $0.source="";$0.mode="节目" };catalog.parent=nil}}
                    HStack {
                        Text(catalog.shows.isEmpty ? "近期更新" : "固定节目").font(.system(size:12)).foregroundStyle(Theme.muted)
                        Spacer()
                        link("管理"){ catalog.directory=true }
                    }.padding(.top,8).padding(.bottom,5)
                    LazyVGrid(columns:[GridItem(.flexible(),spacing:14),GridItem(.flexible())],alignment:.leading,spacing:17) {
                        ForEach(pins) { x in showTile(x,groups[x.showName]?.count ?? 0) }
                    }.frame(maxWidth:254,alignment:.leading)
                    HStack {Text("按主题浏览");Spacer();Text("节目数")}.font(.system(size:12)).foregroundStyle(Theme.muted).padding(.top,16).padding(.bottom,8)
                    ForEach(topics,id:\.self){ t in
                        railItem(t,groups.values.filter { $0.contains { $0.shelfSubject==t } }.count,on:view.group==t) {
                            ws.resetFilters();catalog.view.group=t
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func podcastFeature(_ lead: ShelfCatalog.PodcastLead) -> some View {
        if case .reading(let article) = lead {
            let side = width < 770 ? 86.0 : min(184, max(128, (width + (width > 940 ? 212 : 176)) * 0.12))
            HStack(spacing: width < 940 ? 16 : 25) {
                Button { catalog.drill(article.showName,workspace:ws) } label: {
                    ShowArt(ws:ws,x:article).frame(width:side,height:side)
                }.accessibilityLabel("打开节目《\(article.showName)》")
                VStack(alignment:.leading, spacing:11) {
                    Text(article.showName+"　·　"+article.dateLabel).font(.system(size:12)).foregroundStyle(Theme.muted)
                    Button { ws.resumePodcastReading(article) } label: {
                        Text(article.title).font(.system(size:min(29,max(20,(width+212)*0.018)),weight:.bold))
                            .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                    }
                    if width >= 940 {
                        Text(article.summary).font(.system(size:14)).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                    Button { ws.resumePodcastReading(article) } label: {
                        Label("继续阅读", systemImage:"text.alignleft")
                            .font(.system(size:13,weight:.semibold))
                            .foregroundStyle(prefs.accent)
                    }.padding(.top,width >= 940 ? 19 : 14)
                }
            }
        } else {
            PodcastFeature(ws:ws,x:lead.article,width:width)
        }
    }

    func showTile(_ x:Article,_ count:Int)->some View {
        Button { catalog.drill(x.showName,workspace:ws) } label:{
            VStack(alignment:.leading,spacing:3) {
                ShowArt(ws:ws,x:x).aspectRatio(1,contentMode:.fit).padding(.bottom,4)
                Text(x.showName).font(.system(size:13,weight:.semibold)).lineLimit(1)
                Text("\(count) 期").font(.system(size:12)).foregroundStyle(Theme.muted)
            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
        }.help(x.showName).contextMenu {
            Button(catalog.shows.contains(x.showName) ? "取消固定":"固定节目") {
                if !catalog.shows.contains(x.showName) && catalog.shows.count>=4 {catalog.directory=true}
                else {catalog.pin(x.showName,podcast:true)}
            }
        }
    }

    @ViewBuilder func conferences(_ items:[Article],_ all:[Article])->some View {
        let grouped = Dictionary(grouping:all,by:\.edition)
        if let entries = grouped[view.source],let x=entries.first {
            // The summary comes first, then the sessions in the order of the program where it is known.
            let numbers = catalog.order
            let ordered = entries.contains { $0.meta.agendaOrder != nil } ? items.enumerated().sorted { left, right in
                func place(_ item:Article)->Int { item.meta.agendaOrder == 0 ? 0 : numbers[item.id] ?? .max }
                return (place(left.element),left.offset) < (place(right.element),right.offset)
            }.map(\.element) : items
            let family = grouped.values.compactMap(\.first).filter { $0.seriesName==x.seriesName }.sorted { $0.eventYear>$1.eventYear }
            // What was written about the meeting and is no session of it, the summary of the whole first.
            let shown = Set(entries.map(\.id))
            let about = ws.articles.filter { $0.isMeetingSummary && $0.edition == x.edition && !shown.contains($0.id) }
                .sorted { ($0.meta.agendaOrder ?? .max, $0.title) < ($1.meta.agendaOrder ?? .max, $1.title) }
            let whole = about.first { $0.meta.agendaOrder == 0 || $0.documents.first?.markdown.contains("## 大会总结") == true }
            columns {
                HStack {
                    link("‹　返回会议书架"){catalog.back(ws)}
                    Spacer()
                    if let whole { link("阅读大会总结") { ws.open(whole) } }
                    if ws.isLocal,ws.jobs != nil {
                        MeetingButton(workspace:ws,articles:entries)
                        MeetingSummaryButton(workspace:ws,articles:entries)
                    }
                    Text(x.shelfSubject).font(.caption).foregroundStyle(Theme.muted)
                }.padding(.bottom,24)
                Text(x.edition).font(.system(size:24,weight:.bold))
                Text(items.count==entries.count ? "共 \(items.count) 篇资料":"\(items.count) / \(entries.count) 篇匹配")
                    .foregroundStyle(Theme.muted).padding(.top,6).padding(.bottom,33)
                ForEach(Array(ordered.prefix(view.limit))){ a in details(a).id(a.id) }
                more(items.count,"篇")
                if !about.isEmpty {
                    heading("总结与小结") { Text("\(about.count) 篇").font(.system(size:12)).foregroundStyle(Theme.muted) }.padding(.top,30)
                    ForEach(about) { a in details(a).id(a.id) }
                }
            } rail:{
                heading("同系列会议"){EmptyView()}.padding(.bottom,14)
                ForEach(family){ year in
                    railItem(year.eventYear.isEmpty ? "年份未知":year.eventYear+" 年",grouped[year.edition]?.count ?? 0,on:year.edition==x.edition){
                        ws.shelfQuery="";change { $0.source=year.edition }
                    }
                }
            }
        } else {
            let results = Dictionary(grouping:items,by:\.edition)
            let keys = orderedUnique(items.map(\.edition)).sorted { (results[$0]?.first?.eventYear ?? "") > (results[$1]?.first?.eventYear ?? "") }
            let first = keys.prefix(view.limit).compactMap { results[$0]?.first }
            let years = orderedUnique(first.map{ $0.eventYear.isEmpty ? "年份未知":$0.eventYear })
            scrolling {
                ViewThatFits(in:.horizontal){
                    HStack { conferenceFilters(all,keys.count); Spacer(); conferenceModes }
                    VStack(alignment:.leading) {
                        ScrollView(.horizontal){conferenceFilters(all,keys.count)}.scrollIndicators(.never)
                        conferenceModes
                    }
                }.padding(.bottom,19)
                if view.mode=="演讲" {
                    ForEach(Array(items.prefix(view.limit))){ x in details(x).id(x.id) }
                    more(items.count,"篇")
                } else {
                    ForEach(years,id:\.self) { year in
                        let matches = first.filter{ ($0.eventYear.isEmpty ? "年份未知":$0.eventYear)==year }
                        let count = results.values.filter { ($0.first?.eventYear ?? "").isEmpty ? year=="年份未知":$0.first?.eventYear==year }.count
                        HStack {
                            Text(year=="年份未知" ? year:year+" 年").font(.system(size:18,weight:.bold))
                            Text("\(count) 场").font(.system(size:12)).foregroundStyle(Theme.muted)
                        }.frame(height:36).padding(.bottom,view.mode=="目录" ? 0:8)
                        if view.mode=="目录" {
                            ForEach(matches){ x in
                                Button {catalog.drill(x.edition,workspace:ws)} label:{
                                    HStack(spacing:14) {
                                        RoundedRectangle(cornerRadius:2).fill(Meeting(id:x.seriesName,articles:[]).color).frame(width:8,height:25)
                                        Text(x.seriesName).font(.latinSerif("Georgia-Bold",16))
                                        Spacer()
                                        Text(x.shelfSubject).frame(width:165,alignment:.leading)
                                        Text("\(results[x.edition]?.count ?? 0) 篇").frame(width:72,alignment:.leading)
                                        Image(systemName:"chevron.right")
                                    }.font(.system(size:12)).padding(.horizontal,8).frame(height:54).contentShape(Rectangle())
                                }.id(x.id)
                                rule
                            }
                        } else {
                            LazyVGrid(columns:[GridItem(.adaptive(minimum:width<940 ? 141:150),spacing:20)],alignment:.leading,spacing:29) {
                                ForEach(matches){ x in
                                    MeetingTile(x:x,count:results[x.edition]?.count ?? 0,total:grouped[x.edition]?.count ?? 0){
                                        catalog.drill(x.edition,workspace:ws)
                                    }.id(x.id)
                                }
                            }.scrollTargetLayout()
                        }
                        Color.clear.frame(height:30)
                    }
                    more(keys.count,"场")
                }
            }
        }
    }
    func conferenceFilters(_ all:[Article],_ n:Int)->some View {
        HStack(spacing:10) {
            choice("全部年份",orderedUnique(all.map(\.eventYear)).sorted(by:>),\.year)
            choice("全部主题",topicsForShelf(all),\.group)
            choice("全部系列",orderedUnique(all.map(\.seriesName)).sorted(),\.family)
            Text("\(n) 场").font(.system(size:12)).foregroundStyle(Theme.muted)
            if ws.isLocal,ws.jobs != nil { MeetingButton(workspace:ws,articles:[]) }
        }.fixedSize()
    }
    var conferenceModes:some View {
        HStack(spacing:0) {
            ForEach(["首页","目录","演讲"],id:\.self){ name in
                Button { change { $0.mode=name } } label:{
                    Text(name=="首页" ? "总览":name)
                        .font(.system(size:13,weight:view.mode==name ? .semibold:.regular))
                        .foregroundStyle(view.mode==name ? prefs.accent:Theme.muted)
                        .frame(width:54,height:28)
                        .background(view.mode==name ? Theme.soft:Color.clear,in:.rect(cornerRadius:6))
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("meeting.mode." + name)
                .accessibilityAddTraits(view.mode == name ? .isSelected : [])
            }
        }.padding(3).background(Theme.sidebar,in:.rect(cornerRadius:9))
    }
}

struct MeetingTile:View {
    let x:Article
    let count:Int
    let total:Int
    let action:()->Void
    @Environment(ReaderPreferences.self) var prefs
    @State private var hover = false
    var body:some View {
        let m = Meeting(id:x.seriesName,articles:[x])
        let longest = x.seriesName.split(separator:" ").map(\.count).max() ?? 1
        Button(action:action) {
            VStack(alignment:.leading,spacing:10) {
                RoundedRectangle(cornerRadius:8).fill(m.color).aspectRatio(0.87,contentMode:.fit)
                    .overlay {
                        GeometryReader { geo in
                            VStack(alignment:.leading,spacing:4) {
                                Text(m.lines).font(.latinSerif("Georgia-Bold",min(29,geo.size.width*min(0.156,1.14/CGFloat(longest)))))
                                    .minimumScaleFactor(0.5).lineLimit(3).multilineTextAlignment(.leading)
                                Spacer()
                                Text(x.eventYear).font(.custom("Georgia-Bold",size:13)).tracking(1)
                            }.padding(geo.size.width*0.10).foregroundStyle(.white)
                        }
                    }.overlay { RoundedRectangle(cornerRadius:8).stroke(hover ? prefs.signal:Color.clear,lineWidth:2).padding(-3) }
                HStack(spacing:8) {
                    Text(count==total ? "\(count) 篇资料":"\(count) / \(total) 篇匹配")
                    Image(systemName:"chevron.right").imageScale(.small)
                }.font(.system(size:12)).frame(height:18).foregroundStyle(Theme.muted)
            }.contentShape(Rectangle())
        }.onHover {hover=$0}.help(x.edition)
    }
}

private struct PodcastChapterBackfillEntry: View {
    let workspace: Workspace
    @State private var showing = false

    var body: some View {
        if workspace.isLocal, workspace.jobs != nil {
            ProfileRow(title: "补齐章节短标题", symbol: "list.bullet.indent", id: "shelf.chapterBackfill") {
                showing = true
            }
            .padding(.bottom, 14)
            .sheet(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("补齐章节短标题").font(.title2.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button("关闭") { showing = false }
                    }
                    .buttonStyle(.automatic)
                    .padding([.horizontal, .top], 20)
                    ScrollView {
                        ChapterBackfillView(workspace: workspace)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 20)
                    }
                }
                .frame(minWidth: 340, idealWidth: 620, minHeight: 320, idealHeight: 580)
                .foregroundStyle(Theme.ink)
                .background(Theme.paper)
            }
        }
    }
}
