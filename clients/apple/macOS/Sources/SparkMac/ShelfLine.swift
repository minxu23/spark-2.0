import SwiftUI

struct ShelfLine:View {
    let ws:Workspace
    let item:Article
    let number:Int
    @Environment(ReaderPreferences.self) var prefs
    @Environment(EpisodeSupplementMenu.self) private var episodeMenu: EpisodeSupplementMenu?
    @State private var hover = false
    var news:Bool { item.kind=="信息" }
    var pod:Bool { item.kind=="播客" }
    var drill:Bool { !ws.catalog.view.source.isEmpty }
    var read:Bool { ws.catalog.seen.contains(item.id) }
    var stamp:String {
        if news {
            guard let d=item.meta.published ?? item.modified else {return item.dateLabel}
            if Calendar.current.startOfDay(for:d)==d { return "" }
            return d.formatted(.dateTime.hour(.twoDigits(amPM:.omitted)).minute(.twoDigits).locale(Locale(identifier:"zh_CN")))
        }
        if pod {return item.dateLabel}
        return drill ? "":item.eventYear
    }
    var subtitle:String {
        if news {return [item.sourceWord,item.summary].filter{!$0.isEmpty}.joined(separator:"　·　")}
        if pod {
            let seconds = Int(ws.catalog.audio.elapsed(item))
            return [drill ? item.meta.speaker:item.showName,item.meta.seconds>0 ? "\(item.meta.seconds/60) 分钟":"",
                    seconds>0 ? "已听 "+ShelfPlayer.stamp(Double(seconds)):"",item.summary]
                .filter{!$0.isEmpty}.joined(separator:"　·　")
        }
        let meta = [item.meta.speaker,item.meta.format,drill ? "":item.seriesName].filter{!$0.isEmpty}
        return meta.isEmpty ? item.summary:meta.joined(separator:"　·　")
    }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:16) {
                if item.kind=="会议" {
                    Text(item.meta.agendaOrder == 0 ? "总" : String(format:"%02d",number)).font(.latinSerif("Georgia-Italic",17)).foregroundStyle(Theme.muted).frame(width:28,alignment:.leading)
                }
                if pod && drill && item.track(ws.local) != nil {
                    Button { ws.catalog.audio.toggle(item,library:ws.local) } label:{
                        Image(systemName:ws.catalog.audio.active==item.id && ws.catalog.audio.playing ? "pause.fill":"play.fill")
                            .font(.system(size:11)).foregroundStyle(prefs.control).frame(width:30,height:30).overlay{Circle().stroke(Theme.rule)}
                    }.help("播放或暂停")
                }
                if pod && !drill {
                    if item.track(ws.local) != nil {
                        Button { ws.catalog.audio.toggle(item,library:ws.local) } label: {
                            ShowArt(ws:ws,x:item).frame(width:47,height:47)
                                .overlay {
                                    if hover {
                                        Image(systemName:ws.catalog.audio.active==item.id && ws.catalog.audio.playing ? "pause.fill":"play.fill")
                                            .foregroundStyle(.white).frame(width:30,height:30).background(.black.opacity(0.6),in:Circle())
                                    }
                                }
                        }.help("播放或暂停").accessibilityLabel("播放或暂停"+item.title)
                    } else {
                        Button { ws.catalog.drill(item.showName,workspace:ws) } label: { ShowArt(ws:ws,x:item).frame(width:47,height:47) }
                            .accessibilityLabel("打开节目《\(item.showName)》")
                    }
                }
                Button { ws.open(item) } label:{
                    HStack(spacing:16) {
                        if news { Circle().fill(read ? Color.clear:prefs.signal).frame(width:7,height:7) }
                        
                        VStack(alignment:.leading,spacing:6) {
                            Text(item.title).font(.system(size:17,weight:read ? .regular:.semibold)).frame(minHeight:25)
                                .foregroundStyle(read ? Theme.muted:Theme.ink)
                            Text(subtitle).font(.system(size:14)).foregroundStyle(Theme.muted).frame(minHeight:21)
                        }.lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                        Text(stamp).font(.system(size:12)).foregroundStyle(Theme.muted).fixedSize()
                    }.padding(.vertical,pod && !drill || news ? 18:17).contentShape(Rectangle())
                }
                MaterialButton(workspace:ws,article:item)
            }
            Rectangle().fill(Theme.rule).frame(height:1)
        }.padding(.horizontal,10).background(hover ? Theme.sidebar:Color.clear,in:.rect(cornerRadius:7)).padding(.horizontal,-10)
            .onHover {hover=$0}
            .contextMenu {
                ShareArticleButton(ws: ws, x: item)
                episodeMenu?.buttons(for: item, in: ws)
                TrashArticleButton(ws: ws, x: item)
            }
    }
}

struct PodcastFeature:View {
    let ws:Workspace
    let x:Article
    let width:CGFloat
    @Environment(ReaderPreferences.self) var prefs
    var body:some View {
        let side = width<770 ? 86.0 : min(184,max(128,(width+(width>940 ? 212:176))*0.12))
        HStack(spacing:width<940 ? 16:25) {
            Button { ws.catalog.drill(x.showName,workspace:ws) } label:{ ShowArt(ws:ws,x:x).frame(width:side,height:side) }
                .accessibilityLabel("打开节目《\(x.showName)》")
            VStack(alignment:.leading,spacing:11) {
                Text(x.showName+"　·　"+x.dateLabel).font(.system(size:12)).foregroundStyle(Theme.muted)
                Button {ws.open(x)} label:{
                    Text(x.title).font(.system(size:min(29,max(20,(width+212)*0.018)),weight:.bold))
                        .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                }
                if width>=940 { Text(x.summary).font(.system(size:14)).foregroundStyle(Theme.muted).lineLimit(2) }
                HStack(spacing:20) {
                    if x.track(ws.local) != nil {
                        ShelfPlayer(workspace:ws,article:x,mini:false)
                        Button("读文稿"){ws.open(x)}.font(.system(size:13,weight:.semibold)).foregroundStyle(prefs.accent)
                    } else {
                        Button { ws.open(x) } label: {
                            HStack(spacing:9) {
                                Image(systemName:"text.alignleft").font(.system(size:14,weight:.medium))
                                    .foregroundStyle(Theme.onControl).frame(width:34,height:34).background(prefs.control,in:Circle())
                                Text(ws.savedSpots[x.id]?.canResume != true ? "读文稿" : "继续阅读")
                                    .font(.system(size:13,weight:.semibold)).foregroundStyle(prefs.accent)
                            }
                        }
                        if x.meta.seconds > 0 {
                            Text("\(x.meta.seconds/60) 分钟").font(.system(size:12)).foregroundStyle(Theme.muted)
                        }
                        if let url=x.meta.episodeURL {
                            Link("原节目 ↗",destination:url).font(.system(size:13,weight:.medium)).foregroundStyle(prefs.accent)
                        }
                        Spacer(minLength:0)
                    }
                }.padding(.top,width>=940 ? 19:14).padding(.trailing,6)
            }
        }
    }
}

struct ShowArt:View {
    let ws:Workspace
    let x:Article
    @State private var image:NSImage?
    static let names=["声东击西","硅谷 101","知行小酒馆","科技早知道","忽左忽右","无人知晓"]
    static func variantIndex(_ name:String,catalog:ShelfCatalog) -> Int {
        names.firstIndex(of:name) ?? 6 + (catalog.artwork[name] ?? 0)
    }
    private var index:Int {Self.variantIndex(x.showName,catalog:ws.catalog)}
    private func color(_ value:Int)->Color {Color(red:Double(value>>16)/255,green:Double(value>>8 & 255)/255,blue:Double(value & 255)/255)}
    var body:some View {
        let n=index
        let custom = n >= 6
        let i = custom ? (n + n / 7) % 6 : n
        let fg = custom ? color(i==4 ? 0x352e22:0xfff1cf) : color([0xffd49a,0xfff2da,0xffdfa2,0xe1d9ff,0x392e26,0xf0bb97][i])
        let variant = x.showName.hasSuffix(" · 对谈")
        let title = variant ? String(x.showName.dropLast(5)) : x.showName.replacing(/\s+podcast$/.ignoresCase(),with:"")
        Rectangle().fill(color([0x224967,0xb64932,0x27564d,0x554d79,0xe1b865,0x323437][i]))
            .overlay {
                if let image {Image(nsImage:image).resizable().scaledToFill()}
                else {
                    Canvas { ctx,size in
                        ctx.scaleBy(x:size.width/150,y:size.height/150)
                        if custom { Self.illustrate(&ctx,n,fg); return }
                        for j in 0..<[28,14,12,17,15,22][i] {
                            let n=Double(j)
                            var path=Path()
                            switch i {
                            case 0:
                                let h=14+sin(n*0.28)*13+n*0.8
                                path.addEllipse(in:CGRect(x:-25,y:-h,width:50,height:h*2))
                                path=path.applying(CGAffineTransform(translationX:12+n*3,y:111).rotated(by:-0.524))
                            case 1:
                                let y=145-n*4
                                path.addLines([CGPoint(x:-6,y:y),CGPoint(x:46,y:y-36),CGPoint(x:79,y:y-21),CGPoint(x:154,y:y-82)])
                            case 2:
                                let r=52-n*4
                                path.addEllipse(in:CGRect(x:71+n*3-r,y:122-r,width:2*r,height:2*r))
                            case 3:
                                path.move(to:CGPoint(x:-5,y:145-n*3))
                                path.addQuadCurve(to:CGPoint(x:87,y:106),control:CGPoint(x:45,y:42+n*4))
                                path.addQuadCurve(to:CGPoint(x:160,y:64+n*4),control:CGPoint(x:129,y:170-n*4))
                            case 4:
                                path.addRect(CGRect(x:-42,y:-42,width:85,height:85))
                                path=path.applying(CGAffineTransform(translationX:74,y:120).rotated(by:n*0.087))
                            default:
                                path.move(to:CGPoint(x:n*7,y:161))
                                path.addQuadCurve(to:CGPoint(x:78,y:116),control:CGPoint(x:55,y:123))
                                path.addQuadCurve(to:CGPoint(x:80+n*5,y:58),control:CGPoint(x:101,y:109))
                            }
                            ctx.stroke(path,with:.color(fg),lineWidth:1.2)
                        }
                    }.overlay(alignment:.topLeading) {
                        GeometryReader { geo in
                            let scale = geo.size.width/150
                            VStack(alignment:.leading,spacing:2*scale) {
                                Text(title).font(.system(size:(custom || i==3 ? 22:26)*scale,weight:.bold)).lineLimit(1).minimumScaleFactor(0.35)
                                Text(!custom ? ["EAST WEST","SILICON VALLEY","TAVERN","TECH EARLY","HISTORY","BEYOND"][i] : (variant ? "人物对谈":"PODCAST"))
                                    .font(.system(size:(custom ? 13:8)*scale)).tracking(custom ? 0:1.5*scale).lineLimit(1)
                            }.padding(13*scale).foregroundStyle(fg)
                        }
                    }
                }
            }.clipShape(.rect(cornerRadius:7))
            .task(id:x.id) {
                image=nil
                if let asset=x.attachment(x.meta.cover,library:ws.local,type:"image/"),
                   let bytes=try? await asset.read(),!Task.isCancelled {image=NSImage(data:bytes)}
            }
    }

    static func illustrate(_ ctx:inout GraphicsContext,_ index:Int,_ ink:Color) {
        let motif = index%5
        for j in 0..<[10,15,11,12,12][motif] {
            let n=Double(j)
            var p=Path()
            switch motif {
            case 0:
                let r=50-n*3
                p.addEllipse(in:CGRect(x:44+n*7-r,y:129-r,width:2*r,height:2*r))
            case 1:
                let x=n*12-20
                p.addLines([CGPoint(x:x,y:160),CGPoint(x:x+35,y:83),CGPoint(x:x+68,y:161)])
            case 2:
                p.addEllipse(in:CGRect(x:-69,y:-31,width:138,height:62))
                p=p.applying(CGAffineTransform(translationX:92,y:134).rotated(by:n*11*Double.pi/180))
            case 3:
                let y=149-n*4
                p.addLines([CGPoint(x:0,y:y),CGPoint(x:38,y:y),CGPoint(x:65,y:y-24),CGPoint(x:112,y:y-24),CGPoint(x:150,y:y-48)])
            default:
                let cy=Double(154-index%4*24)-n*3
                p.move(to:CGPoint(x:-8,y:88+n*6))
                p.addQuadCurve(to:CGPoint(x:80,y:106+n*4),control:CGPoint(x:58,y:cy))
                p.addQuadCurve(to:CGPoint(x:170,y:76+n*6),control:CGPoint(x:102,y:212+n*8-cy))
            }
            ctx.stroke(p,with:.color(ink),lineWidth:1)
        }
    }
}
