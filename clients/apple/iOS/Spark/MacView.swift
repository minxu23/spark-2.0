import SparkCore
import SparkMobile
import SwiftUI

/// What came from the Mac last, what is on its way, and what was left out.
struct MacView: View {
    let mac: MacSync
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sparkForm) private var form
    @State private var leaving = false
    @State private var isUnheard = false

    var body: some View {
        Form {
            Section {
                if let problem = mac.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)).padding(.vertical, 4) }
                if mac.isWorking {
                    LabeledContent(mac.isWaiting ? "Mac 正在准备资料库" : "正在同步", value: mac.progress.map { "\($0.done) / \($0.all)篇" } ?? "")
                } else if mac.isAway {
                    Text("现在连不上 Mac。它可能睡眠了、Spark 没有开着，或没有插着数据线、也不在同一个局域网。连上后会自己继续。").foregroundStyle(Color.tone(.muted))
                }
                if let last = mac.last { LabeledContent("上次同步", value: last.syncWords + (mac.lastByCable ? "（数据线）" : mac.lastByFar ? "（Tailscale）" : "")) }
                if !mac.isWorking { Button("立即同步") { Task { await mac.run() } } }
            } footer: {
                FormWords("Spark 开着时，每分钟看一次 Mac 上有没有变化；插上数据线时走数据线。这里收录、修改和划线的也会回到 Mac。订阅带来而没有动过的文章只留在这里。")
            }
            .listRowBackground(Color.tone(.soft))
            if mac.isAsked {
                Section { Text("这台设备上一下子删了很多文章，Mac 先停了下来。请在 Mac 的「同步到手机和平板」里确认。") }.listRowBackground(Color.tone(.soft))
            }
            if !mac.unsent.isEmpty {
                kept("没能写回 Mac", mac.unsent, "这几篇里有的改动在 Mac 的文件里找不到确切的位置，或附件格式 Mac 不支持。改动仍留在这台设备上。")
            }
            if !mac.held.isEmpty {
                kept("两边都改过", mac.held, "这几篇的正文在这台设备上改过，Mac 上后来也改了。这里保留你在这台设备上改的。")
            }
            if !mac.left.isEmpty {
                kept("留在 Mac 上的大文件", mac.left, "文章已经同步，下面这些文件太大，没有放到这台设备上。iPad 和展开的 iPhone Duo 能放下更大的文件。")
            }
            BatchQueueSection(mac: mac)
            if mac.hasFar { far }
            feeds
            Section {
                Button("断开这台 Mac", role: .destructive) { leaving = true }
                    .confirmationDialog("断开这台 Mac？", isPresented: $leaving, titleVisibility: .visible) {
                        Button("断开", role: .destructive) { Task { if await mac.disconnect() { dismiss() } else { isUnheard = true } } }
                    } message: { Text("已经同步的文章仍留在这台设备上。") }
            }
            .listRowBackground(Color.tone(.soft))
        }
        .labeledContentStyle(QuietContent())
        .formPage(appearance.palette)
        .contentMargins(.top, form == .duo ? 12 : nil, for: .scrollContent)
        .sparkDetailColumn(.form)
        .centred()
        .smallTitle(mac.name.isEmpty ? "我的 Mac" : mac.name)
        .alert("Mac 没有收到", isPresented: $isUnheard) { Button("知道了") { dismiss() } } message: {
            Text("这台设备已经断开。Mac 现在连不上，请在 Mac 的设备列表里也移除这台设备。")
        }
    }

    /// Only while the Mac allows it.
    private var far: some View {
        Section {
            if mac.isLimited { Text("现在经 Tailscale 连着 Mac，没有用 Wi-Fi。这时只交批量任务，文章和划线不会同步。要同步，请打开下面的开关。") }
            Toggle("没有 Wi-Fi 时也同步资料", isOn: Binding(get: { mac.farMobile }, set: mac.setFarMobile)).toggleStyle(.palette)
        } header: { FormWords("不在同一个网络时（测试）") } footer: {
            FormWords("两边都登录 Tailscale 并连上时，在外面也能连到这台 Mac。关着时，没有 Wi-Fi 就只交批量任务，文章和划线等有 Wi-Fi 再同步。打开后随时同步，文章和图片会用移动数据。")
        }
        .listRowBackground(Color.tone(.soft))
    }

    private var feeds: some View {
        let state = mac.feedState
        return Section {
            Toggle("同步订阅", isOn: Binding(get: { state.isOn }, set: mac.setSyncsFeeds)).toggleStyle(.palette)
            if let problem = state.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)).padding(.vertical, 4) }
            if state.isOn, state.problem == nil {
                LabeledContent("两边都有", value: "\(state.shared)个")
                if state.secretThere + state.secretHere > 0 { LabeledContent("私人订阅，不同步", value: "\(state.secretThere + state.secretHere)个") }
                if state.unreadable > 0 { LabeledContent("只有 Mac 能读", value: "\(state.unreadable)个") }
            }
        } footer: {
            FormWords("打开时，两边的订阅合成一份，不会删掉哪一边的。之后在一边添加或退订，另一边也会跟着变。地址里带密钥的私人订阅只留在原来的设备上。关掉后两边各自保留现有的订阅。")
        }
        .listRowBackground(Color.tone(.soft))
    }

    private func kept(_ title: String, _ items: [MacSync.Kept], _ words: String) -> some View {
        Section {
            ForEach(items.prefix(50)) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.title).lineLimit(2)
                    if !item.files.isEmpty { Text(verbatim: item.files.joined(separator: "、")).font(.footnote).foregroundStyle(Color.tone(.muted)).lineLimit(3) }
                }
            }
            if items.count > 50 { Text("还有\(items.count - 50)篇").foregroundStyle(Color.tone(.muted)) }
        } header: { FormWords(title) } footer: { FormWords(words) }
            .listRowBackground(Color.tone(.soft))
    }
}
