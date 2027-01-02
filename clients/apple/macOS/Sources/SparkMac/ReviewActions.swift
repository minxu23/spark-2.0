import SwiftUI

struct ReviewTurn: Codable, Identifiable {
  var id = UUID()
  let text: String
  let sources: [String]
  var parent: UUID? = nil
  var paragraphs: [String:Int]? = nil
  var anchors: [String:EvidenceAnchor]? = nil
  var references: [String:EvidenceAnchor]? = nil
  var question: String? = nil
  var relationReasons: [String: String]? = nil

  var dialogue: (question: String?, answer: String) {
    if let question {
      let prefix = question + "\n\n"
      guard text.hasPrefix(prefix) else { return (nil, text) }
      return (question, String(text.dropFirst(prefix.count)))
    }
    // The existing format stores the question before the first blank line.
    guard let boundary = text.range(of: "\n\n") else { return (nil, text) }
    return (String(text[..<boundary.lowerBound]), String(text[boundary.upperBound...]))
  }

  func citations(_ index:Int) -> [(String,EvidenceAnchor?)] {
    let prefix=String(index+1)
    let labels=references?.keys.filter{$0==prefix || $0.hasPrefix(prefix+".")}.sorted() ?? []
    if !labels.isEmpty {return labels.map{($0,references?[$0])}}
    return [(prefix,sources.indices.contains(index) ? anchors?[sources[index]] : nil)]
  }

  func context(in turns: [ReviewTurn]) -> String {
    var node: ReviewTurn? = self
    var seen = Set<UUID>()
    var parts = [String]()
    while let turn = node, parts.count < 6, seen.insert(turn.id).inserted {
      let dialogue = turn.dialogue
      if dialogue.answer.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("这个我做不了") {
        parts.append(String((dialogue.question ?? turn.question ?? "").prefix(1500)))
      } else {
        parts.append(String(turn.text.prefix(1500)))
      }
      node = turns.first { $0.id == turn.parent }
    }
    return parts.reversed().filter { !$0.isEmpty }.joined(separator: "\n\n")
  }
}

struct ReviewReadingActivity {
  struct Day: Identifiable {
    let id: Date
    let count: Int
  }

  let days: [Day]
  let articleIDs: Set<String>

  init(dates: [String: Date], now: Date, calendar: Calendar) {
    let today = calendar.startOfDay(for: now)
    let week = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
    let dateRange = (week.first ?? today)...now
    let included = dates.filter { dateRange.contains($0.value) }
    let byDay = Dictionary(grouping: included.values, by: calendar.startOfDay(for:))
    articleIDs = Set(included.keys)
    days = week.map { Day(id: $0, count: byDay[$0]?.count ?? 0) }
  }
}

struct Organization: Codable {
  struct Entry: Codable, Equatable {
    var tags = [String]()
    var folded = false
  }
  struct Change: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var action: String
    var before: [String: Entry]
    var previousStars: [String: Bool]
    var aliasEdits: [AliasEdit]?
    var previousLater: [String: Bool]?
  }
  var entries = [String: Entry]()
  var history = [Change]()
  /// Topics that the person put together, with the one that stands for each. Nil in what earlier versions stored.
  var merged: [String: String]?
  /// Pairs of names that the person said are not the same topic.
  var apart: [String]?
  /// Topics that the person called wrong, with when. They do not come back as 「划线最多的主题」 for a while.
  var wrongTopics: [String: Date]?

  /// Sources that are one row on their shelf.
  var foldedSources: [String]?

  mutating func setFolded(_ source: String, _ isFolded: Bool) {
    var all = (foldedSources ?? []).filter { $0 != source }
    if isFolded { all.append(source) }
    foldedSources = all.isEmpty ? nil : all
  }

  static let wrongDays = 7.0

  static func pair(_ one: String, _ other: String) -> String { [one, other].sorted().joined(separator: "\n") }

  func isApart(_ one: String, _ other: String) -> Bool { apart?.contains(Self.pair(one, other)) == true }

  mutating func setApart(_ one: String, _ other: String, _ isApart: Bool) {
    let name = Self.pair(one, other)
    var all = (apart ?? []).filter { $0 != name }
    if isApart { all.append(name) }
    apart = all.isEmpty ? nil : all
  }

  func isWrong(_ topic: String, now: Date = Date()) -> Bool {
    wrongTopics?[topic].map { now.timeIntervalSince($0) < Self.wrongDays * 86_400 } == true
  }

  mutating func allowAgain(_ topic: String) {
    wrongTopics?[topic] = nil
    if wrongTopics?.isEmpty == true { wrongTopics = nil }
  }

  /// Those still held back.
  func wrongNow(now: Date = Date()) -> [String] { (wrongTopics ?? [:]).keys.filter { isWrong($0, now: now) }.sorted() }

  mutating func callWrong(_ topic: String, now: Date = Date()) {
    var all = (wrongTopics ?? [:]).filter { now.timeIntervalSince($0.value) < Self.wrongDays * 86_400 }
    all[topic] = now
    wrongTopics = all
  }

  mutating func merge(_ name: String, into other: String) {
    guard name != other, !name.isEmpty, !other.isEmpty else { return }
    try? combine([name], into: other)
  }

  mutating func separate(_ name: String) {
    guard let target = merged?[name] else { return }
    let edit = AliasEdit(name: name, before: target, after: nil)
    let change = Change(action: "分开主题 · " + name, before: [:], previousStars: [:], aliasEdits: [edit])
    history = Array(([change] + history).prefix(30))
    merged?[name] = nil
    if merged?.isEmpty == true { merged = nil }
  }
}

extension Workspace {
  func applyOrganization(_ ids: Set<String>, action: String, tag: String) {
    guard let jobs, !ids.isEmpty else { return }
    var state = jobs.latestOrganization()
    var change = Organization.Change(
      action: action + (action == "加标签" ? " · " + tag : ""), before: [:], previousStars: [:])
    for a in articles where ids.contains(a.id) {
      var entry = state.entries[a.id] ?? .init()
      let old = entry
      switch action {
      case "加标签":
        guard !tag.isEmpty, !a.tags.contains(tag) else { continue }
        entry.tags.append(tag)
      case "折叠": entry.folded = true
      case "展开": entry.folded = false
      case "星标":
        guard !stars.contains(a.id) else { continue }
        change.previousStars[a.id] = false
        toggleFlag(a, star: true, manual:false)
      case "稍后再读":
        guard !later.contains(a.id) else { continue }
        change.previousLater = (change.previousLater ?? [:]).merging([a.id: false]) { $1 }
        toggleFlag(a, star: false, manual:false)
      default: continue
      }
      if entry != old {
        change.before[a.id] = old
        state.entries[a.id] = entry
      }
    }
    if !change.before.isEmpty || !change.previousStars.isEmpty || change.previousLater != nil {
      state.history = Array(([change] + state.history).prefix(30))
      jobs.organization = state
    }
  }
  func undoOrganization() {
    guard let jobs else {return}
    var state=jobs.latestOrganization()
    guard let change = state.history.first, change.id == jobs.organization.history.first?.id else {
      jobs.organization=state
      return
    }
    if let edits = change.aliasEdits, !state.restoreAliases(edits) { return }
    for (id, entry) in change.before { state.entries[id] = entry }
    for a in articles where change.previousStars[a.id] != nil && stars.contains(a.id) {
      toggleFlag(a, star: true, manual:false)
    }
    for a in articles where change.previousLater?[a.id] != nil && later.contains(a.id) {
      toggleFlag(a, star: false, manual:false)
    }
    state.history.removeFirst()
    jobs.organization = state
  }
}

struct OrganizationSheet: View {
  let ws: Workspace
  @Bindable var jobs: LibraryJobs
  @State private var action = "折叠"
  @State private var tag = ""
  @State private var query = ""
  @State private var chosen = Set<String>()
  @State private var confirm = false
  @State private var word = ""
  @State private var source = ""
  @State private var newName = ""
  @State private var asking: Task<Void, Never>?
  @State private var answer = ""
  @Environment(\.dismiss) var dismiss
  var body: some View {
    let items = ws.articles.filter { article in
      if action == "展开" && jobs.organization.entries[article.id]?.folded != true { return false }
      if action == "改标签名" { return article.tags.contains(query) }
      return OrganizeRequest.matches(article, words: query, source: source, selection: ws.selection)
    }
    let ids = Set(items.map(\.id))
    let apply = chosen.intersection(ids)
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("整理资料").font(.title2.bold())
        Spacer()
        Button("关闭") { dismiss() }
      }
      HStack {
        TextField("交代一句，例如：把某个来源的文章加上标签", text: $word).onSubmit(ask).accessibilityIdentifier("organize.word")
        if asking == nil {
          Button("让模型理解", action: ask).disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
        } else {
          ProgressView().controlSize(.small)
          Button("停止") { asking?.cancel(); asking = nil }
        }
      }
      Text(answer.isEmpty ? "这句话、标签名和来源名会发给复盘所选的模型，不发文章内容。结果先列出来，确认后才执行。" : answer)
        .font(.caption).foregroundStyle(Theme.muted)
      Picker("操作", selection: $action) {
        ForEach(OrganizeRequest.actions, id: \.self) { Text($0) }
      }.secondaryPicker().pickerStyle(.segmented)
      if action == "加标签" { TextField("标签名", text: $tag) }
      if action == "改标签名" { TextField("新名字", text: $newName) }
      if !source.isEmpty, action != "改标签名" {
        HStack {
          Text("来源：\(source)").font(.caption)
          Button("不限来源") { source = ""; chosen = [] }.buttonStyle(.link)
        }
      }
      TextField(action == "改标签名" ? "现在的标签名" : "输入关键词查找全库，留空仅使用本次选材", text: $query)
      HStack {
        Text(action == "改标签名" ? "全库带「\(query)」的 \(items.count) 篇都会改" : "预览 · 已选 \(apply.count) / \(items.count)")
        Spacer()
        if action != "改标签名" {
          Button("全选结果") { chosen = ids }
          Button("取消全选") { chosen = [] }
        }
      }
      List(items) { item in
        if action == "改标签名" {
          VStack(alignment:.leading) { Text(item.title).fixedSize(horizontal:false,vertical:true); Text(item.source).font(.caption).foregroundStyle(Theme.muted) }
        } else { Toggle(
          isOn: Binding(
            get: { chosen.contains(item.id) },
            set: { v in
              if v { chosen.insert(item.id) } else { chosen.remove(item.id) }
            })
        ) { VStack(alignment:.leading) { Text(item.title).fixedSize(horizontal:false,vertical:true); Text(item.source).font(.caption).foregroundStyle(Theme.muted) } }
        }
      }
      Text(action == "改标签名" ? "带旧标签的文章会归到新名字下，可以撤销。" : "仅保存本机整理状态。折叠项在今天和分类书架隐藏，可在「展开」或「全部」找回。").font(.caption)
      if let last = jobs.organization.history.first {
        DisclosureGroup("最近操作 · \(last.action)") {
          ForEach(jobs.organization.history.prefix(4)) { c in
            let count = c.aliasEdits.map { "\($0.count) 个别名" } ?? "\(c.before.count+c.previousStars.count+(c.previousLater?.count ?? 0)) 篇"
            Text(c.date.formatted() + "　" + c.action + "　" + count)
          }
        }
      }
      HStack {
        Button("撤销上次整理") { ws.undoOrganization() }.disabled(jobs.organization.history.isEmpty)
        Spacer()
        Button(action == "改标签名" ? "确认改名…" : "确认\(action) \(apply.count) 篇…") { confirm = true }.buttonStyle(.borderedProminent)
          .disabled(
            asking != nil || action == "改标签名"
              ? items.isEmpty || newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              : apply.isEmpty || (action == "加标签" && tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
      }
    }.padding(26).frame(width: 630, height: 580)
      .onAppear {
        chosen = ws.selection
        let question = jobs.question
        if let verb = ["展开", "折叠", "加标签", "星标"].first(where: question.contains) {
          action = verb
          let values = question.matches(of: /[「“]([^」”]+)[」”]/).map { String($0.1) }
          if verb == "加标签" { tag = values.last ?? "" }
          query = (verb == "加标签" ? Array(values.dropLast()) : values).joined(separator: " ")
          if !query.isEmpty { chosen = [] }
        }
      }
      .confirmationDialog(
        action == "改标签名" ? "把全库 \(items.count) 篇的标签「\(query)」改名为「\(newName)」？" : "对所选 \(apply.count) 篇执行「\(action)」？", isPresented: $confirm
      ) {
        Button("执行") {
          if action == "改标签名" {
            var state = jobs.latestOrganization()
            let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            // A name that was put under another would turn into that one.
            if let other = state.merged?[name] { answer = "「\(name)」已经归入「\(other)」。请先在主题里分开，或直接改成「\(other)」。"; return }
            do {
              try state.combine([query], into: name)
              jobs.organization = state
              dismiss()
            } catch { answer = error.localizedDescription }
          } else {
            ws.applyOrganization(
              apply, action: action, tag: tag.trimmingCharacters(in: .whitespacesAndNewlines))
            dismiss()
          }
        }
      }
      .onDisappear { asking?.cancel() }
  }

  private func ask() {
    let said = word.trimmingCharacters(in: .whitespacesAndNewlines)
    let model = jobs.model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !said.isEmpty, asking == nil else { return }
    guard !model.isEmpty else { answer = "请先在「我的 → 助手与模型」为复盘填写模型。"; return }
    let connection = ModelConnection(provider: jobs.provider, model: model)
    let context = OrganizeRequest.context(
      tags: orderedUnique(ws.articles.flatMap(\.tags)), sources: orderedUnique(ws.articles.map(\.source)))
    answer = "正在理解…"
    asking = Task {
      do {
        let reply = try await connection.ask(OrganizeRequest.question(said), context: context)
        try Task.checkCancellation()
        if let request = OrganizeRequest.read(reply) { fill(request) } else { answer = OrganizeRequest.cannot }
      } catch {
        if !Task.isCancelled { answer = error.localizedDescription }
      }
      asking = nil
    }
  }

  private func fill(_ request: OrganizeRequest) {
    action = request.action
    tag = request.action == "加标签" ? request.tag : ""
    newName = request.action == "改标签名" ? request.tag : ""
    query = request.words
    // A rename counts everywhere, so it names no source.
    guard request.action != "改标签名" else {
      source = ""
      let count = ws.articles.filter { $0.tags.contains(request.words) }.count
      answer = request.source.isEmpty ? "改名对全库生效，共 \(count) 篇。" : "标签改名只能对全库做，不能只改一个来源。共 \(count) 篇。"
      return
    }
    guard let named = OrganizeRequest.resolve(request.source, among: orderedUnique(ws.articles.map(\.source))) else {
      source = ""; chosen = []; answer = "有几个来源的名字里都有「\(request.source)」，请说全名。"
      return
    }
    source = named
    let found = ws.articles.filter { OrganizeRequest.matches($0, words: request.words, source: named, selection: ws.selection) }
    chosen = Set(found.map(\.id))
    answer = found.isEmpty ? "没有找到符合的文章。可以改一下关键词。" : "找到 \(found.count) 篇，核对后再确认。"
  }
}
