import Foundation

extension ServiceConnection.Info {
  var canAutomateSubscriptions: Bool {
    canSubscribe && subscriptionAutomation == true
  }

  var canSubscribe: Bool {
    subscriptionSources == true && !paired && ["owner", "member"].contains(role)
  }
}

struct RemoteSubscription: Decodable, Sendable {
  struct Source: Decodable, Identifiable, Sendable {
    let id, name, kind, url, group, error: String
    let revision, checked: Int
    var interval, nextCheck, automationRevision, lastQueued: Int?
    var autoCollect: Bool?
    var lastRun: String?
    /// A podcast whose talks belong together as one meeting. Missing on older services.
    var meeting: Bool? = nil
    var sort: String { meeting == true ? "meeting" : kind }

    var isFormal: Bool { !id.hasPrefix("single-") }
  }
  struct Item: Decodable, Identifiable, Sendable {
    let id, source, title, url, published, video, state, job, document: String
    /// Only a service that can fetch from ordinary podcasts sends these.
    var audio: Bool? = nil
    var captions: Bool? = nil
    var mayListen: Bool { !video.isEmpty || audio == true }
    /// Without permission to listen, a podcast that publishes no transcript gives the text of its page.
    func isEpisode(listening: Bool) -> Bool { !video.isEmpty || captions == true || (audio == true && listening) }
    var actionable: Bool { ["failed", "new", "backlog", "unknown"].contains(state) }
  }
  let sources: [Source]
  let items: [Item]
  let version, service: String
  var episode: Bool
  /// Sources that the service still checks after its reply. Missing on older services.
  var checking: [String]?

  func isChecking(_ source: Source) -> Bool { checking?.contains(source.id) == true }

  struct Section: Identifiable {
    let source: Source
    var id: String { source.id }
    let ready: [Item]
    let other: [Item]
  }

  func selectable(_ item: Item) -> Bool {
    item.actionable && item.job.isEmpty && (episode || item.video.isEmpty)
  }

  func sections(_ sources: [Source], visible: [Item], filtered: Bool) -> [Section] {
    let rows = Dictionary(grouping: visible, by: \.source)
    var first = [Section]()
    var rest = [Section]()
    for source in sources {
      let items = rows[source.id] ?? []
      if filtered && items.isEmpty { continue }
      let section = Section(
        source: source, ready: items.filter(selectable),
        other: items.filter { !selectable($0) })
      if section.ready.isEmpty { rest.append(section) } else { first.append(section) }
    }
    return first + rest
  }

  /// Sections of one group, in the order the groups first appear. An empty name means no group.
  static func shelves(_ sections: [Section]) -> [Shelf] {
    var shelves = [Shelf]()
    var places = [String: Int]()
    for section in sections {
      let name = section.source.group
      if let place = places[name] {
        shelves[place].sections.append(section)
      } else {
        places[name] = shelves.count
        shelves.append(Shelf(name: name, sections: [section]))
      }
    }
    return shelves
  }

  struct Shelf: Identifiable {
    let name: String
    var sections: [Section]
    var id: String { name }
  }

  struct Preview: Decodable, Sendable {
    struct Group: Decodable, Sendable {
      let source: String
      let count: Int
    }
    let plan, service, model: String
    let groups: [Group]
    let count: Int
    let expectedCalls: Int?
    let paidModel: Bool?
    let modelCost, audioUploadBytes: Int?
    let result: String?
    var payer: String? = nil
    var provider: String? = nil
    var calls: Int? = nil, mostCalls: Int? = nil
    var usd: Double? = nil, mostUsd: Double? = nil

    /// What a service says its summaries may send, and about what that costs.
    var callNote: String? {
      guard ownModel != nil, let calls, let mostCalls else { return nil }
      let money = usd.map { "约 $\($0)" + (mostUsd.map { "，最多约 $\($0)" } ?? "") } ?? "这个模型没有价格资料"
      return "节目小结的模型请求约 \(calls) 次，最多 \(mostCalls) 次；\(money)。文章整理另计。"
    }

    /// The model that the member chose and pays for directly.
    var ownModel: String? { paidModel == true && payer == "member" && !model.isEmpty ? model : nil }

    /// What the member agrees to when the saved plan starts.
    var startNote: String {
      let start = "将按保存的计划处理 \(count) 篇。"
      guard let calls = expectedCalls, calls > 0 else { return start + "不使用任务额度，不调用模型。" }
      let quota = start + "其中 \(calls) 期节目，使用 \(calls) 次任务额度。"
      return quota + (ownModel.map(ServiceConnection.EpisodeTerms.note) ?? "处理方式：\(model)。模型费用为零。")
    }

    func permits(videos: Int) -> Bool {
      if videos == 0 { return (expectedCalls ?? 0) == 0 }
      return expectedCalls == videos && remaining >= Double(videos) && remaining.rounded() == remaining
        && (paidModel == false || ownModel != nil) && modelCost == 0 && audioUploadBytes == 0 && result == "private"
    }
    let remaining: Double
    let allowAudio: Bool
  }
  struct Saved: Decodable, Sendable { let plan: String }
  struct Result: Decodable, Sendable {
    struct Job: Decodable, Sendable { let id, state: String }
    let jobs: [Job]
    let documents: [String]
    let failed: [String]?
  }
  enum Action { case select, ignore, restore }
  struct Choices {
    private(set) var actions = [String: Action]()
    var audio = false

    mutating func set(_ item: Item, _ action: Action, _ enabled: Bool, episode: Bool) {
      if !enabled {
        if actions[item.id] == action { actions[item.id] = nil }
        return
      }
      guard action == .restore ? item.state == "ignored" : item.actionable else { return }
      guard action != .select || (item.job.isEmpty && (episode || item.video.isEmpty)) else { return }
      actions[item.id] = action
    }

    mutating func reconcile(_ box: RemoteSubscription) {
      let old = actions
      actions.removeAll()
      for item in box.items {
        if let action = old[item.id] { set(item, action, true, episode: box.episode) }
      }
    }

    func ids(_ action: Action) -> [String] {
      actions.filter { $0.value == action }.keys.sorted()
    }
  }
}

@MainActor @Observable
final class RemoteSubscriptionModel {
  typealias Box = RemoteSubscription
  var inbox: Box?
  private(set) var canAutomate = false
  private var episodeQuota: Int?
  private var episodeTerms: ServiceConnection.EpisodeTerms?
  private(set) var canAutoCollect = false
  var choices = Box.Choices() {
    didSet {
      preview = nil
      saved = nil
    }
  }
  var preview: Box.Preview?
  var saved: String?
  var result: Box.Result?
  var notice = ""
  /// What became of the last start, as far as it is known. Stays until the next action, whatever a background check reports.
  private(set) var outcome = ""
  var busy = false
  var detail = ""
  var name = ""
  var group = ""
  var address = ""
  /// `meeting` stands for a podcast that is a meeting.
  var kind = "info"
  var isMeeting = false
  private(set) var canGather = false
  var editing: Box.Source?
  var pending: Box.Source?
  var importing = false
  var batch = ""
  private var work: Task<Void, Never>?
  private var generation = UUID()

  func clearForm() {
    name = ""
    group = ""
    address = ""
    editing = nil
    importing = false
    batch = ""
  }

  func reset() {
    generation = UUID()
    work?.cancel()
    work = nil
    busy = false
    inbox = nil
    canAutomate = false
    episodeQuota = nil
    canAutoCollect = false
    choices = .init()
    result = nil
    pending = nil
    detail = ""
    clearForm()
    notice = ""
    outcome = ""
  }

  // Hide private data during a network outage. Only a verified reload can reveal the draft.
  func suspend(_ error: Error) {
    let code = (error as? ServiceConnection.Failure)?.code
    if code == 401 || code == 403 {
      reset()
      notice = "订阅权限已失效，请重新连接。"
      return
    }
    generation = UUID()
    work?.cancel()
    work = nil
    busy = false
    inbox = nil
    canAutomate = false
    episodeQuota = nil
    canAutoCollect = false
    pending = nil
    detail = ""
    preview = nil
    saved = nil
    notice = "无法核实订阅权限，请刷新。"
  }

  func verify(_ link: ServiceLink) async throws {
    let info = try await link.api.capabilities()
    guard info.canSubscribe, info.workspace.utf8.elementsEqual(link.info.workspace.utf8),
      info.member.utf8.elementsEqual(link.info.member.utf8), info.service == link.info.service
    else { throw ServiceConnection.Failure(code: 403) }
    try Task.checkCancellation()
    canAutomate = info.canAutomateSubscriptions
    canGather = info.subscriptionMeetings == true
    if !canGather, kind == "meeting" { kind = "podcast" }
    episodeQuota = info.canRunEpisodes ? info.remaining : nil
    episodeTerms = info.episodeTerms
    canAutoCollect = canAutomate && info.canRunEpisodes
  }

  /// Checks the permission in the background. An outage must not cut off a request that is still running.
  func recheck(_ link: ServiceLink) async {
    do { try await verify(link) } catch {
      let code = (error as? ServiceConnection.Failure)?.code
      if !Task.isCancelled, !busy || code == 401 || code == 403 { suspend(error) }
    }
  }

  func run(_ link: ServiceLink, _ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    notice = ""
    outcome = ""
    let stamp = generation
    work = Task {
      defer {
        if stamp == generation {
          busy = false
          work = nil
        }
      }
      var verified = false
      do {
        try Task.checkCancellation()
        try await verify(link)
        verified = true
        try Task.checkCancellation()
        try await action()
      } catch {
        guard generation == stamp else { return }
        let code = (error as? ServiceConnection.Failure)?.code
        if !verified || code == 401 || code == 403 {
          suspend(error)
          return
        }
        preview = nil
        saved = nil
        let unanswered = error is UnansweredStart
        if unanswered { outcome = UnansweredStart.note }
        if unanswered || code == 404 || code == 409 || (error as? URLError)?.code == .timedOut {
          do { try await load(link) } catch {
            guard generation == stamp else { return }
            suspend(error)
            return
          }
          let failure = error as? ServiceConnection.Failure
          if unanswered {
            notice = ""
          } else if failure?.reason == "source_unreadable" {
            notice = SourceReach.refusal
          } else if failure?.modelChanged == true {
            notice = ServiceConnection.EpisodeTerms.changed + "，没有开始处理。请重新预览。"
          } else {
            notice = "来源可能重复、版本变化或请求超时。请核对最新清单再操作。"
          }
        } else {
          notice = code == 400 ? "请检查输入。" : "请求失败，请刷新清单核对结果。"
        }
      }
    }
  }

  func load(_ link: ServiceLink, check: [String]? = nil) async throws {
    let box: Box
    if let check, !check.isEmpty {
      var latest: Box?
      for start in stride(from: 0, to: check.count, by: 6) {
        try Task.checkCancellation()
        let batch = Array(check[start..<min(start + 6,check.count)])
        let response: Box = try await link.api.call("subscription_check", ["ids": batch])
        guard response.service == link.info.service else { throw ServiceConnection.Failure(code:403) }
        latest = response
      }
      guard let latest else { throw ServiceConnection.Failure(code:400) }
      box = latest
    } else {
      box = try await link.api.call("subscription_inbox")
    }
    try apply(box, from: link)
    if check?.isEmpty == false {
      let waiting = box.checking?.count ?? 0
      notice = waiting > 0 ? "\(waiting) 个来源仍在后台检查，完成后会自动更新清单。" : "检查完成。"
    }
  }

  /// Rereads the list while the service still checks. Leaves the page usable, and never drops a plan under review.
  func followChecks(_ link: ServiceLink) async {
    guard !busy, preview == nil, saved == nil, let before = inbox?.checking, !before.isEmpty else { return }
    let stamp = generation
    guard let box: Box = try? await link.api.call("subscription_inbox"),
      stamp == generation, !busy, preview == nil, saved == nil else { return }
    guard (try? apply(box, from: link)) != nil else { return }
    if box.checking?.isEmpty != false { notice = "后台检查已完成，清单已更新。" }
  }

  func schedule(_ draft: RemoteScheduleDraft, on link: ServiceLink, confirmed: Bool) async throws {
    guard canAutomate else {
      notice = "当前服务未开放自动更新设置。"
      return
    }
    guard !draft.autoCollect || canAutoCollect else {
      notice = "当前服务未开放自动加工。"
      return
    }
    guard let source = inbox?.sources.first(where: { $0.id == draft.id }),
      source.automationRevision == draft.revision else { throw ServiceConnection.Failure(code: 409) }
    let updated = try await link.api.scheduleSubscription(draft, source: source, confirmed: confirmed)
    try apply(updated, from: link)
    notice = "自动更新设置已保存。"
  }

  private func apply(_ box: Box, from link: ServiceLink) throws {
    try Task.checkCancellation()
    guard box.service == link.info.service else { throw ServiceConnection.Failure(code: 403) }
    var box = box
    box.episode = box.episode && episodeQuota != nil
    choices.reconcile(box)
    inbox = box
  }

  func plan(_ link: ServiceLink, box: Box) async throws {
    let selected = choices.ids(.select)
    let audio =
      choices.audio && box.items.contains { $0.mayListen && choices.actions[$0.id] == .select }
    var payload: [String: Any] = [
      "version": box.version, "selected": selected, "ignore": choices.ids(.ignore),
      "restore": choices.ids(.restore), "allowAudio": audio,
    ]
    // Older services know neither these fields nor this question.
    if box.items.contains(where: { $0.audio != nil || $0.captions != nil }) { payload["podcasts"] = true }
    let value: Box.Preview = try await link.api.call("subscription_plan", payload)
    let videos = box.items.filter { $0.isEpisode(listening: audio) && choices.actions[$0.id] == .select }.count
    guard value.permits(videos: videos), videos <= (episodeQuota ?? 0),
      value.service == box.service, value.allowAudio == audio, value.count == selected.count,
      !value.plan.isEmpty
    else { throw ServiceConnection.Failure(code: 409) }
    preview = value
  }

  func confirm(_ link: ServiceLink) async throws {
    guard let preview, saved == nil else { return }
    guard (preview.expectedCalls ?? 0) <= (episodeQuota ?? 0) else { throw ServiceConnection.Failure(code: 409) }
    let receipt: Box.Saved = try await link.api.call("subscription_confirm", ["plan": preview.plan])
    guard receipt.plan == preview.plan else { throw ServiceConnection.Failure(code: 409) }
    saved = receipt.plan
    notice = "计划已保存，尚未启动处理。"
    if preview.count == 0 {
      choices = .init()
      try await reload(link, after: "计划已保存")
    }
  }

  /// The change before this was made. A list that can't be read again must not look like a failure of that change.
  private func reload(_ link: ServiceLink, after done: String) async throws {
    do { try await load(link) } catch {
      let code = (error as? ServiceConnection.Failure)?.code
      if Task.isCancelled || code == 401 || code == 403 { throw error }
      outcome = done + "，清单未能刷新。请点「刷新清单」。"
    }
  }

  /// The service may have started the plan, or may still do so.
  struct UnansweredStart: Error {
    static let note = "没有收到启动结果，可能已开始处理。请稍后刷新清单和任务，核对后再重新选择。"
  }

  func retryFailed() {
    guard let inbox, let failed = result?.failed else { return }
    let ids = Set(failed)
    var draft = choices
    var count = 0
    for item in inbox.items where ids.contains(item.id) && inbox.selectable(item) {
      guard draft.actions[item.id] != .ignore else { continue }
      draft.set(item, .select, true, episode: inbox.episode)
      count += 1
    }
    if count > 0 {
      choices = draft
      notice = "已选中 \(count) 条失败项，请核对全部选择后重新预览。"
    } else {
      notice = "暂无可重试项，请刷新清单或检查忽略记录。"
    }
  }

  func start(_ link: ServiceLink) async throws {
    guard let saved, let preview, preview.count > 0 else { return }
    guard (preview.expectedCalls ?? 0) <= (episodeQuota ?? 0) else { throw ServiceConnection.Failure(code: 409) }
    self.saved = nil
    result = nil
    if (preview.expectedCalls ?? 0) > 0, episodeTerms?.still(preview.ownModel, from: preview.provider) != true {
      throw ServiceConnection.Failure(code: 409, reason: "terms_changed")
    }
    do {
      result = try await link.api.call("subscription_start", ["plan": saved]) as Box.Result
    } catch let error as ServiceConnection.Failure where error.code < 500 || error.reason == "worker_disabled" {
      throw error
    } catch {
      if Task.isCancelled { throw error }
      throw UnansweredStart()
    }
    choices = .init()
    try await reload(link, after: "已开始处理")
  }
}
