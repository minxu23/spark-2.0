import Foundation
import Synchronization
import Testing

@testable import SparkMac

@MainActor
struct RemoteSubscriptionTests {
  typealias Box = RemoteSubscription
  func link(_ status: Int = 200, partial: Bool = false, startRefusal: String? = nil,
    planned: String? = nil, terms: String? = nil, start: (@Sendable () throws -> Int)? = nil, reloadFails: (@Sendable () -> Bool)? = nil) throws -> ServiceLink {
    let info = ServiceConnection.Info(
      version: 1, workspace: "w", service: "team", member: "m", role: "member", paired: false,
      episode: false, subscriptionSources: true, remaining: 3)
    let api = try ServiceConnection(
      address: "https://fixture.invalid", token: String(repeating: "x", count: 32)
    ) { request in
      let url = try #require(request.url)
      #expect(request.httpMethod == "POST")
      #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
      let body = try #require(
        JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
      let json: String
      switch url.path {
      case "/v1/capabilities":
        json =
          #"{"version":1,"workspace":"w","service":"team","member":"m","role":"member","paired":false,"episode":\#(terms != nil),"subscriptionSources":true,"remaining":3\#(terms.map { #","episodeTerms":"# + $0 } ?? "")}"#
      case "/v1/subscription_check", "/v1/subscription_inbox":
        if url.path.hasSuffix("inbox"), reloadFails?() == true { throw URLError(.networkConnectionLost) }
        if url.path.hasSuffix("check") {
          #expect(body["ids"] as? [String] == ["s"])
        } else {
          #expect(body.isEmpty)
        }
        json =
          #"{"version":"v","service":"team","episode":\#(terms != nil),"sources":[{"id":"s","name":"N","kind":"info","group":"g","url":"u","checked":0,"revision":1,"error":""}],"items":[{"id":"i","source":"s","title":"T","url":"u","published":"","video":"\#(terms == nil ? "" : "abcdefghijk")","state":"new","job":"","document":""}]}"#
      case "/v1/subscription_plan":
        #expect(body["selected"] as? [String] == ["i"])
        #expect(body["allowAudio"] as? Bool == false)
        #expect(body["version"] as? String == "v")
        json = planned ??
          #"{"plan":"p","groups":[{"source":"s","count":1}],"count":1,"service":"team","model":"M","allowAudio":false,"remaining":2.5}"#
      case "/v1/subscription_confirm":
        #expect(body["plan"] as? String == "p")
        json = #"{"plan":"p"}"#
      case "/v1/subscription_start" where startRefusal != nil:
        return (
          Data(#"{"error":"\#(startRefusal!)"}"#.utf8),
          HTTPURLResponse(url: url, statusCode: 409, httpVersion: nil, headerFields: nil)!
        )
      case "/v1/subscription_start" where start != nil:
        return (Data(#"{"jobs":[{"id":"j","state":"queued"}],"documents":[]}"#.utf8),
          HTTPURLResponse(url: url, statusCode: try start!(), httpVersion: nil, headerFields: nil)!)
      case "/v1/subscription_start":
        #expect(body["plan"] as? String == "p")
        json =
          partial
          ? #"{"jobs":[],"documents":["d"],"failed":["i"]}"# : #"{"jobs":[],"documents":["d"]}"#
      case "/v1/status":
        #expect(body["id"] as? String == "job")
        json = #"{"id":"job","state":"done","stage":"done","summary":"摘要","transcript":"完整文稿"}"#
      default: throw ServiceConnection.Failure(code: 400)
      }
      return (
        Data(json.utf8),
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
      )
    }
    return ServiceLink(api: api, info: info)
  }

  @Test func privateDocument() async throws {
    let m = RemoteSubscriptionModel()
    let l = try link()
    try await m.verify(l)
    try await m.load(l, check: ["s"])
    let box = try #require(m.inbox)
    m.choices.set(box.items[0], .select, true, episode: false)
    try await m.plan(l, box: box)
    try await m.start(l)
    #expect(m.result == nil)
    try await m.confirm(l)
    #expect(m.saved == "p")
    #expect(m.result == nil)
    try await m.start(l)
    #expect(m.result?.documents == ["d"])
    #expect(m.saved == nil)
  }

  /// The member agreed to another model than the one that is set now.
  @Test(arguments: [("terms_changed", true), ("inbox_changed", false)])
  func changedModelStopsTheStart(reason: String, named: Bool) async throws {
    let m = RemoteSubscriptionModel()
    let l = try link(startRefusal: reason)
    try await m.verify(l)
    try await m.load(l, check: ["s"])
    let box = try #require(m.inbox)
    m.choices.set(box.items[0], .select, true, episode: false)
    try await m.plan(l, box: box)
    try await m.confirm(l)
    m.run(l) { try await m.start(l) }
    while m.busy { try await Task.sleep(for: .milliseconds(5)) }
    #expect(m.result == nil)
    #expect(m.preview == nil && m.saved == nil)
    #expect(m.notice.contains("模型") == named)
    #expect(m.choices.ids(.select) == ["i"])
  }

  static func own(_ model: String?, _ provider: String = "a") -> String {
    #"{"result":"private","modelCost":0,"audioUploadBytes":0,"#
      + (model.map { #""paidModel":true,"payer":"member","provider":"\#(provider)","model":"\#($0)"}"# } ?? #""paidModel":false}"#)
  }
  static func plan(_ model: String?, _ provider: String = "a") -> String {
    #"{"plan":"p","groups":[],"count":1,"service":"team","allowAudio":false,"remaining":3,"expectedCalls":1,"#
      + (model == nil ? #""model":"只存文字稿","# : "") + own(model, provider).dropFirst()
  }

  func ready(_ l: ServiceLink) async throws -> RemoteSubscriptionModel {
    let m = RemoteSubscriptionModel()
    try await m.verify(l)
    try await m.load(l)
    let box = try #require(m.inbox)
    m.choices.set(box.items[0], .select, true, episode: box.episode)
    try await m.plan(l, box: box)
    try await m.confirm(l)
    m.run(l) { try await m.start(l) }
    while m.busy { try await Task.sleep(for: .milliseconds(5)) }
    return m
  }

  /// The service compares only the name of the model, so the app has to notice the rest.
  @Test(arguments: [(nil, "a", "M-1", "a"), ("M-1", "a", nil, "a"), ("M-1", "a", "M-1", "b"), ("M-1", "a", "M-2", "a")]
    as [(String?, String, String?, String)])
  func otherTermsAreNeverStarted(before: String?, from: String, now: String?, at: String) async throws {
    let m = try await ready(link(planned: Self.plan(before, from), terms: Self.own(now, at), start: { Issue.record("不应开始"); return 200 }))
    #expect(m.result == nil && m.preview == nil && m.saved == nil)
    #expect(m.notice.contains("没有开始处理"))
    #expect(m.choices.ids(.select) == ["i"])
  }

  @Test(arguments: ["M-1", nil]) func sameTermsStart(model: String?) async throws {
    let m = try await ready(link(planned: Self.plan(model), terms: Self.own(model), start: { 200 }))
    #expect(m.result?.jobs.count == 1 && m.notice.isEmpty)
  }

  /// Nothing tells whether the service started the plan, so the app must not say that it didn't.
  @Test(arguments: [0, 500, 502]) func unansweredStartIsNotCalledARefusal(status: Int) async throws {
    let m = try await ready(link(start: { if status == 0 { throw URLError(.timedOut) }; return status }))
    #expect(m.outcome.contains("可能已开始处理") && m.result == nil && m.saved == nil)
    // A later failure in the background must not hide it.
    m.suspend(URLError(.notConnectedToInternet))
    #expect(m.outcome.contains("可能已开始处理") && m.inbox == nil)
    m.suspend(ServiceConnection.Failure(code: 401))
    #expect(m.outcome.isEmpty)
    let refused = try await ready(link(start: { 409 }))
    #expect(refused.outcome.isEmpty && !refused.notice.isEmpty)
  }

  @Test func lostListAfterAStartKeepsTheReceipt() async throws {
    let sent = Mutex(false)
    let m = try await ready(link(start: { sent.withLock { $0 = true }; return 200 }, reloadFails: { sent.withLock { $0 } }))
    #expect(m.result?.jobs.count == 1 && m.inbox != nil)
    #expect(m.outcome.contains("已开始处理") && m.outcome.contains("未能刷新"))
  }

  /// Losing the permission always clears the page. An outage only does when nothing is running.
  @Test(arguments: [(503, false, true), (503, true, false), (401, false, true), (401, true, true)])
  func backgroundCheckKeepsARunningRequest(status: Int, busy: Bool, cleared: Bool) async throws {
    let m = RemoteSubscriptionModel()
    let l = try link()
    try await m.verify(l)
    try await m.load(l)
    m.busy = busy
    await m.recheck(try link(status))
    #expect((m.inbox == nil) == cleared)
  }

  @Test func startNamesTheModelAndWhoIsPaid() throws {
    func note(_ calls: Int, _ rest: String) throws -> String {
      try JSONDecoder().decode(
        Box.Preview.self,
        from: Data(
          #"{"plan":"p","groups":[],"count":3,"service":"cloud","allowAudio":false,"remaining":9,"expectedCalls":\#(calls),\#(rest)}"#
            .utf8)).startNote
    }
    let own = try note(2, #""model":"M-1","paidModel":true,"payer":"member""#)
    #expect(own.contains("3 篇") && own.contains("2 次任务额度"))
    #expect(own.contains("M-1") && own.contains("费用由模型服务商向你收取"))
    let free = try note(2, #""model":"服务端本地整理","paidModel":false"#)
    #expect(free.contains("服务端本地整理") && free.contains("模型费用为零") && !free.contains("收取"))
    let articles = try note(0, #""model":"仅抓取正文""#)
    #expect(articles.contains("不调用模型") && !articles.contains("费用"))
  }

  @Test func changedModelIsNotAVersionConflict() {
    typealias Failure = ServiceConnection.Failure
    for reason in ["terms_changed", "episode_terms_changed"] {
      #expect(Failure(code: 409, reason: reason).localizedDescription.contains("模型"))
    }
    #expect(!Failure(code: 409, reason: "revision_conflict").modelChanged)
    #expect(!Failure(code: 400, reason: "terms_changed").modelChanged)
  }

  @Test func states() {
    for state in [
      "failed", "new", "unknown", "backlog", "processing", "ignored", "collected", "other",
    ] {
      let item = Box.Item(
        id: "i", source: "s", title: "", url: "", published: "", video: "v", state: state, job: "",
        document: "")
      var c = Box.Choices()
      c.set(item, .select, true, episode: false)
      #expect(c.actions.isEmpty)
      c.set(item, .select, true, episode: true)
      #expect(
        (c.ids(.select).count == 1) == ["new", "unknown", "backlog", "failed"].contains(state))
      c.set(item, .ignore, true, episode: true)
      #expect(c.ids(.select).isEmpty)
      c.set(item, .restore, true, episode: true)
      #expect((c.ids(.restore).count == 1) == (state == "ignored"))
    }
  }

  @Test func failedVideoWithJobUsesExistingTask() {
    let existing = Box.Item(id: "i", source: "s", title: "", url: "", published: "", video: "v",
                            state: "failed", job: "job", document: "")
    let fresh = Box.Item(id: "i", source: "s", title: "", url: "", published: "", video: "v",
                         state: "failed", job: "", document: "")
    let box = Box(sources: [], items: [existing], version: "v", service: "team", episode: true)
    var draft = Box.Choices()
    draft.set(fresh, .select, true, episode: true)
    draft.reconcile(box)
    #expect(draft.ids(.select).isEmpty)
    #expect(!box.selectable(existing))
    #expect(box.selectable(fresh))
  }

  @Test func revoked() async throws {
    let m = RemoteSubscriptionModel()
    try await m.load(link())
    m.detail = "private"
    m.run(try link(403)) { Issue.record("unexpected action") }
    while m.busy { await Task.yield() }
    #expect(m.inbox == nil)
    #expect(m.detail.isEmpty)
  }

  @Test func switchSession() async throws {
    let m = RemoteSubscriptionModel()
    let l = try link()
    try await m.load(l)
    let box = try #require(m.inbox)
    m.choices.set(box.items[0], .select, true, episode: false)
    try await m.plan(l, box: box)
    try await m.confirm(l)
    m.run(l) { try await m.load(l) }
    m.reset()
    await Task.yield()
    #expect(m.inbox == nil)
    #expect(m.preview == nil)
    #expect(m.saved == nil)
    #expect(m.choices.actions.isEmpty)
  }

  @Test func gate() throws {
    for (paired, role, flag, allowed) in [
      (false, "owner", true, true), (true, "owner", true, false), (false, "guest", true, false),
      (false, "member", false, false),
    ] {
      let info = ServiceConnection.Info(
        version: 1, workspace: "w", service: "cloud", member: "m", role: role, paired: paired,
        episode: false, subscriptionSources: flag, remaining: 0)
      #expect(info.canSubscribe == allowed)
    }
    let legacy =
      #"{"version":1,"workspace":"w","service":"team","member":"m","role":"member","paired":false,"episode":false,"remaining":0}"#
    let info = try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(legacy.utf8))
    #expect(!info.canSubscribe)
  }

  @Test func priorityAtScale() {
    let sources = (0..<101).map {
      Box.Source(
        id: String($0), name: "N", kind: "info", url: "", group: "g", error: "", revision: 1,
        checked: 0)
    }
    func item(_ id: String, _ source: String, _ state: String, video: String = "") -> Box.Item {
      Box.Item(
        id: id, source: source, title: id, url: "", published: "", video: video, state: state,
        job: "", document: "")
    }
    let history = (0..<23).map { item("h\($0)", "100", "collected") }
    let items =
      history + [
        item("video", "0", "new", video: "v"), item("a", "100", "new"), item("b", "99", "failed"),
      ]
    let box = Box(sources: sources, items: items, version: "v", service: "team", episode: false)
    let rows = box.sections(sources, visible: items, filtered: false)
    #expect(rows.count == 101)
    #expect(rows.prefix(2).map(\.id) == ["99", "100"])
    #expect(rows[1].ready.map(\.id) == ["a"])
    #expect(rows[1].other.count == 23)
    let collected = box.sections(sources, visible: history, filtered: true)
    #expect(collected.map(\.id) == ["100"])
    #expect(collected.first?.other.count == 23)
  }

  @Test func sourcesStandUnderTheirGroup() {
    let sources = [("1", "乙组"), ("2", ""), ("3", "甲组"), ("4", "乙组")].map { id, group in
      Box.Source(
        id: id, name: id, kind: "info", url: "", group: group, error: "", revision: 1, checked: 0)
    }
    let ready = Box.Item(
      id: "a", source: "3", title: "a", url: "", published: "", video: "", state: "new", job: "", document: "")
    let box = Box(sources: sources, items: [ready], version: "v", service: "cloud", episode: false)
    let shelves = Box.shelves(box.sections(sources, visible: [ready], filtered: false))
    // A group with something to choose comes first. Nothing is lost or listed twice.
    #expect(shelves.map(\.name) == ["甲组", "乙组", ""])
    #expect(shelves.map { $0.sections.map(\.id) } == [["3"], ["1", "4"], ["2"]])
  }

  @Test func partialRetryAndDraft() async throws {
    let m = RemoteSubscriptionModel()
    let l = try link(partial: true)
    try await m.load(l)
    let box = try #require(m.inbox)
    m.name = "未保存名称"
    m.batch = "未保存导入"
    m.choices.set(box.items[0], .select, true, episode: false)
    try await m.load(l, check: ["s"])
    #expect(m.choices.ids(.select) == ["i"])
    try await m.plan(l, box: box)
    try await m.confirm(l)
    try await m.start(l)
    #expect(m.result?.failed == ["i"])
    #expect(m.choices.actions.isEmpty)
    m.choices.set(box.items[0], .ignore, true, episode: false)
    m.retryFailed()
    #expect(m.choices.ids(.ignore) == ["i"])
    m.choices.set(box.items[0], .ignore, false, episode: false)
    m.retryFailed()
    #expect(m.choices.ids(.select) == ["i"])
    #expect(m.saved == nil)
    #expect(m.preview == nil)
    #expect(m.name == "未保存名称")
    #expect(m.batch == "未保存导入")
    try await m.plan(l, box: box)
    #expect(m.preview?.count == 1)
  }

  @Test func openCompletedJob() async throws {
    let job = try await link().api.job("job")
    #expect(job.summary == "摘要")
    #expect(job.transcript == "完整文稿")
  }

  @Test func temporaryOutage() async throws {
    let m = RemoteSubscriptionModel()
    let l = try link()
    try await m.load(l)
    m.name = "草稿"
    m.suspend(URLError(.timedOut))
    #expect(m.inbox == nil)
    try await m.verify(l)
    try await m.load(l)
    #expect(m.name == "草稿")
    m.suspend(ServiceConnection.Failure(code: 403))
    #expect(m.name.isEmpty)
  }
}
