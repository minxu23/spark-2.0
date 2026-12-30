import SwiftUI

struct WelcomeView: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.colorScheme) private var scheme
    @State private var service: ServiceSource?
    let session: LibrarySession
    var openExample: (() -> Void)?

    private enum ServiceSource: Identifiable {
        case team, cloud

        var id: Self { self }

        var connectionMethod: String {
            switch self {
            case .team: "设备配对码"
            case .cloud: "访问令牌"
            }
        }
    }

    // A connection made here has no local library to open, so offer a way in.
    private var connected: Bool { !session.workspace.isLocal && !session.workspace.services.isEmpty }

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
                        .font(.system(size:min(52,size.size.width * 0.032,size.size.height * 0.05),weight:.bold))
                        .lineSpacing(8).fixedSize()
                    Spacer()
                }
                .padding(.leading,size.size.width * 0.05)
                .padding(.top,size.size.height * 0.09)
                .frame(width:width,alignment:.leading)
                .background {
                    if let url = Bundle.spark.url(forResource:"海边书房",withExtension:"png"),
                       let art = NSImage(contentsOf:url) {
                        Image(nsImage:art).resizable().scaledToFill()
                        .frame(width:width,height:size.size.height).clipped()
                        .mask(LinearGradient(stops:[.init(color:.clear,location:0.32),.init(color:.black,location:0.6)],startPoint:.top,endPoint:.bottom))
                        .mask(LinearGradient(stops:[.init(color:.black,location:0.7),.init(color:.clear,location:1)],startPoint:.leading,endPoint:.trailing))
                        .opacity(scheme == .dark ? 0.68 : 1)
                    }
                }
                if let articles = session.opening, !articles.isEmpty {
                    @Bindable var session = session
                    OpeningShelf(articles: articles, selection: $session.openingSelection,
                                 paragraph: $session.openingParagraph, cancel: session.cancel)
                } else {
                    sources(narrow: narrow)
                }
            }
        }.background(Theme.paper).foregroundStyle(Theme.ink)
            .sheet(item: $service) { source in
                ServicePanel(workspace: session.workspace, initialConnectionMethod: source.connectionMethod)
            }
    }

    private func sources(narrow: Bool) -> some View {
        VStack(alignment:.leading,spacing:0) {
            Group {
                Text("把资料加入书架").font(.system(size:narrow ? 23 : 26,weight:.bold)).padding(.bottom,14)
                Text(connected
                     ? "已连接 \(session.workspace.services.map(\.name).formatted(.list(type: .and)))。可以直接进入，也可以继续添加来源。"
                     : "先添加一个来源，以后可以在同一个书架里查找所有资料。")
                    .font(.system(size:14)).foregroundStyle(Theme.muted).padding(.bottom,14)
                Button { session.choose() } label: {
                    option("folder","打开本机笔记库","使用已有 Markdown 文件夹，或在选取窗口中新建文件夹。", primary: !connected)
                }.buttonStyle(.plain).keyboardShortcut(connected ? nil : .defaultAction).disabled(session.busy)
                    .accessibilityIdentifier("library.open")
                Button { service = .team } label: {
                    serviceOption("server.rack", "Spark Team", "team", "使用服务地址和设备配对码。")
                }.buttonStyle(.plain).tint(nil)
                    .accessibilityIdentifier("welcome.service.team")
                Button { service = .cloud } label: {
                    serviceOption("cloud", "Spark Cloud", "cloud", "使用服务地址和访问令牌。")
                }.buttonStyle(.plain).tint(nil)
                    .accessibilityIdentifier("welcome.service.cloud")
                Text("本机使用无需账号。确认打开前只检查目录和文件数量。")
                    .font(.system(size:13)).foregroundStyle(Theme.muted).padding(.top,20)
                if !session.workspace.isLocal {
                    Text("打开本机笔记库后，需要重新连接远端服务。")
                        .font(.system(size:13)).foregroundStyle(Theme.muted).padding(.top,6)
                }
            }.disabled(session.busy)
            if session.opening != nil {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在打开资料库…")
                    Button("取消打开", action: session.cancel)
                        .onExitCommand(perform: session.cancel)
                }
                .font(.callout)
                .padding(.top, 12)
            } else if connected {
                Button("进入 Spark", action: enterConnected)
                    .buttonStyle(.borderedProminent).tint(Theme.controlBlue).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("welcome.enter")
                    .frame(maxWidth:.infinity).padding(.top,14)
            } else {
                Button(session.workspace.isLocal ? "返回当前资料库" : "浏览示例资料") {
                    if session.workspace.isLocal { session.resumeLibrary() }
                    else if let openExample { openExample() }
                    else { session.showDemo() }
                }
                    .buttonStyle(.link).foregroundStyle(prefs.accent)
                    .frame(maxWidth:.infinity).padding(.top,12)
            }
        }.frame(maxWidth:580).padding(.horizontal,narrow ? 23 : 25)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private func enterConnected() {
        session.workspace.go(.profile)
        // showDemo() replaces the workspace, which would drop the connection.
        if let openExample { openExample() } else { session.resumeLibrary() }
    }

    private func serviceOption(_ symbol: String, _ name: String, _ service: String, _ hint: String) -> some View {
        let link = session.workspace.services.first { $0.info.service == service }
        return option(symbol, link == nil ? "连接 " + name : name,
                      link.map { ProfileIdentity(link: $0).detail(in: session.workspace) } ?? hint)
    }

    private func option(_ symbol:String,_ title:String,_ subtitle:String, primary: Bool = false) -> some View {
        HStack(spacing:16) {
            Image(systemName:symbol).font(.system(size:21)).frame(width:28)
                .foregroundStyle(primary ? Theme.controlBlue : Theme.muted)
            VStack(alignment:.leading,spacing:8) {
                Text(title).font(.system(size:16,weight:.semibold))
                Text(subtitle).foregroundStyle(Theme.muted).font(.system(size:13)).fixedSize(horizontal:false,vertical:true)
            }
            Spacer()
            if primary {
                Text("打开…").font(.system(size: 13, weight: .medium)).fixedSize()
                    .foregroundStyle(Theme.onControl)
                    .padding(.horizontal, 14).frame(height: 28)
                    .background(Theme.controlBlue, in: .rect(cornerRadius: 7))
                    .accessibilityHidden(true)
            } else {
                Image(systemName:"chevron.right").foregroundStyle(Theme.muted)
            }
        }.padding(.vertical,23).contentShape(Rectangle())
            .overlay(alignment:.bottom) { Rectangle().fill(Theme.rule).frame(height:1) }
    }
}

struct MacLibraryCheck: View {
    let session: LibrarySession
    let phase: LibrarySession.Phase
    let cancel: () -> Void

    var body: some View {
        Group {
            if case .confirm(let preview) = phase, preview.sparkPrefix != nil {
                LibraryMigrationCheck(preview: preview, back: cancel, open: session.confirm)
                    .id(preview.location.storageID)
                    .frame(maxWidth: 920, maxHeight: 620)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    switch phase {
                    case .scanning:
                        progress("正在检查文件夹…", cancellable: true)
                    case .loading:
                        progress("正在建立本机索引…", cancellable: true)
                    case .stopping:
                        progress("正在等待当前资料库的任务停止…", cancellable: false)
                    case .confirm(let preview):
                        HStack {
                            Text("确认打开").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                            Spacer()
                            Button("关闭", systemImage: "xmark", action: cancel)
                                .labelStyle(.iconOnly).help("取消打开")
                        }
                        LibraryScanSummary(preview: preview)
                        Text(preview.files.isEmpty
                             ? "可直接打开空库，从收录资料或订阅开始。"
                             : "将在这台 Mac 建立检索索引。打开时保留原件与批注，资料留在本机。")
                            .foregroundStyle(Theme.muted)
                        HStack {
                            Button("重新选择…", action: session.choose)
                            Spacer()
                            Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                            Button("打开资料库", action: session.confirm)
                                .buttonStyle(.borderedProminent).tint(Theme.controlBlue).keyboardShortcut(.defaultAction)
                        }
                    case .failure(let message):
                        Text("无法打开资料库").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(message).foregroundStyle(Theme.muted)
                        HStack {
                            Spacer()
                            Button("返回", action: cancel).keyboardShortcut(.cancelAction)
                            Button("选择文件夹…", action: session.choose).buttonStyle(.borderedProminent).tint(Theme.controlBlue)
                        }
                    }
                }
                .padding(26)
                .frame(width: 510)
            }
        }
        .tint(nil)
        .background(Theme.paper, in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.16), radius: 20, y: 8)
        .accessibilityAddTraits(.isModal)
    }

    private func progress(_ title: String, cancellable: Bool) -> some View {
        HStack(spacing: 14) {
            ProgressView().controlSize(.small)
            Text(title).accessibilityIdentifier("library.check.progress")
            Spacer()
            if cancellable {
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
            }
        }
    }
}

private struct LibraryScanSummary: View {
    let preview: LibraryPreview

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: preview.location.folder.path)
                .textSelection(.enabled).lineLimit(3).truncationMode(.middle)
            Text("\(preview.files.count) 篇 Markdown · \(preview.assets.count) 个支持的附件")
                .accessibilityIdentifier("library.scan.count")
            if preview.attachments > preview.assets.count {
                Text("另有 \(preview.attachments - preview.assets.count) 个未列入附件清单的文件")
                    .foregroundStyle(Theme.muted)
            }
            if preview.skipped > 0 {
                Text("扫描跳过 \(preview.skipped) 项").foregroundStyle(Theme.muted)
            }
            Text("索引位置　只在内存里，不写入磁盘")
                .font(.caption).foregroundStyle(Theme.muted).textSelection(.enabled)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sidebar, in: .rect(cornerRadius: 10))
    }
}

enum LibraryMigrationAudit {
    struct Reference: Hashable, Sendable {
        let document: String
        let target: String
        var label: String { document + " → " + target }
    }

    struct Report: Sendable {
        let missing: [Reference]
        let skipped: Int
    }

    // Use the reader's path rules. Inspect explicit local Markdown and wiki links
    // plus the attachment fields parsed by the existing library loader.
    nonisolated static func check(_ preview: LibraryPreview) async throws -> Report {
        let library = try await LocalLibrary.load(preview)
        var missing = Set<Reference>()
        for article in library.articles {
            for doc in article.documents {
                try Task.checkCancellation()
                let inline = doc.markdown.matches(of: #/!?\[[^\]\n]*\]\(\s*(?:<([^>\n]+)>|([^\s)]+))/#)
                    .compactMap { match -> String? in
                        guard let target = match.1 ?? match.2 else { return nil }
                        return String(target)
                    }
                let wiki = doc.markdown.matches(of: #/\[\[([^\]\n|]+)(?:\|[^\]\n]*)?\]\]/#)
                    .map { String($0.1) }
                for link in inline + wiki + [doc.pdf, doc.video].compactMap({ $0 }) {
                    guard let target = LibraryAsset.resolve(link, from: doc.path),
                          LibraryAsset.types[(target as NSString).pathExtension.lowercased()] != nil,
                          library.assets[target] == nil else { continue }
                    missing.insert(Reference(document: doc.path, target: target))
                }
            }
        }
        return Report(missing: missing.sorted { $0.label < $1.label }, skipped: library.skipped)
    }
}

private struct LibraryMigrationCheck: View {
    let preview: LibraryPreview
    let back: () -> Void
    let open: () -> Void
    @State private var report: LibraryMigrationAudit.Report?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button("‹ 返回", action: back).buttonStyle(.link).keyboardShortcut(.cancelAction)
            Text("检查已有笔记库").font(.system(size: 32, weight: .bold)).accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 28) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        Text("可以沿用的资料").font(.headline)
                        LibraryScanSummary(preview: preview)
                        Text(preview.sparkPrefix == "Spark/"
                             ? "沿用 Spark 和同级 output 中的文稿、目录及可识别的旧版信息。"
                             : "沿用所选目录中的文稿、目录及可识别的旧版信息。")
                        Text("需要核对").font(.headline).padding(.top, 8)
                        findings
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("保留 Markdown 原件").font(.headline)
                    Text("索引使用原文件夹。账户与密钥留在原处，备份可在打开后从「我的」进入。")
                        .foregroundStyle(Theme.muted)
                }
                .padding(.leading, 16)
                .frame(width: 185, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("返回", action: back)
                Button("只建立本机索引", action: open)
                    .buttonStyle(.borderedProminent).tint(Theme.controlBlue).keyboardShortcut(.defaultAction)
                    .disabled(report == nil)
            }
        }
        .padding(28)
        .task {
            do { report = try await LibraryMigrationAudit.check(preview) }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private var findings: some View {
        if let report {
            VStack(alignment: .leading, spacing: 8) {
                Text(report.missing.isEmpty
                     ? "已检查的本机附件引用均可在扫描清单中找到。"
                     : "\(report.missing.count) 个本机附件引用在扫描清单中找不到，原引用将保留。")
                if report.skipped > 0 { Text("读取阶段累计跳过或报告异常 \(report.skipped) 项。") }
                if !report.missing.isEmpty {
                    DisclosureGroup("查看引用清单") {
                        ForEach(report.missing, id: \.self) { reference in
                            Text(verbatim: reference.label).textSelection(.enabled).font(.caption)
                        }
                    }
                }
                Text("检查覆盖可读取文稿中的常见相对附件链接，无需访问外部地址。")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.sidebar, in: .rect(cornerRadius: 8))
        } else if let error {
            Text(error + "　请返回并重新检查。").foregroundStyle(Theme.muted)
        } else {
            ProgressView("正在只读检查附件引用…").controlSize(.small)
        }
    }
}

struct LibraryAccessInterrupted: View {
    let location: LibraryLocation
    let message: String
    let busy: Bool
    let chooseOriginal: () -> Void
    let chooseOther: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 880
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 44))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 28))
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("无法访问笔记库").font(.system(size: 34, weight: .bold)).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 12)
                        Text("访问中断").font(.callout).foregroundStyle(Theme.muted)
                    }
                    layout {
                        recovery.frame(maxWidth: .infinity, alignment: .leading)
                        troubleshooting
                            .frame(width: wide ? 232 : nil, alignment: .leading)
                            .padding(.leading, wide ? 20 : 0)
                            .padding(.top, wide ? 0 : 14)
                            .overlay(alignment: wide ? .leading : .top) {
                                if wide { Rectangle().fill(Theme.rule).frame(width: 1) }
                                else { Rectangle().fill(Theme.rule).frame(height: 1) }
                            }
                    }
                }
                .padding(.horizontal, wide ? 52 : 30).padding(.vertical, 45)
                .frame(maxWidth: 1080, alignment: .leading).frame(maxWidth: .infinity)
            }
        }.background(Theme.paper)
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: location.folder.path).textSelection(.enabled)
                Text(message.isEmpty ? "请重新选择原资料库文件夹。" : message)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.sidebar, in: .rect(cornerRadius: 8))
            .overlay(alignment: .leading) { Rectangle().fill(Theme.gold).frame(width: 3).padding(.vertical, 4) }
            VStack(alignment: .leading, spacing: 8) {
                Text("当前已暂停").font(.headline)
                Text("本窗口暂停库内索引更新、写入和本机任务。")
                Text("保留旧索引、当前窗口的草稿和阅读记录。失联不会删除原文与附件，也不会把暂时找不到的文件记为已删除。")
                    .accessibilityIdentifier("library.missing.retained")
            }.foregroundStyle(Theme.ink)
            HStack {
                Button("重新选择原文件夹…", action: chooseOriginal)
                    .buttonStyle(.borderedProminent).tint(Theme.controlBlue).keyboardShortcut(.defaultAction)
                Button("打开其他库…", action: chooseOther).tint(nil)
            }.disabled(busy)
        }
    }

    private var troubleshooting: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("重新连接时").font(.headline).accessibilityIdentifier("library.missing.troubleshooting")
            Text("确认外接磁盘已连接、原文件夹仍在原位且可读取。重新选取后，Spark 会核对文件夹和卷的身份，再重新扫描资料。")
            Text("同一路径也可能是另一份库。身份不符时，从「打开其他库」重新确认。新库使用独立的索引和阅读记录。")
        }
        .foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
    }
}
