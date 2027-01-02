import SwiftUI

enum RemoteSubscriptionScope {
  case all, pending, collected

  func includes(_ item: RemoteSubscription.Item, in box: RemoteSubscription) -> Bool {
    switch self {
    case .all: true
    case .pending: box.selectable(item)
    case .collected: item.state == "collected"
    }
  }
}

struct RemoteSubscriptionView: View {
  typealias Box = RemoteSubscription
  let link: ServiceLink
  var initialScope: RemoteSubscriptionScope = .all
  let single: (String) -> Void
  let openTasks: (String?) -> Void
  @State private var model = RemoteSubscriptionModel()
  @State private var filter = ""
  @State private var group = ""
  @State private var state = ""
  @State private var sourceID = ""
  @State private var query = ""
  @State private var showOutput = false
  @State private var compact = false
  @State private var starting: String?
  @State private var scope: RemoteSubscriptionScope = .all
  @State private var schedule: RemoteScheduleDraft?
  @State private var shelfChoices: [String: Bool] = [:]
  private let labels = [
    "new": "新增", "backlog": "往期", "unknown": "待确认", "failed": "失败", "ignored": "已忽略",
    "collected": "已收录", "processing": "处理中",
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      if let box = model.inbox { workspace(box) }
    }
    .foregroundStyle(Theme.ink)
    .tint(PaletteSelection.app.value.controlColor)
    .sheet(
      isPresented: Binding(
        get: { compact && !model.detail.isEmpty }, set: { if !$0 { model.detail = "" } })
    ) {
      VStack {
        Button("返回") { model.detail = "" }.keyboardShortcut(.cancelAction)
        ScrollView { Text(model.detail).textSelection(.enabled) }
      }.padding().frame(width: 340, height: 300)
    }
    .sheet(item: $schedule) { draft in
      if model.canAutomate, let source = model.inbox?.sources.first(where: { $0.id == draft.id }) {
        RemoteScheduleEditor(source: source, workerAvailable: model.canAutoCollect, draft: draft) { updated, confirmed in
          schedule = nil
          model.run(link) { try await model.schedule(updated, on: link, confirmed: confirmed) }
        }
      }
    }
    .onChange(of: model.canAutomate) {
      if !model.canAutomate { schedule = nil }
    }
    .disabled(model.busy)
    .onGeometryChange(for: Bool.self) {
      $0.size.width < 690
    } action: {
      compact = $0
    }
    .task {
      scope = initialScope
      refresh()
      var turn = 0
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        guard model.inbox != nil else { continue }
        await model.recheck(link)
        turn += 1
        if turn.isMultiple(of: 2) { await model.followChecks(link) }
      }
    }
    .onDisappear { model.reset() }
    .onChange(of: model.inbox == nil) {
      if model.inbox == nil {
        clearFilters()
        showOutput = false
        starting = nil
        schedule = nil
      }
    }
    .onChange(of: model.inbox?.sources.map(\.id)) {
      if let box = model.inbox, !box.sources.contains(where: { $0.id == sourceID }) {
        sourceID = ""
      }
    }
    .onChange(of: model.preview != nil) {
      if model.preview != nil { showOutput = true }
    }
    .alert("确认启动远端处理？", isPresented: Binding(get: { starting != nil }, set: { if !$0 { starting = nil } }), presenting: starting) { _ in
      Button("开始处理") { model.run(link) { try await model.start(link) } }
      Button("取消", role: .cancel) {}
    } message: { note in
      Text(note)
    }
    .alert(
      "停止后续检查，保留已有文章？",
      isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }),
      presenting: model.pending
    ) { source in
      Button("退订", role: .destructive) {
        model.run(link) {
          let _: [String: Bool] = try await link.api.call(
            "subscription_unsubscribe", ["id": source.id, "revision": source.revision])
          try await model.load(link)
        }
      }
      Button("取消", role: .cancel) {}
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 3) {
          Text("订阅 · 待处理").font(.title2.bold()).accessibilityAddTraits(.isHeader)
          Text(link.name).font(.caption).foregroundStyle(Theme.muted)
        }
        Spacer()
        if model.busy { ProgressView().controlSize(.small) }
        Button("远端任务") { openTasks(nil) }
          .accessibilityIdentifier("subscription.remote.jobs")
        Button("刷新清单") { refresh() }
      }
      if !model.outcome.isEmpty {
        Text(model.outcome).font(.callout).foregroundStyle(Theme.gold)
      }
      if !model.notice.isEmpty {
        Text(model.notice).font(.callout).foregroundStyle(Theme.muted)
      }
    }
  }

  private func workspace(_ box: Box) -> some View {
    let sources = box.sources.filter {
      (filter.isEmpty || $0.sort == filter) && (group.isEmpty || $0.group == group)
        && (sourceID.isEmpty || $0.id == sourceID)
    }
    let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let scopedIDs = Set(sources.map(\.id))
    let matchingSources = Set(sources.filter {
      search.isEmpty || $0.name.localizedStandardContains(search)
    }.map(\.id))
    let visible = box.items.filter {
      scopedIDs.contains($0.source) && scope.includes($0, in: box) && (state.isEmpty || state == $0.state)
        && (matchingSources.contains($0.source) || $0.title.localizedStandardContains(search))
    }
    let matchingIDs = Set(visible.map(\.source)).union(matchingSources)
    let shownSources = sources.filter { matchingIDs.contains($0.id) }
    let allItems = Dictionary(grouping: box.items, by: \.source)
    let sections = box.sections(
      shownSources, visible: visible, filtered: (scope != .all || !state.isEmpty) && sourceID.isEmpty)
    let shelves = Box.shelves(sections)

    return VStack(alignment: .leading, spacing: 10) {
      if scope != .all {
        Text(scope == .pending ? "订阅待处理" : "订阅成果")
          .font(.headline).accessibilityAddTraits(.isHeader)
      }
      filters(box)
      toolbar(box, visible)
      Rectangle().fill(Theme.rule).frame(height: 1)
      HStack(alignment: .top, spacing: 14) {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 10) {
            if model.editing == nil { editor }
            if compact {
              DisclosureGroup("输出计划", isExpanded: $showOutput) { output(box) }
                .padding(10)
                .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: 8))
            }
            if let failed = model.result?.failed, !failed.isEmpty {
              VStack(alignment: .leading, spacing: 4) {
                Text("启动失败 \(failed.count) 条").foregroundStyle(Theme.gold)
                Button("选中失败项重试") { model.retryFailed() }.disabled(model.saved != nil)
              }
            }
            if box.sources.isEmpty {
              Text("尚未订阅，请新增来源或批量导入。").foregroundStyle(Theme.muted)
            } else if !shownSources.isEmpty {
              Button("检查更新（当前来源）") { refresh(shownSources.map(\.id)) }
              let errors = shownSources.filter { !$0.id.hasPrefix("single-") && !$0.error.isEmpty }
              if !errors.isEmpty {
                DisclosureGroup("检查失败 · \(errors.count) 个来源") {
                  ForEach(errors) { source in
                    Button("重试 · " + source.name + " · " + source.error) { refresh([source.id]) }
                  }
                }.foregroundStyle(Theme.gold)
              }
            }
            if !box.sources.isEmpty && visible.isEmpty && hasFilters {
              Text("当前筛选没有条目").font(.callout).foregroundStyle(Theme.muted)
            }
            if shelves.count < 2 {
              ForEach(sections) { sectionView($0, allItems, box) }
            } else {
              ForEach(shelves) { shelf in
                let open = shelfIsOpen(shelf.id, total: sections.count, searching: !search.isEmpty)
                shelfHeader(shelf, open: open, box)
                if open { ForEach(shelf.sections) { sectionView($0, allItems, box) } }
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.trailing, 4)
        }
        if !compact {
          ScrollView {
            VStack(alignment: .leading, spacing: 8) {
              Text("输出计划").font(.headline).accessibilityAddTraits(.isHeader)
              output(box)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
          }
          .frame(width: 240)
          .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: 8))
        }
      }
    }
  }

  private var hasFilters: Bool {
    scope != .all || !filter.isEmpty || !group.isEmpty || !state.isEmpty || !sourceID.isEmpty
      || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func clearFilters() {
    scope = .all
    filter = ""
    group = ""
    state = ""
    sourceID = ""
    query = ""
  }

  private func refresh(_ ids: [String]? = nil) {
    model.run(link) { try await model.load(link, check: ids) }
  }

  private func filters(_ box: Box) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        searchField.frame(width: 180)
        sourcePicker(box)
        categoryPickers(box)
        if hasFilters { Button("清除筛选") { clearFilters() } }
        Spacer(minLength: 0)
      }
      VStack(alignment: .leading, spacing: 6) {
        searchField
        HStack {
          sourcePicker(box)
          if hasFilters { Button("清除筛选") { clearFilters() } }
        }
        ViewThatFits(in: .horizontal) {
          HStack { categoryPickers(box) }
          VStack(alignment: .leading, spacing: 6) { categoryPickers(box) }
        }
      }
    }
    .controlSize(.small)
  }

  private var searchField: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
        .accessibilityHidden(true)
      TextField("搜索标题或来源", text: $query).textFieldStyle(.plain)
      if !query.isEmpty {
        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).foregroundStyle(Theme.muted)
          .accessibilityLabel("清除搜索")
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .background(Theme.soft, in: RoundedRectangle(cornerRadius: 6))
  }

  private func sourcePicker(_ box: Box) -> some View {
    Picker("来源", selection: $sourceID) {
      Text("全部来源").tag("")
      ForEach(box.sources) { Text($0.name).tag($0.id) }
    }.secondaryPicker()
    .labelsHidden()
    .frame(maxWidth: 180)
  }

  @ViewBuilder
  private func categoryPickers(_ box: Box) -> some View {
    Picker("类别", selection: $filter) {
      Text("全部类别").tag("")
      Text("信息").tag("info")
      Text("播客").tag("podcast")
      if model.canGather { Text("会议").tag("meeting") }
    }.secondaryPicker().labelsHidden()
    Picker("组", selection: $group) {
      Text("全部组").tag("")
      ForEach(Set(box.sources.map(\.group)).subtracting([""]).sorted(), id: \.self) {
        Text($0).tag($0)
      }
    }.secondaryPicker().labelsHidden().frame(maxWidth: 150)
    Picker("状态", selection: $state) {
      Text("全部状态").tag("")
      ForEach(labels.keys.sorted(), id: \.self) { Text(labels[$0] ?? "").tag($0) }
    }.secondaryPicker().labelsHidden()
  }

  private func toolbar(_ box: Box, _ visible: [Box.Item]) -> some View {
    let selected = Set(model.choices.ids(.select))
    let count = Text("已选 \(selected.count) · 筛选外 \(selected.subtracting(visible.map(\.id)).count)")
      .font(.callout).foregroundStyle(Theme.muted)
    let eligible = visible.filter { box.selectable($0) && model.choices.actions[$0.id] != .ignore }
    let actions = HStack(spacing: 8) {
      Button("全选当前结果") {
        var next = model.choices
        for item in eligible { next.set(item, .select, true, episode: box.episode) }
        model.choices = next
      }
      .disabled(eligible.isEmpty)
      Button("预览计划") { model.run(link) { try await model.plan(link, box: box) } }
        .buttonStyle(.borderedProminent)
        .disabled(model.choices.actions.isEmpty || model.saved != nil)
    }
    return ViewThatFits(in: .horizontal) {
      HStack {
        count
        Spacer(minLength: 8)
        actions
      }
      VStack(alignment: .leading, spacing: 6) {
        count
        actions
      }
    }
    .controlSize(.small)
  }

  private var editor: some View {
    @Bindable var m = model
    return DisclosureGroup(m.editing == nil ? "新增来源 · 批量导入" : "编辑来源 · 点击展开") {
      TextField("分组", text: $m.group)
      if m.editing == nil {
        Picker("类型", selection: $m.kind) {
          Text("信息").tag("info")
          Text("播客").tag("podcast")
          if m.canGather { Text("会议").tag("meeting") }
        }.secondaryPicker()
        if m.kind == "meeting" {
          Text("填列出全部录像的议程网页，会自动读出分会。也可以填 YouTube 播放列表，会读出整个列表（服务器是旧版时只有最新15个），但没有分会。")
            .font(.callout).foregroundStyle(Theme.muted)
        }
        Toggle("批量导入", isOn: $m.importing)
      }
      if m.importing {
        Text("每行填写名称、空格和 HTTPS 地址，逐条保存")
        TextEditor(text: $m.batch).frame(height: 80)
      } else {
        TextField("名称", text: $m.name)
        if m.editing == nil {
          TextField("HTTPS 地址", text: $m.address)
          Button("仅加入待选，不订阅") {
            model.run(link) {
              let _: Box = try await link.api.call("subscription_clip", ["urls": [m.address]])
              m.clearForm()
              try await m.load(link)
              clearFilters()
            }
          }
          .disabled(m.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          Button("单篇视频收录") { single(m.address) }.disabled(!link.info.episode)
        } else if m.canGather, m.editing?.kind == "podcast" {
          Toggle("这是一场会议", isOn: $m.isMeeting)
        }
      }
      HStack {
        Button("保存来源") { save() }
        Button("取消") { m.clearForm() }
      }
    }
  }

  private func save() {
    model.run(link) {
      if let source = model.editing {
        var payload: [String: Any] = ["id": source.id, "revision": source.revision, "name": model.name, "group": model.group]
        if model.canGather, source.kind == "podcast" { payload["meeting"] = model.isMeeting }
        let _: RemoteSubscriptionReceipt = try await link.api.call("subscription_save", payload)
      } else {
        var lines = model.batch.split(whereSeparator: \.isNewline).map(String.init)
        repeat {
          var name = model.name
          var url = model.address
          if model.importing {
            guard let line = lines.first, let index = line.lastIndex(of: " ") else {
              throw ServiceConnection.Failure(code: 400)
            }
            name = String(line[..<index])
            url = String(line[line.index(after: index)...])
          }
          var payload: [String: Any] = ["name": name, "kind": model.kind, "group": model.group, "url": url]
          if model.kind == "meeting" { (payload["kind"], payload["meeting"]) = ("podcast", true) }
          let _: RemoteSubscriptionReceipt = try await link.api.call("subscription_save", payload)
          if !model.importing { break }
          lines.removeFirst()
          model.batch = lines.joined(separator: "\n")
        } while !lines.isEmpty
      }
      model.clearForm()
      try await model.load(link)
    }
  }

  @ViewBuilder
  private func sectionView(_ section: Box.Section, _ allItems: [String: [Box.Item]], _ box: Box) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      sourceRow(section.source, allItems[section.id] ?? [], box)
      ForEach(section.ready) { item in row(item, box) }
      if !section.ready.isEmpty && !section.other.isEmpty {
        DisclosureGroup("查看其余 \(section.other.count) 条") {
          ForEach(section.other) { item in row(item, box) }
        }.font(.callout)
      } else {
        ForEach(section.other) { item in row(item, box) }
      }
    }
    .padding(.bottom, 8)
    Rectangle().fill(Theme.rule).frame(height: 1)
  }

  /// A long list starts folded. A search opens every group so that no match stays hidden.
  private func shelfIsOpen(_ id: String, total: Int, searching: Bool) -> Bool {
    searching || (shelfChoices[id] ?? (total <= 20))
  }

  private func shelfHeader(_ shelf: Box.Shelf, open: Bool, _ box: Box) -> some View {
    let pending = shelf.sections.flatMap(\.ready).filter { model.choices.actions[$0.id] != .ignore }.count
    return Button { shelfChoices[shelf.id] = !open } label: {
      HStack(spacing: 8) {
        Image(systemName: open ? "chevron.down" : "chevron.right")
          .font(.caption).foregroundStyle(Theme.muted).accessibilityHidden(true)
        Text(shelf.name.isEmpty ? "未分组" : shelf.name).font(.headline)
        Text("\(shelf.sections.count) 个来源 · 待选 \(pending)")
          .font(.caption).foregroundStyle(Theme.muted)
        Spacer(minLength: 0)
      }
      .padding(.vertical, 4)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(.isHeader)
    .accessibilityValue(open ? "已展开" : "已收起")
  }

  private func sourceRow(_ source: Box.Source, _ items: [Box.Item], _ box: Box) -> some View {
    let count = items.filter { $0.state == "new" }.count
    let pending = items.filter { box.selectable($0) && model.choices.actions[$0.id] != .ignore }.count
    return VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .leading, spacing: 4) {
          Text(source.name).font(.system(size: 15, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
          Text("\(source.group.isEmpty ? "未分组" : source.group) · 新增 \(count) · 待选 \(pending)")
            .font(.caption).foregroundStyle(count > 0 ? Theme.accent : Theme.muted)
          if box.isChecking(source) {
            Text("仍在后台检查").font(.caption).foregroundStyle(Theme.accent)
          } else if source.checked > 0 {
            Text(Date(timeIntervalSince1970: Double(source.checked)), format: .dateTime)
              .font(.caption).foregroundStyle(Theme.muted)
          } else if !source.id.hasPrefix("single-") {
            Text("尚未检查").font(.caption).foregroundStyle(Theme.muted)
          }
          if let note = SourceReach.note(URL(string: source.url)) {
            Text(note).font(.caption).foregroundStyle(Theme.muted)
          }
        }
        Spacer(minLength: 0)
        sourceMenu(source)
      }
      if model.canAutomate && source.isFormal && source.automationRevision != nil {
        RemoteScheduleStatus(source: source)
      }
      if model.editing?.id == source.id { editor }
    }
    .padding(10)
    .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: 8))
  }

  private func sourceMenu(_ source: Box.Source) -> some View {
    Menu {
      Button("仅查看本源") {
        clearFilters()
        sourceID = source.id
      }
      Button("查看本源往期") {
        clearFilters()
        sourceID = source.id
        state = "backlog"
      }
      if !source.id.hasPrefix("single-") {
        Divider()
        Button("检查更新") { refresh([source.id]) }
        if model.canAutomate, let draft = RemoteScheduleDraft(source) {
          Button("自动更新设置…") { schedule = draft }
        }
        Button("改名") {
          model.editing = source
          model.isMeeting = source.meeting == true
          model.name = source.name
          model.group = source.group
        }
        .disabled(
          model.editing != nil || !model.name.isEmpty || !model.group.isEmpty
            || !model.address.isEmpty || !model.batch.isEmpty || model.importing)
        Button("退订", role: .destructive) { model.pending = source }
          .disabled(model.editing?.id == source.id)
      }
    } label: {
      Image(systemName: "ellipsis.circle")
        .accessibilityLabel("\(source.name)的来源操作")
    }
    .menuIndicator(.hidden)
    .menuStyle(.borderlessButton)
    .fixedSize()
  }

  private func toggle(_ title: String, _ item: Box.Item, _ action: Box.Action, _ box: Box)
    -> some View
  {
    Toggle(
      title,
      isOn: Binding(
        get: { model.choices.actions[item.id] == action },
        set: {
          model.choices.set(item, action, $0, episode: box.episode)
        })
    ).toggleStyle(.checkbox)
  }

  private func row(_ item: Box.Item, _ box: Box) -> some View {
    let title = Button {
      model.detail = [item.title, item.published, item.url].joined(separator: "\n")
    } label: {
      Text(item.title).font(.system(size: 14, weight: .semibold))
        .foregroundStyle(Theme.accent)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }.buttonStyle(.plain)
    let status = switch model.choices.actions[item.id] {
    case .ignore: "待保存忽略"
    case .restore: "待保存恢复"
    default: labels[item.state] ?? item.state
    }
    let metadata = VStack(alignment: .leading, spacing: 3) {
      title
      Text(item.published.isEmpty ? status : status + " · " + item.published)
        .font(.caption)
        .foregroundStyle(item.state == "failed" ? Theme.gold : Theme.muted)
    }
    let actions = HStack(spacing: 8) {
      if item.actionable {
        if item.job.isEmpty {
          toggle("选择", item, .select, box).disabled(!box.episode && !item.video.isEmpty)
        }
        toggle("忽略", item, .ignore, box)
      }
      if item.state == "ignored" { toggle("恢复", item, .restore, box) }
      if !item.document.isEmpty { document(item.document) }
      if !item.job.isEmpty { job(item.job, completed: item.state == "collected") }
    }.controlSize(.small)
    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        metadata
        Spacer(minLength: 0)
        actions
      }
      VStack(alignment: .leading, spacing: 5) {
        metadata
        actions
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 3)
  }

  private func document(_ id: String) -> some View {
    Button("打开") {
      model.run(link) {
        let doc = try await link.api.read(id)
        model.detail = doc.title + "\n" + (doc.body ?? "")
      }
    }
  }

  private func job(_ id: String, completed: Bool = false) -> some View {
    Button(completed ? "打开已完成任务" : "查看任务") {
      openTasks(id)
    }
  }

  private func output(_ box: Box) -> some View {
    @Bindable var m = model
    return VStack(alignment: .leading, spacing: 8) {
      Text("忽略 \(m.choices.ids(.ignore).count) · 恢复 \(m.choices.ids(.restore).count)")
      if box.episode
        && box.items.contains(where: { $0.mayListen && m.choices.actions[$0.id] == .select })
      {
        Toggle("字幕优先，缺稿时允许转写", isOn: $m.choices.audio)
      }
      if let p = m.preview {
        ForEach(p.groups, id: \.source) { g in
          Text((box.sources.first { $0.id == g.source }?.name ?? g.source) + " · \(g.count) 篇")
        }
        Text("\(p.service) · \(p.model) · \(p.count) 篇")
        if let calls = p.expectedCalls, calls > 0 {
          Text(p.ownModel == nil ? "私人结果 · 模型费用为零 · 不上传本机音频"
               : "私人结果 · 模型费用由模型服务商向你收取 · 不上传本机音频").font(.caption)
          Text("预计整理 \(calls) 期 · 字幕状态在处理时核实").font(.caption)
          if let note = p.callNote { Text(note).font(.caption).fixedSize(horizontal: false, vertical: true) }
        }
        Text("剩余任务额度 " + p.remaining.formatted() + " 次")
        Text(p.allowAudio ? "已允许缺稿转写" : "未允许转写")
        if m.saved == nil {
          Button("保存计划（不启动）") { m.run(link) { try await m.confirm(link) } }
        } else {
          Button("开始处理…") { starting = p.startNote }
        }
      }
      if !compact && !m.detail.isEmpty {
        Button("关闭详情") { m.detail = "" }
        Text(m.detail).textSelection(.enabled)
      }
      if let result = m.result, !result.jobs.isEmpty || !result.documents.isEmpty {
        DisclosureGroup("启动回执 · \(result.jobs.count) 个任务 · \(result.documents.count) 篇文档") {
          ForEach(result.jobs, id: \.id) { j in
            HStack {
              Text(j.state)
              job(j.id, completed: ["completed", "done", "succeeded"].contains(j.state))
            }
          }
          ForEach(result.documents, id: \.self) { id in
            HStack {
              Text(id)
              document(id)
            }
          }
        }
      }

    }

  }
}

private struct RemoteSubscriptionReceipt: Decodable { let id: String }
