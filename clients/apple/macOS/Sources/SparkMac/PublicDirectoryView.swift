import SwiftUI

/// The live directory of one connected Cloud. Its state belongs to this connection and is dropped on a switch.
struct PublicDirectoryView: View {
    private struct Panel: Identifiable {
        let id = UUID()
        let tab: String
    }

    let workspace: Workspace
    let link: ServiceLink
    @State private var model = PublicDirectoryModel()
    @State private var removing: PublicDirectory.Source?
    @State private var showingRemoval = false
    @State private var panel: Panel?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(verbatim: link.label).font(.callout).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if model.busy { ProgressView().controlSize(.small) }
                Button("刷新", systemImage: "arrow.clockwise") { model.reload(link) }
                    .accessibilityIdentifier("public.directory.refresh")
            }
            if !model.notice.isEmpty {
                Text(verbatim: model.notice).font(.callout).padding(.top, 10)
                    .fixedSize(horizontal: false, vertical: true)
                    .publicSceneIdentifier("public.directory.notice", label: model.notice)
            }
            if let directory = model.directory {
                latest(directory).padding(.top, 20)
                section("我关注的") {
                    if directory.followed.isEmpty { empty("还没有关注来源。关注情况只有自己可见。") }
                    ForEach(directory.followed) { row($0) }
                }
                section("发现来源") {
                    if directory.others.isEmpty {
                        empty(directory.sources.isEmpty ? "公共目录还没有来源。" : "已关注全部来源。")
                    }
                    ForEach(directory.others) { row($0) }
                }
                if model.canManage { management(directory) }
                suggestions(directory)
            } else if !model.busy {
                empty("尚未读取公共目录。")
            }
        }
        .disabled(model.busy)
        .onAppear { if model.directory == nil { model.reload(link) } }
        .onDisappear { model.reset() }
        .sheet(item: $model.form) { form in
            PublicSourceFormSheet(model: model, link: link).id(form.id)
        }
        .sheet(item: Binding(get: { model.opened }, set: { if $0 == nil { model.closeDocument() } })) { document in
            PublicSubscriptionSheet(title: document.title, status: "已收录 · 仅自己可见",
                                    content: Text(verbatim: document.body ?? "").textSelection(.enabled))
        }
        .sheet(item: $panel, onDismiss: { model.reload(link) }) { panel in
            ServicePanel(workspace: workspace, initialTab: panel.tab, initialService: link.connectionSession)
        }
        .alert("移除这个公共来源？", isPresented: $showingRemoval, presenting: removing) { source in
            Button("取消", role: .cancel) {}
            Button("确认移除", role: .destructive) { model.remove(source, on: link) }
        } message: { source in
            Text(verbatim: "目录不再显示和更新「\(source.name)」。成员已收录的文章保留。")
        }
    }

    private func latest(_ directory: PublicDirectory) -> some View {
        let source = directory.sources.first { $0.id == model.filter }
        return VStack(alignment: .leading, spacing: 0) {
            ManagementHeading(source.map { $0.name + " 的条目" } ?? "关注的最新内容")
            if source != nil {
                Button("返回关注的最新内容") { model.show("", on: link) }.buttonStyle(.link).padding(.bottom, 8)
            }
            if model.items.isEmpty {
                empty(source != nil ? "这个来源还没有条目。"
                      : (directory.followed.isEmpty ? "关注来源后，新内容会出现在这里。" : "关注的来源还没有条目。"))
            }
            ForEach(model.items) { item($0) }
            if model.next != nil {
                Button("加载更多") { model.more(link) }.padding(.vertical, 10)
                    .accessibilityIdentifier("public.directory.more")
            }
        }
    }

    private func item(_ item: PublicDirectory.Item) -> some View {
        line {
            Text(verbatim: item.title).font(.system(size: 14, weight: .semibold))
            detail(item.at > 0 ? item.sourceName + " · " + day(item.at) : item.sourceName)
            if let url = PublicLink(item.url)?.url {
                Link("查看原文 ↗", destination: url).font(.callout).help(item.url)
            }
        } actions: {
            if !item.document.isEmpty {
                Button("打开") { model.open(item, on: link) }
            } else if !item.job.isEmpty {
                Button("查看任务") { panel = Panel(tab: "远端任务") }
            } else if item.waiting {
                Button("去待处理") { panel = Panel(tab: "订阅") }
                    .accessibilityIdentifier("public.item.inbox." + item.id)
            } else {
                Button("加入待处理") { model.collect(item, on: link) }
                    .accessibilityIdentifier("public.item.collect." + item.id)
            }
        }
    }

    private func row(_ source: PublicDirectory.Source) -> some View {
        line {
            Text(verbatim: source.name).font(.system(size: 14, weight: .semibold))
            detail(status(source))
            if !source.about.isEmpty { detail(source.about) }
            detail(source.url).textSelection(.enabled)
            if let note = SourceReach.note(URL(string: source.url)) { detail(note) }
        } actions: {
            if source.active { Button("查看条目") { model.show(source.id, on: link) } }
            Button(source.followed ? "取消关注" : "关注") { model.follow(source, !source.followed, on: link) }
                .accessibilityIdentifier("public.source.follow." + source.id)
            if model.canManage && source.active {
                Menu {
                    Button("立即检查") { model.check(source, on: link) }
                    Button("编辑…") { model.form = .editing(source) }
                    Button("移除…", role: .destructive) {
                        removing = source
                        showingRemoval = true
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel(Text(verbatim: "管理 " + source.name))
                }
                .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
            }
        }
    }

    private func status(_ source: PublicDirectory.Source) -> String {
        let kind = PublicDirectory.kindName(source.kind) + " · "
        guard source.active else { return kind + "已从目录移除，不再更新" }
        return kind + (source.checked > 0 ? "检查于 " + day(source.checked) : "尚未检查")
            + (source.error.isEmpty ? "" : " · 最近检查失败")
    }

    private func management(_ directory: PublicDirectory) -> some View {
        section("管理目录") {
            Button("新增公共来源…") { model.form = PublicSourceForm(mode: .add) }
                .padding(.vertical, 8).accessibilityIdentifier("public.directory.add")
            if directory.review?.isEmpty != false { empty("没有待处理的建议。") }
            ForEach(directory.review ?? []) { entry in
                line {
                    Text(verbatim: entry.name).font(.system(size: 14, weight: .semibold))
                    detail(PublicDirectory.kindName(entry.kind) + " · 建议于 " + day(entry.created))
                    detail(entry.url).textSelection(.enabled)
                    if !entry.note.isEmpty { detail(entry.note) }
                } actions: {
                    Button("加入目录") { model.review(entry, accept: true, on: link) }
                    Button("不采纳") { model.review(entry, accept: false, on: link) }
                }
            }
        }
    }

    private func suggestions(_ directory: PublicDirectory) -> some View {
        section("建议订阅") {
            Button("建议公共来源…") { model.form = PublicSourceForm(mode: .suggest) }
                .padding(.vertical, 8).accessibilityIdentifier("public.directory.suggest")
            ForEach(directory.suggestions) { entry in
                line {
                    Text(verbatim: entry.name).font(.system(size: 14, weight: .semibold))
                    detail((["pending": "等待管理员处理", "accepted": "已加入目录", "declined": "未采纳"][entry.state]
                            ?? "未知状态") + " · " + day(entry.created))
                    detail(entry.url)
                } actions: { EmptyView() }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ManagementHeading(title)
            content()
        }.padding(.top, 24)
    }

    private func line<Main: View, Actions: View>(@ViewBuilder main: () -> Main,
                                                 @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) { main() }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) { actions() }.controlSize(.small).fixedSize()
            }.padding(.vertical, 10)
            Theme.rule.frame(height: 1)
        }
    }

    private func detail(_ text: String) -> Text {
        Text(verbatim: text).font(.system(size: 12)).foregroundStyle(Theme.muted)
    }

    private func empty(_ message: String) -> some View {
        Text(message).foregroundStyle(Theme.muted).padding(.vertical, 10)
    }

    private func day(_ seconds: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds))
            .formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))
    }
}

struct PublicSourceFormSheet: View {
    @Bindable var model: PublicDirectoryModel
    let link: ServiceLink

    var body: some View {
        // The sheet stays mounted while it closes, after the model has already dropped the form.
        let form = model.form ?? PublicSourceForm(mode: .suggest)
        let input = Binding(get: { model.form ?? form }, set: { if model.form?.id == $0.id { model.form = $0 } })
        VStack(alignment: .leading, spacing: 14) {
            Text(title(form.mode)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(verbatim: link.label).font(.callout).foregroundStyle(Theme.muted)
            TextField("名称", text: input.name)
            if form.asksAddress {
                Picker("类别", selection: input.kind) {
                    Text("信息").tag("info")
                    Text("播客").tag("podcast")
                }.secondaryPicker()
                TextField("订阅地址（https://）", text: input.url)
            } else {
                Text(verbatim: form.url).font(.callout).foregroundStyle(Theme.muted)
            }
            if form.mode == .suggest {
                TextField("说明（可不填）", text: input.note)
                note("管理员会看到名称、地址和说明。付费或私人订阅的地址可能带有个人令牌，不要提交。")
                Toggle("我确认把这个地址提交给管理员", isOn: input.confirmed)
                    .accessibilityIdentifier("public.suggest.confirm")
            } else {
                TextField("简介（可不填）", text: input.about)
                note("所有成员都能看到名称、简介和地址。地址里不要带个人令牌。")
            }
            if !model.formError.isEmpty {
                Label(model.formError, systemImage: "exclamationmark.circle")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("public.form.error")
            }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { model.form = nil }.keyboardShortcut(.cancelAction)
                Button(form.mode == .suggest ? "提交建议" : "保存") { model.submit(link) }
                    .buttonStyle(.borderedProminent)
                    .disabled(form.mode == .suggest && !form.confirmed)
                    .accessibilityIdentifier("public.form.submit")
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(model.busy)
        .padding(24).frame(width: 420)
        .background(Theme.paper).foregroundStyle(Theme.ink)
        .tint(PaletteSelection.app.value.controlColor)
        .interactiveDismissDisabled(model.busy)
    }

    private func title(_ mode: PublicSourceForm.Mode) -> String {
        switch mode {
        case .suggest: "建议公共来源"
        case .add: "新增公共来源"
        case .edit: "编辑公共来源"
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
}
