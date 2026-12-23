import AppKit
import SparkCore
import SwiftUI
import UniformTypeIdentifiers

/// Changes that were written without a connection. They wait here until the person sends or discards them.
struct InvestmentDrafts: View {
    let store: InvestmentStore
    let entry: InvestmentStore.Entry
    @State private var sending = false

    var body: some View {
        let drafts = store.drafts(entry.id)
        if !drafts.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(drafts.count) 份草稿还没有提交").fontWeight(.semibold)
                Text("提交时会重新核对版本。草稿不写入磁盘，退出 Spark 后不再保留。").font(.caption).foregroundStyle(Theme.muted)
                ForEach(drafts) { draft in
                    VStack(alignment: .leading, spacing: 5) {
                        if let title = draft.material?.title { Text("放入材料：" + title) }
                        ForEach(draft.changes.filter { $0.type != "link" }, id: \.key) { change in
                            let current = entry.project.versions(change.type, change.id).last
                            Text((change.data == nil ? "删除" : current == nil ? "新增" : "修改") + InvestmentLabel.type(change.type)).fontWeight(.medium)
                            if let data = change.data {
                                // Compared with the version stored now, so a conflict shows both sides.
                                let mine = InvestmentRecord(type: change.type, id: change.id, rev: change.base + 1, at: 0, author: entry.me, seq: 0, data: data)
                                ForEach(InvestmentHistory.differences(mine, current, in: entry), id: \.self) { Text($0).font(.callout).textSelection(.enabled) }
                                if draft.conflict, let current, current.rev != change.base {
                                    Text(entry.name(current.author) + "在 " + InvestmentLabel.date(current.at, in: entry.project.info.zone) + " 改过这一条，现在是：")
                                        .font(.callout).foregroundStyle(Theme.gold)
                                    ForEach(InvestmentHistory.differences(current, mine, in: entry), id: \.self) { Text($0).font(.callout).textSelection(.enabled) }
                                }
                            }
                        }
                        if !draft.problem.isEmpty { Text(draft.problem).foregroundStyle(Theme.gold).textSelection(.enabled) }
                        HStack {
                            Button(draft.conflict ? "仍按我的内容提交" : "提交") {
                                sending = true
                                Task { await store.resend(draft); sending = false }
                            }
                            Button("放弃", role: .destructive) { store.discard(draft) }
                        }.disabled(sending)
                    }
                    Theme.rule.frame(height: 1)
                }
            }.padding(14).background(Theme.soft, in: .rect(cornerRadius: 8)).padding(.bottom, 14)
        }
    }
}

// MARK: Tracked sources

struct InvestmentTracks: View {
    let context: InvestmentContext
    let tracking: [InvestmentTracking]

    var body: some View {
        InvestmentHeading("跟踪的来源") { if context.editable { Button("添加来源…") { context.present(.track(nil)) } } }
        if tracking.isEmpty { Text("还没有跟踪来源。可以从你的私人订阅里选择。").foregroundStyle(Theme.muted) }
        ForEach(tracking) { item in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name.isEmpty ? "来源" : item.name)
                    InvestmentTrackingLine(item: item, zone: context.zone)
                }
                Spacer()
                if !item.gap.isEmpty { InvestmentChip(text: item.gapText, strong: true) }
                if context.editable && (item.mine || context.entry.lead) {
                    if item.mine { Button("关键词…") { context.present(.track(item.track)) } }
                    Button("停止跟踪") {
                        context.run { try await context.store.track(context.entry.id, source: item.id, name: item.name, keywords: item.track.keywords, enabled: false) }
                    }.accessibilityLabel("停止跟踪" + item.name)
                }
            }.padding(.vertical, 8)
            Theme.rule.frame(height: 1)
        }
    }
}

struct InvestmentTrackingLine: View {
    let item: InvestmentTracking
    let zone: TimeZone
    var body: some View {
        Text([item.track.keywords.isEmpty ? "全部条目" : "关键词：" + item.track.keywords.joined(separator: "、"),
              item.checked == 0 ? "尚未成功检查" : "最后成功检查 " + InvestmentLabel.date(item.checked, in: zone),
              item.interval == 0 ? "仅手动检查" : nil].compactMap { $0 }.joined(separator: "　·　"))
            .font(.caption).foregroundStyle(Theme.muted)
    }
}

struct InvestmentTrackForm: View {
    let store: InvestmentStore
    let entry: InvestmentStore.Entry
    /// Nil when a source is being added.
    let track: InvestmentTrack?
    @State private var sources: [(id: String, name: String)]?
    @State private var source = ""
    @State private var keywords = ""
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        InvestmentFrame(track == nil ? "跟踪来源" : "修改关键词", error: error) {
            if let track { Text(store.tracking(entry).first { $0.id == track.source }?.name ?? track.name).font(.headline) }
            else if let sources {
                if sources.isEmpty { Text("没有可以添加的来源。请先订阅。").foregroundStyle(Theme.muted) }
                else { Picker("私人订阅来源", selection: $source) { ForEach(sources, id: \.id) { Text($0.name).tag($0.id) } }.secondaryPicker() }
            } else if error.isEmpty { ProgressView("正在读取订阅…").controlSize(.small) }
            VStack(alignment: .leading, spacing: 5) {
                Text("关键词").font(.system(size: 12, weight: .medium))
                TextEditor(text: $keywords).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 60, maxHeight: 110).padding(4)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel("关键词")
                Text("每行一个，例如公司名和简称。留空则显示全部新条目。").font(.caption).foregroundStyle(Theme.muted)
            }
            Text("已有的条目作为起点，不算新变化。检查频率沿用这个来源的设置。").font(.callout)
            if entry.shared { Text("其他参与人能看到它的新条目标题和链接。").font(.callout).foregroundStyle(Theme.gold) }
        } actions: {
            Button("保存", action: save).keyboardShortcut(.defaultAction).disabled(saving || track == nil && source.isEmpty)
        }
        .task {
            keywords = track?.keywords.joined(separator: "\n") ?? ""
            guard track == nil else { return }
            do {
                let found = try await store.sources(for: entry)
                sources = found
                source = found.first?.id ?? ""
            } catch { self.error = InvestmentMessage.text(error, entry.project) }
        }
    }

    private func save() {
        var words: [String] = []
        for word in keywords.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) where !word.isEmpty && !words.contains(word) { words.append(word) }
        guard words.count <= 20, words.allSatisfy({ $0.count <= 60 }) else { error = "最多 20 个关键词，每个不超过 60 字。"; return }
        let id = track?.source ?? source
        let name = track?.name ?? sources?.first { $0.id == id }?.name ?? ""
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do { try await store.track(entry.id, source: id, name: name, keywords: words, enabled: true); dismiss() }
            catch { self.error = InvestmentMessage.text(error, entry.project) }
        }
    }
}

// MARK: Participants

struct InvestmentMembersForm: View {
    let store: InvestmentStore
    let entry: InvestmentStore.Entry
    @State private var people: [InvestmentParticipant]?
    @State private var base = 0
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    private static let access = [("", "不参与"), ("lead", "负责人"), ("edit", "可编辑"), ("read", "只读")]
    private static let duties = [("sponsor", "发起人"), ("researcher", "研究员"), ("reviewer", "评审人"), ("recorder", "决议记录人")]

    var body: some View {
        InvestmentFrame("参与人", width: 620, error: error) {
            Text("参与人能看到项目的全部记录和材料，包括加入之前的。服务里没有成员姓名，请在这里注明是谁。")
            if let people {
                ForEach(people.indices, id: \.self) { index in row(index) }
            } else if error.isEmpty { ProgressView("正在读取成员…").controlSize(.small) }
            Text("负责人只能有一位。决议只能由决议记录人录入，只读的参与人不能担任。").font(.caption).foregroundStyle(Theme.muted)
        } actions: {
            Button("保存", action: save).keyboardShortcut(.defaultAction).disabled(saving || people == nil)
        }
        .task {
            base = entry.project.info.seq
            do { people = try await store.candidates(entry.id) } catch { self.error = InvestmentMessage.text(error, entry.project) }
        }
    }

    private func person(_ index: Int) -> Binding<InvestmentParticipant> {
        Binding(get: { people?[index] ?? .init(member: "") }, set: { people?[index] = $0 })
    }

    private func row(_ index: Int) -> some View {
        let person = person(index)
        let title = person.wrappedValue.member == entry.me ? "我" : "成员 " + person.wrappedValue.member.prefix(8)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).fontWeight(.medium).frame(width: 110, alignment: .leading)
                TextField("姓名", text: person.name).textFieldStyle(.roundedBorder).accessibilityLabel(title + "的姓名")
                Picker("权限", selection: person.access) { ForEach(Self.access, id: \.0) { Text($0.1).tag($0.0) } }.secondaryPicker().labelsHidden().fixedSize()
                    .accessibilityLabel(title + "的权限")
            }
            if !person.wrappedValue.access.isEmpty {
                HStack(spacing: 14) {
                    ForEach(Self.duties, id: \.0) { duty in
                        Toggle(duty.1, isOn: Binding(get: { person.wrappedValue.duties.contains(duty.0) }, set: { on in
                            person.wrappedValue.duties.removeAll { $0 == duty.0 }
                            if on { person.wrappedValue.duties.append(duty.0) }
                        }))
                    }
                }.toggleStyle(.checkbox)
            }
            Theme.rule.frame(height: 1)
        }
    }

    private func save() {
        let chosen = (people ?? []).filter { !$0.access.isEmpty }
        guard chosen.filter({ $0.access == "lead" }).count == 1 else { error = "请指定一位负责人。"; return }
        guard !chosen.contains(where: { $0.access == "read" && $0.duties.contains("recorder") }) else { error = "只读的参与人不能担任决议记录人。"; return }
        guard chosen.allSatisfy({ $0.name.unicodeScalars.count <= 40 }) else { error = "姓名不能超过 40 字。"; return }
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do { try await store.save(entry.id, base: base, participants: chosen); dismiss() } catch {
                self.error = InvestmentMessage.text(error, entry.project)
                guard (error as? InvestmentProblem)?.reason == "revision_conflict" else { return }
                await store.load(open: entry.id)
                guard let current = store.entry(entry.id) else { return }
                base = current.project.info.seq
                self.error = "名单刚被改过，现在有：" + current.members.values.sorted().joined(separator: "、") + "。再次保存会改为你选的名单。"
            }
        }
    }
}

// MARK: Export

struct InvestmentExportSheet: View {
    let store: InvestmentStore
    let entry: InvestmentStore.Entry
    @State private var preview: InvestmentArchive?
    @State private var error = ""
    @State private var done = ""
    @State private var saving = false

    var body: some View {
        InvestmentFrame("导出项目", error: error) {
            Text("会生成一个压缩包。解压后把里面的文件夹放进资料库的「研究项目」目录，就能在 Mac 本机打开。")
            if let preview {
                Text("包含 \(preview.records ?? 0) 条记录和 \(preview.materials ?? 0) 份材料的正文。")
                if !preview.excluded.isEmpty {
                    Text("以下材料不会带上正文：").fontWeight(.medium)
                    ForEach(Array(preview.excluded.enumerated()), id: \.offset) { _, item in
                        Text("· " + item.title + (item.reason == "withdrawn" ? "（已撤回）" : "（不允许导出）"))
                    }
                }
                Text("导出的文件以后无法收回，也不会随撤回而删除。").foregroundStyle(Theme.gold)
            } else if error.isEmpty { ProgressView("正在读取…").controlSize(.small) }
            if !done.isEmpty { Text(done) }
        } actions: {
            Button("导出…") {
                saving = true
                error = ""
                Task {
                    defer { saving = false }
                    do { try await export() } catch { self.error = InvestmentMessage.text(error, entry.project) }
                }
            }.keyboardShortcut(.defaultAction).disabled(saving || preview == nil)
        }
        .task { do { preview = try await store.archive(entry.id, confirm: false) } catch { self.error = InvestmentMessage.text(error, entry.project) } }
    }

    private func export() async throws {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = entry.project.info.name.replacing("/", with: "_") + ".zip"
        guard await panel.begin() == .OK, let url = panel.url else { return }
        let archive = try await store.archive(entry.id, confirm: true)
        guard let bytes = archive.zipBase64.flatMap({ Data(base64Encoded: $0) }) else { throw LibraryIssue.changed }
        try bytes.write(to: url, options: .atomic)
        done = "已保存到 " + url.lastPathComponent + "。"
    }
}

// MARK: Profile

/// Tracking state, the default permission for models, and Team projects without a lead.
struct InvestmentProfile: View {
    let workspace: Workspace
    @State private var orphans: [(link: ServiceLink, item: InvestmentOrphan)] = []
    @State private var chosen: [String: String] = [:]
    @State private var message = ""

    var body: some View {
        let store = workspace.research
        VStack(alignment: .leading, spacing: 10) {
            Text("来源跟踪").font(.headline)
            let rows = store.active.flatMap { entry in store.tracking(entry).map { (entry: entry, item: $0) } }
            if rows.isEmpty { Text("还没有项目在跟踪来源。可以在项目的概览里添加。").foregroundStyle(Theme.muted) }
            ForEach(rows, id: \.item.id) { row in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.item.name + "　→　" + row.entry.project.info.name)
                        InvestmentTrackingLine(item: row.item, zone: row.entry.project.info.zone)
                    }
                    Spacer()
                    if !row.item.gap.isEmpty { InvestmentChip(text: row.item.gapText, strong: true) }
                    Button("打开项目") { workspace.open(project: row.entry.id) }
                }
                Theme.rule.frame(height: 1)
            }
            Text("模型授权").font(.headline).padding(.top, 14)
            Picker("新材料默认", selection: Binding(get: { store.defaultModel }, set: { store.defaultModel = $0 })) {
                ForEach(InvestmentMaterial.Processing.allCases, id: \.self) { Text(InvestmentLabel.value("model", $0.rawValue)).tag($0) }
            }.secondaryPicker().fixedSize()
            Text("只影响以后放入个人项目的材料。Team 里可以加入参与人的项目默认不允许。").font(.caption).foregroundStyle(Theme.muted)
            if !orphans.isEmpty {
                Text("缺少负责人的研究项目").font(.headline).padding(.top, 14)
                Text("有 \(orphans.count) 个项目的负责人已离开。为保护内容，这里不显示项目名称。").foregroundStyle(Theme.muted)
                ForEach(orphans, id: \.item.id) { row in
                    HStack {
                        Text("项目 " + row.item.project.prefix(8) + "，\(row.item.participants.count) 位参与人")
                        Spacer()
                        if !row.item.participants.isEmpty {
                            Picker("新的负责人", selection: Binding(get: { chosen[row.item.id] ?? "" }, set: { chosen[row.item.id] = $0 })) {
                                Text("请选择").tag("")
                                ForEach(row.item.participants, id: \.self) { Text($0 == row.link.info.member ? "我" : "成员 " + $0.prefix(8)).tag($0) }
                            }.secondaryPicker().fixedSize()
                            Button("指定") { assign(row.link, row.item) }.disabled(chosen[row.item.id, default: ""].isEmpty)
                        }
                    }
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(Theme.gold) }
        }
        .task {
            await store.reloadIfOld()
            orphans = await store.orphans()
        }
    }

    private func assign(_ link: ServiceLink, _ item: InvestmentOrphan) {
        guard let lead = chosen[item.id] else { return }
        Task {
            do {
                try await link.api.assignResearch(item.project, lead: lead)
                message = "已指定负责人。"
                orphans = await workspace.research.orphans()
                await workspace.research.load()
            } catch { message = InvestmentMessage.text(error, nil) }
        }
    }
}
