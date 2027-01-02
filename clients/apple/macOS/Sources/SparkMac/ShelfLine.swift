import SwiftUI

struct ShelfLine:View {
    let ws:Workspace
    let item:Article
    let number:Int
    var previewItems: [Article] = []
    @Environment(ReaderPreferences.self) var prefs
    @Environment(EpisodeSupplementMenu.self) private var episodeMenu: EpisodeSupplementMenu?
    @State private var hover = false
    var news:Bool { item.kind=="信息" }
    var drill:Bool { !ws.catalog.view.source.isEmpty }
    var read:Bool { news || item.kind == "会议" ? ws.isRead(item) : ws.catalog.seen.contains(item.id) }
    var stamp:String {
        if item.kind == "会议", ws.catalog.view.mode == "首页", !drill,
           let date = item.meta.collected ?? item.modified {
            return date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
        }
        if news {
            guard let d=item.meta.published ?? item.modified else {return item.dateLabel}
            if Calendar.current.startOfDay(for:d)==d { return "" }
            return d.formatted(.dateTime.hour(.twoDigits(amPM:.omitted)).minute(.twoDigits).locale(Locale(identifier:"zh_CN")))
        }
        return drill ? "":item.eventYear
    }
    var subtitle:String {
        if news {return [item.sourceWord,item.summary].filter{!$0.isEmpty}.joined(separator:"　·　")}
        let meta = [drill ? "" : item.edition, item.meta.speaker, item.meta.format].filter{!$0.isEmpty}
        return meta.isEmpty ? item.summary:meta.joined(separator:"　·　")
    }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:16) {
                if item.kind=="会议" && (drill || ws.catalog.view.mode != "首页") {
                    Text(item.meta.agendaOrder == 0 ? "总" : String(format:"%02d",number)).font(.system(size: 15).monospacedDigit()).foregroundStyle(Theme.muted).frame(width:28,alignment:.leading)
                }
                Button { ws.open(item) } label:{
                    HStack(spacing:16) {
                        if news { Circle().fill(read ? Color.clear:prefs.signal).frame(width:7,height:7) }
                        
                        VStack(alignment:.leading,spacing:6) {
                            Text(item.title).font(.system(size:17,weight:read ? .regular:.semibold)).lineLimit(news ? 1 : 2).frame(minHeight:25)
                                .foregroundStyle(read ? Theme.muted:Theme.ink)
                            Text(subtitle).font(.system(size:14)).foregroundStyle(Theme.muted).frame(minHeight:21)
                        }.lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                        Text(stamp).font(.system(size:12)).foregroundStyle(Theme.muted).fixedSize()
                    }.padding(.vertical,news ? 18:17).contentShape(Rectangle())
                }
                if item.kind == "会议" {
                    Button("演讲速读", systemImage: "doc.text.magnifyingglass") { ws.catalog.preview(item, in: previewItems) }
                        .labelStyle(.iconOnly).foregroundStyle(Theme.muted).help("演讲速读")
                }
                MaterialButton(workspace:ws,article:item)
            }
            Rectangle().fill(Theme.rule).frame(height:1)
        }.padding(.horizontal,10).background(hover ? Theme.sidebar:Color.clear,in:.rect(cornerRadius:7)).padding(.horizontal,-10)
            .onHover {hover=$0}
            .contextMenu {
                ShareArticleButton(ws: ws, x: item)
                episodeMenu?.buttons(for: item, in: ws)
                FoldMenu(ws: ws, x: item)
                TrashArticleButton(ws: ws, x: item)
            }
    }
}
