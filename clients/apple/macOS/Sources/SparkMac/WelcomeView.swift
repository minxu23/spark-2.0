import SwiftUI

struct WelcomeView: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.colorScheme) private var scheme
    let session: LibrarySession

    var body: some View {
        GeometryReader { size in
            let narrow = size.size.width < 900
            let width = size.size.width * (narrow ? 0.36 : 0.46)
            HStack(spacing:0) {
                VStack(alignment:.leading, spacing: size.size.height * 0.04) {
                    HStack(spacing:9) {
                        SparkMark().fill(prefs.signal).frame(width:26,height:26)
                        Text("Spark").font(.custom("Georgia-Bold",size:23))
                    }
                    Text("从你的资料，\n开始阅读。")
                        .font(.custom("Songti SC Bold",size:min(52,size.size.width * 0.03,size.size.height * 0.05)))
                        .lineSpacing(8).fixedSize()
                    Spacer()
                }
                .padding(.leading,size.size.width * 0.05)
                .padding(.top,size.size.height * 0.09)
                .frame(width:width,alignment:.leading)
                .background {
                    if let url = Bundle.module.url(forResource:"海边书房",withExtension:"png"),
                       let art = NSImage(contentsOf:url) {
                        Image(nsImage:art).resizable().scaledToFill()
                        .frame(width:width,height:size.size.height).clipped()
                        .mask(LinearGradient(stops:[.init(color:.clear,location:0.32),.init(color:.black,location:0.6)],startPoint:.top,endPoint:.bottom))
                        .mask(RadialGradient(colors:[.black,.black,.clear],center:UnitPoint(x:0,y:0.81),startRadius:0,endRadius:width))
                        .opacity(scheme == .dark ? 0.68 : 1)
                    }
                }
                VStack(alignment:.leading,spacing:0) {
                    Text("把资料加入书架").font(.system(size:narrow ? 23 : 26,weight:.bold)).padding(.bottom,14)
                    Text("先添加一个来源，以后可以在同一个书架里查找所有资料。")
                        .font(.system(size:14)).foregroundStyle(Theme.muted).padding(.bottom,14)
                    Button { session.choose() } label: {
                        option("folder","打开本机笔记库","使用已有 Markdown 文件夹，或在选取窗口中新建文件夹。")
                    }.buttonStyle(.plain).disabled(session.busy)
                    option("externaldrive.connected.to.line.below","连接 Spark Team","团队资料库配对尚未开放。",available:false)
                    option("cloud","登录 Spark Cloud","云端空间登录尚未开放。",available:false)
                    Text("本机使用无需账号。确认打开前只检查目录和文件数量。")
                        .font(.system(size:13)).foregroundStyle(Theme.muted).padding(.top,20)
                    Button(session.workspace.isLocal ? "返回当前资料库" : "浏览示例资料") {
                        if session.workspace.isLocal { session.resumeLibrary() }
                        else { session.showDemo() }
                    }
                        .buttonStyle(.plain).foregroundStyle(prefs.accent)
                        .frame(maxWidth:.infinity).padding(.top,12)
                }.frame(maxWidth:580).padding(.horizontal,narrow ? 23 : size.size.width * 0.045)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }.background(Theme.paper).foregroundStyle(Theme.ink)
    }

    private func option(_ symbol:String,_ title:String,_ subtitle:String,available:Bool = true) -> some View {
        HStack(spacing:16) {
            Image(systemName:symbol).font(.system(size:21)).frame(width:28)
                .foregroundStyle(available ? prefs.signal : Theme.muted)
            VStack(alignment:.leading,spacing:8) {
                Text(title).font(.system(size:16,weight:.semibold))
                Text(subtitle).foregroundStyle(Theme.muted).font(.system(size:13)).fixedSize(horizontal:false,vertical:true)
            }
            Spacer()
            Image(systemName:available ? "chevron.right" : "lock").foregroundStyle(Theme.muted)
        }.padding(.vertical,20).contentShape(Rectangle())
            .overlay(alignment:.bottom) { Rectangle().fill(Theme.rule).frame(height:1) }
    }
}
