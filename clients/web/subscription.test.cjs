// Install linkedom in an isolated test directory and expose its node_modules via NODE_PATH.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const { test } = require("node:test");
const { parseHTML } = require("linkedom");

const html = fs.readFileSync(path.join(__dirname, "index.html"), "utf8");
const code = fs.readFileSync(path.join(__dirname, "subscription.js"), "utf8");
const research = ["markdown.js", "reader-text.js", "exact-marks.js", "pairing.js", "access.js", "shelf.js", "lookback.js", "editor.js", "answers.js", "digests.js", "comfort.js", "pdf-text.js", "investment-analysis.js", "investment-reviews.js", "investment.js"].map(name => fs.readFileSync(path.join(__dirname, name), "utf8")).join(";\n");

const execution = actions => ({ location: "team", waitReason: "", actions: ["status", ...actions] });
const freeTerms = { result: "private", paidModel: false, modelCost: 0, audioUploadBytes: 0 };

const ANY_CREDENTIAL = Symbol("any credential");

function page(snapshot, respond, narrow = false, credential = () => "fixture-only", clock = Date, address = "http://127.0.0.1:18761", kept = undefined) {
  const intervals = [];
  const { window, document } = parseHTML(html);
  const $ = id => document.getElementById(id);
  const calls = [], copied = [];
  const select = Object.getPrototypeOf($("state"));
  Object.defineProperty(select, "value", {
    configurable: true,
    get() { return [...this.options].find(option => option.selected)?.getAttribute("value") ?? ""; },
    set(value) {
      for (const option of this.options) option.removeAttribute("selected");
      [...this.options].find(option => option.getAttribute("value") === value)?.setAttribute("selected", "");
    }
  });
  const dialog = $("dialog");
  Object.defineProperty(dialog, "open", { get: () => dialog.hasAttribute("open") });
  dialog.showModal = dialog.show = () => dialog.setAttribute("open", "");
  dialog.close = () => {
    dialog.removeAttribute("open");
    dialog.dispatchEvent(new window.Event("close"));
  };
  let focus;
  let confirm = () => false;
  window.confirm = message => confirm(message);
  window.HTMLElement.prototype.focus = function () { focus = this; };
  Object.defineProperty(document, "activeElement", { get: () => focus });
  window.HTMLElement.prototype.getBoundingClientRect = function () { return { top: 0, bottom: 0 }; };
  const timers = new Map();
  let timerId = 0;
  const blobs = new Set(), saved = [];
  let blobId = 0;
  class FormData {
    constructor(form) { this.form = form; }
    get(name) { return this.form.querySelector(`[name="${name}"]`).value; }
    has(name) { return this.form.querySelector(`[name="${name}"]`)?.checked === true; }
  }
  const fetch = async (url, options) => {
    assert.match(url, /^\/v1\/[a-z_]+$/);
    if (credential() !== ANY_CREDENTIAL) assert.equal(options.headers.Authorization, "Bearer " + credential());
    assert.equal(options.redirect, "error");
    assert.equal(options.credentials, "omit");
    const operation = url.split("/").at(-1);
    const body = JSON.parse(options.body);
    calls.push({ operation, body });
    if (body.next) assert.match(body.next, /^[A-Za-z0-9_-]{43}$/);
    let reply = await respond?.(operation, body, options) ??
      (operation === "capabilities" ? { subscriptionSources: true } :
        operation === "investment_today" ? { items: [], next: null } : snapshot);
    if (operation === "capabilities" && !reply.status) reply = {
      reading: true, episode: true, episodeTerms: freeTerms, ...reply
    };
    const status = reply.status ?? 200;
    return { ok: status === 200, status, json: async () => structuredClone(reply.status ? reply.body : reply) };
  };
  vm.runInNewContext(research + ";\n" + code, {
    ...(kept ? { sessionStorage: kept.session, localStorage: kept.local, history: kept.history } : {}), window, navigator: { clipboard: { writeText: async text => { copied.push(text); } } }, Date:clock, crypto: require("node:crypto").webcrypto, setInterval: (callback, every) => intervals.push({ callback, every }), location: new URL(address), btoa, setTimeout: callback => { timers.set(++timerId, callback); return timerId; },
    clearTimeout: id => timers.delete(id), document, fetch, TextEncoder, TextDecoder, AbortSignal, AbortController, FormData, Event: window.Event,
    matchMedia: () => ({ matches: narrow }), atob, Blob,
    URL: Object.assign(function (value) { return new URL(value); }, {
      createObjectURL: blob => { saved.push(blob); const url = `blob:test/${++blobId}`; blobs.add(url); return url; },
      revokeObjectURL: url => blobs.delete(url)
    })
  });
  const settle = async () => { for (let i = 0; i < 3; i++) await new Promise(setImmediate); };
  const fire = async (el, type) => {
    assert.ok(el, `missing element for ${type}`);
    el.dispatchEvent(new window.Event(type, { bubbles: true, cancelable: true }));
    await settle();
  };
  return {
    $, window, document, calls, copied, blobs, saved, fire, settle,
    confirmWith: callback => { confirm = callback; },
    flushTimers: async () => {
      for (const [id, callback] of [...timers]) if (timers.delete(id)) callback();
      await settle();
    },
    tick: async every => {
      for (const timer of intervals) if (timer.every === every) timer.callback();
      await settle();
    },
    focus: () => focus,
    // Signing in opens 今天. Most tests are about the workbench, so they go on to 待处理.
    connect: async ({ stay = false } = {}) => {
      $("token").value = credential();
      await fire($("connect"), "submit");
      if (!stay && !$("workspace").hidden) await fire($("workbench-navigation").querySelector('[data-value="inbox"]'), "click");
    },
    click: (action, value) => fire([...document.querySelectorAll(`[data-action="${action}"]`)]
      .find(el => !el.disabled && !el.hidden && (value === undefined || el.dataset.value === value)), "click"),
    change: (id, value) => { $(id).value = value; return fire($(id), "change"); }
  };
}

function fixture() {
  // Source names can be read from the caller's isolated sample copy.
  const sample = process.env.SPARK_WEB_SAMPLE;
  const names = sample ? fs.readdirSync(path.join(sample, "信息"), { withFileTypes: true })
    .filter(entry => entry.isDirectory()).map(entry => entry.name) : ["样例来源"];
  const sources = Array.from({ length: 101 }, (_, i) => ({
    id: `s${i}`, name: `${names[i % names.length]} ${i}`, kind: "info", group: i % 2 ? "乙组" : "甲组",
    url: "https://fixture.invalid/feed", revision: 1, checked: 1760000000, error: i === 1 ? "检查失败" : ""
  }));
  const item = (id, source, state, extra = {}) => ({
    id, source, state, title: `样例 ${id}`, video: "", document: "", job: "", url: "", published: "", ...extra
  });
  return {
    sources, version: "v1", service: "team", episode: false,
    items: [
      ...Array.from({ length: 23 }, (_, i) => item(`done${i}`, i ? "s0" : "s100", "collected", { job: `job${i}` })),
      item("news", "s100", "new"), item("backlog", "s99", "backlog"),
      item("video", "s3", "new", { video: "abcdefghijk" }), item("ignored", "s0", "ignored")
    ]
  };
}

test("成果里不显示编号，退订来源后文章仍有标题", async () => {
  const snapshot = fixture();
  const app = page(snapshot, (op, body) => {
    if (op === "subscription_plan") return { plan: "p", count: 1, groups: [{ source: "s99", count: 1 }], allowAudio: false, model: "仅抓取正文", service: "team", remaining: 0 };
    if (op === "subscription_confirm") return { plan: "p" };
    if (op === "subscription_start") {
      Object.assign(snapshot.items.find(item => item.id === "backlog"), { state: "collected", document: "doc-id-1" });
      return { jobs: [], documents: ["doc-id-1"], failed: [] };
    }
    if (op === "subscription_check") {
      snapshot.version = "v2";
      snapshot.items = snapshot.items.filter(item => item.source !== "s99");
      return snapshot;
    }
  });
  await app.connect();
  const box = app.$("main-list").querySelector('[data-select="backlog"]');
  box.checked = true;
  await app.fire(box, "change");
  await app.click("preview");
  await app.click("start");
  await app.click("view", "inbox");
  await app.click("check");
  await app.click("view", "results");
  const text = app.$("main-list").textContent;
  assert.match(text, /样例 backlog\s*已收录/);
  assert.ok(!text.includes("doc-id-1"));
});

test("101 个来源、待选优先、跨组草稿、确认一次就开始、部分失败可重试", async () => {
  const snapshot = fixture();
  let planned = [];
  const app = page(snapshot, (op, body) => {
    if (op === "subscription_plan") {
      planned = body.selected;
      return { plan: "preview", count: planned.length, groups: planned.map(id => ({
        source: snapshot.items.find(item => item.id === id).source, count: 1
      })), allowAudio: false, model: "仅抓取正文", service: "team", remaining: 7 };
    }
    if (op === "subscription_confirm") return { plan: "preview" };
    if (op === "subscription_start") {
      snapshot.items.find(item => item.id === "news").state = "failed";
      Object.assign(snapshot.items.find(item => item.id === "backlog"), { state: "collected", document: "doc" });
      return { jobs: [], documents: ["doc"], failed: ["news"] };
    }
    if (op === "status") return { id: "job0", state: "done", summary: "节目小结" };
    if (op === "reader") return { status: 404, body: { error: "unknown_operation" } };
    if (op === "read") return { title: "私人文档", body: "<script>escape</script>" };
  });
  await app.connect();
  assert.equal(app.$("token").value, "");
  assert.equal(app.$("main-list").querySelector(".bucket").dataset.source, "s100");
  const history = app.$("main-list").querySelector('[data-history="s100"]');
  assert.equal(history.hasAttribute("open"), false);
  assert.match(history.textContent, /已收录 1 条/);
  assert.equal(history.querySelector("[data-select]"), null);
  assert.equal(app.$("main-list").querySelector('[data-action="detail"]').dataset.value, "news");
  assert.equal(app.document.querySelectorAll("[data-select]").length, 2);
  await app.click("job", "job0");
  assert.match(app.$("dialog").textContent, /节目小结/);
  await app.click("close");
  await app.change("group", "group:甲组");
  await app.click("select-visible");
  await app.change("group", "group:乙组");
  assert.match(app.$("selection").textContent, /筛选外 1/);
  await app.click("select-visible");
  await app.click("preview");
  assert.deepEqual(planned, ["news", "backlog"]);
  assert.equal(app.calls.some(call => ["subscription_confirm", "subscription_start"].includes(call.operation)), false);
  await app.click("close");
  assert.match(app.$("selection").textContent, /已选 2[\s\S]*收录选中的 2 条/);
  await app.click("preview");
  assert.match(app.$("dialog").textContent, /开始收录 2 条/);
  await app.click("start");
  assert.deepEqual(app.calls.find(call => call.operation === "subscription_start").body, { plan: "preview" });
  assert.match(app.$("feedback").textContent, /1 条收录失败/);
  await app.click("document", "doc");
  assert.equal(app.$("dialog").querySelector("script"), null);
  assert.equal(app.$("dialog").querySelector("pre").textContent, "<script>escape</script>");
  await app.click("close");
  await app.click("failed-items");
  assert.match(app.$("selection").textContent, /已选 1/);
  assert.equal(app.$("state").value, "failed");
  await app.click("preview");
  assert.deepEqual(planned, ["news"]);
  assert.equal(app.calls.filter(call => call.operation === "subscription_start").length, 1);
});

test("四主题、窄窗返回、部分检查失败与权限撤销", async () => {
  const snapshot = fixture();
  const app = page(snapshot, operation => operation === "subscription_check" ?
    { status: 403, body: { error: "access_denied" } } : undefined, true);
  await app.connect();
  for (const theme of ["cloud", "pine", "ocean", "forest"]) {
    await app.change("theme", theme);
    assert.equal(app.document.documentElement.dataset.theme, theme);
  }
  await app.click("detail", "news");
  assert.match(app.$("dialog").textContent, /样例 news/);
  await app.click("close");
  assert.equal(app.focus().dataset.value, "news");
  await app.click("retry-check");
  assert.deepEqual(app.calls.at(-1).body, { ids: ["s1"] });
  assert.equal(app.$("workspace").hidden, true);
  assert.equal(app.$("main-list").textContent, "");
  assert.match(app.$("feedback").textContent, /已撤销/);
});

test("检查未完成的来源转入后台时提示刷新", async () => {
  const snapshot = fixture();
  let checking = ["s1"];
  const app = page(snapshot, operation => operation === "subscription_check" ? { ...snapshot, checking } : undefined);
  await app.connect();
  await app.click("check");
  assert.match(app.$("feedback").textContent, /1 个来源仍在后台检查/);
  checking = [];
  await app.click("check");
  assert.match(app.$("feedback").textContent, /检查完成/);
});

test("批量导入跳过正文抓不到的来源，常被拦截的来源有提示", async () => {
  const snapshot = fixture();
  snapshot.sources[0].limited = true;
  const app = page(snapshot, (operation, body) => {
    if (operation !== "subscription_save") return;
    return body.url.includes("skyfall.dev") ? { status: 409, body: { error: "source_unreadable" } } : { id: "new", revision: 1 };
  });
  await app.connect();
  await app.click("view", "sources");
  assert.equal(app.$("main-list").textContent.split("文章常被网站拦截").length, 2);
  await app.click("import");
  app.$("source-import-form").querySelector('[name="urls"]').value = "https://skyfall.dev/rss.xml\nhttps://example.org/rss";
  await app.fire(app.$("source-import-form"), "submit");
  assert.equal(app.calls.filter(call => call.operation === "subscription_save").length, 2);
  assert.match(app.$("feedback").textContent, /已导入 1 个来源。skyfall\.dev 的内容抓不到/);
});

test("服务认得会议时，新增和编辑来源可以选会议", async () => {
  const snapshot = fixture();
  Object.assign(snapshot.sources[0], { kind: "podcast", meeting: false });
  const open = knows => page(snapshot, (operation, body) => operation === "capabilities" ? { subscriptionSources: true, subscriptionMeetings: knows } :
    operation === "subscription_save" ? { ...snapshot.sources[0], ...body, revision: 2 } : undefined);
  const older = open(undefined), app = open(true);
  for (const one of [older, app]) {
    await one.connect();
    await one.click("view", "sources");
    await one.click("add");
  }
  assert.equal(older.$("source-form").querySelector('option[value="meeting"]'), null);
  const form = app.$("source-form");
  assert.ok(form.querySelector('option[value="meeting"]'));
  form.querySelector('[name="name"]').value = "合成峰会";
  form.querySelector('[name="kind"]').value = "meeting";
  form.querySelector('[name="url"]').value = "https://meeting.example/videos";
  await app.fire(form, "submit");
  await app.click("source-more", "s0");
  await app.click("edit", "s0");
  app.$("source-form").querySelector('[name="meeting"]').checked = true;
  await app.fire(app.$("source-form"), "submit");
  const [added, changed] = app.calls.filter(call => call.operation === "subscription_save").map(call => call.body);
  assert.deepEqual(added, { name: "合成峰会", group: "", kind: "podcast", meeting: true, url: "https://meeting.example/videos" });
  assert.equal(changed.meeting, true);
  assert.ok(!("url" in changed));
});

test("来源多时按分组收起，手工展开后刷新仍保持，搜索时全部展开", async () => {
  const snapshot = fixture();
  snapshot.sources[0].interval = 1440;
  const app = page(snapshot);
  await app.connect();
  const sections = () => Array.from(app.$("main-list").querySelectorAll(".group-section"));
  const heading = section => section.querySelector("summary").textContent;
  await app.click("view", "sources");
  assert.deepEqual(sections().map(heading), ["甲组51 个来源 · 1 个自动更新", "乙组50 个来源"]);
  assert.ok(sections().every(section => !section.hasAttribute("open")));
  assert.equal(app.$("main-list").querySelectorAll(".source-row").length, 101);

  const first = sections()[0];
  first.open = true;
  await app.fire(first, "toggle");
  await app.click("reload");
  assert.deepEqual(sections().map(section => section.hasAttribute("open")), [true, false]);

  app.$("search").value = "样例";
  await app.fire(app.$("search"), "input");
  assert.ok(sections().every(section => section.hasAttribute("open")));
  app.$("search").value = "";
  await app.fire(app.$("search"), "input");
  assert.deepEqual(sections().map(section => section.hasAttribute("open")), [true, false]);

  app.$("group").value = "group:乙组";
  await app.fire(app.$("group"), "change");
  assert.equal(sections().length, 0);
  assert.equal(app.$("main-list").querySelectorAll(".source-row").length, 50);
});

test("待处理按分组分段，有待选内容的分组在前", async () => {
  const app = page(fixture());
  await app.connect();
  const sections = Array.from(app.$("main-list").querySelectorAll(".group-section"));
  assert.ok(sections.length === 2 && sections.every(section => section.hasAttribute("open")));
  assert.match(sections[0].querySelector("summary").textContent, /个来源 · 新增 1 · 待选 1$/);
});

test("来源编辑携带版本，选择与忽略互斥，陈旧计划保留仍有效的草稿", async () => {
  const snapshot = fixture();
  const app = page(snapshot, (operation, body) => {
    if (operation === "subscription_save") {
      Object.assign(snapshot.sources.find(source => source.id === body.id), body, { revision: 2 });
      return snapshot.sources.find(source => source.id === body.id);
    }
    if (operation === "subscription_plan") return { status: 409, body: { error: "inbox_changed" } };
  });
  await app.connect();
  await app.click("view", "sources");
  await app.click("source-more", "s1");
  await app.click("edit", "s1");
  app.$("source-form").querySelector('[name="name"]').value = "新名称";
  await app.fire(app.$("source-form"), "submit");
  const save = app.calls.find(call => call.operation === "subscription_save");
  assert.deepEqual(save.body, { id: "s1", revision: 1, name: "新名称", group: "乙组" });
  await app.click("view", "inbox");
  await app.click("select-visible");
  await app.click("ignore", "news");
  await app.click("restore", "ignored");
  await app.click("preview");
  assert.deepEqual(app.calls.find(call => call.operation === "subscription_plan").body,
    { version: "v1", selected: ["backlog"], ignore: ["news"], restore: ["ignored"], allowAudio: false, podcasts: true });
  assert.match(app.$("selection").textContent, /已选 1[\s\S]*待忽略 1[\s\S]*待恢复 1/);
  assert.match(app.$("feedback").textContent, /重新读取清单/);
});

test("无权限不读取清单，闲置撤权后可重新连接", async () => {
  let permitted = false;
  const app = page(fixture(), op => op === "capabilities" ? {subscriptionSources: permitted} : undefined);
  await app.connect();
  assert.equal(app.calls.length, 1);
  assert.equal(app.$("token").disabled, false);
  permitted = true;
  await app.connect();
  assert.equal(app.$("workspace").hidden, false);
  permitted = false;
  await app.fire(app.document, "visibilitychange");
  assert.equal(app.$("workspace").hidden, true);
  assert.equal(app.$("main-list").textContent, "");
  assert.equal(app.$("token").disabled, false);
});

test("重连可回到最近任务，筛选、刷新阶段并查看服务端成果", async () => {
  const snapshot = fixture();
  const job = { id: "job0", state: "running", stage: "collect", video: "abcdefghijk" };
  const app = page(snapshot, op => {
    if (op === "jobs") return { items: [job, { id: "other", state: "failed", stage: "summarize" }] };
    if (op === "status") return { ...job, summary: "<script>小结</script>", transcript: "整理稿样例" };
  });
  await app.connect();
  await app.click("view", "jobs");
  assert.deepEqual(app.calls.at(-1), { operation: "jobs", body: {} });
  assert.match(app.$("main-list").textContent, /样例 done0[\s\S]*处理中 · 采集/);
  await app.change("job-state", "failed");
  assert.doesNotMatch(app.$("main-list").textContent, /job0/);
  assert.match(app.$("main-list").textContent, /other/);
  job.state = "done";
  job.stage = "summarize";
  await app.click("reload-jobs");
  assert.equal(app.$("job-state").value, "failed");
  await app.change("job-state", "done");
  await app.click("job", "job0");
  assert.deepEqual(app.calls.at(-1), { operation: "status", body: { id: "job0" } });
  assert.equal(app.$("dialog").querySelector("script"), null);
  assert.match(app.$("dialog").textContent, /已完成 · 整理[\s\S]*<script>小结<\/script>[\s\S]*整理稿样例/);
  await app.click("close");
  assert.equal(app.focus().dataset.value, "job0");
  await app.fire(app.$("disconnect"), "click");
  assert.equal(app.$("main-list").textContent, "");
  assert.equal(app.$("dialog").textContent, "");
  assert.equal(app.$("job-state").value, "");
  await app.connect();
  await app.click("view", "jobs");
  assert.match(app.$("main-list").textContent, /已完成 · 整理/);
});

test("能力开关、排队暂停恢复、采集步后暂停及两种暂停状态取消", async () => {
  let jobPause = false;
  const job = { id: "job0", state: "queued", stage: "collect" };
  const app = page(fixture(), op => {
    if (op === "capabilities") return { subscriptionSources: true, episode: true, taskExecution: true, jobPause };
    if (op === "jobs") return { items: [job] };
    if (op === "subscription_inbox") return;
    if (op === "pause") job.state = job.state === "running" ? "pausing" : "paused";
    if (op === "resume") job.state = "queued";
    if (op === "cancel") job.state = job.state === "pausing" ? "cancelling" : "cancelled";
    const actions = { queued: ["pause", "cancel"], running: job.stage === "collect" ? ["pause", "cancel"] : ["cancel"],
      paused: ["resume", "cancel"], pausing: ["cancel"] };
    return { ...job, execution: execution(actions[job.state] ?? []) };
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("job", "job0");
  const action = name => app.$("dialog").querySelector(`[data-action="${name}"]`);
  assert.equal(action("pause"), null);
  jobPause = true;
  await app.fire(app.document, "visibilitychange");
  await app.click("job", "job0");
  await app.click("pause");
  assert.deepEqual(app.calls.at(-1), { operation: "pause", body: { id: "job0" } });
  assert.match(app.$("main-list").textContent, /已暂停/);
  await app.click("resume");
  assert.deepEqual(app.calls.at(-1), { operation: "resume", body: { id: "job0" } });
  assert.match(app.$("main-list").textContent, /排队中/);
  job.state = "running";
  await app.click("job", "job0");
  await app.click("pause");
  assert.match(app.$("dialog").textContent, /正在暂停[\s\S]*当前采集步骤结束后暂停/);
  assert.equal(action("resume"), null);
  await app.click("cancel");
  assert.match(app.$("dialog").textContent, /确认取消任务/);
  await app.click("confirm-cancel");
  assert.match(app.$("dialog").textContent, /正在取消/);
  job.state = "paused";
  job.stage = "summarize";
  await app.click("job", "job0");
  await app.click("cancel");
  assert.match(app.$("dialog").textContent, /确认取消任务/);
  await app.click("confirm-cancel");
  assert.match(app.$("dialog").textContent, /已取消/);
  job.state = "running";
  await app.click("job", "job0");
  assert.match(app.$("dialog").textContent, /处理中 · 整理/);
  assert.equal(action("pause"), null);
});

test("失败原因安全显示，重试须确认额度，快速连点只发一次", async () => {
  const job = { id: "job0", state: "failed", stage: "summarize", error: "<script>处理失败</script>" };
  let remaining = 0;
  let finish;
  const app = page(fixture(), op => {
    if (op === "capabilities") return { subscriptionSources: true, episode: true, taskExecution: true, remaining };
    if (op === "jobs") return { items: [job] };
    if (op === "retry") return new Promise(resolve => {
      finish = () => { job.state = "queued"; delete job.error; resolve({ ...job, execution: execution([]) }); };
    });
    if (op === "status") return { ...job, execution: execution(job.state === "failed" ? ["retry"] : []) };
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("job", "job0");
  assert.match(app.$("dialog").textContent, /失败原因 · <script>处理失败<\/script>/);
  assert.equal(app.$("dialog").querySelector("script"), null);
  await app.click("prepare-retry");
  assert.equal(app.$("dialog").querySelector('[data-action="retry"]').disabled, true);
  await app.click("job", "job0");
  remaining = 3;
  await app.click("prepare-retry");
  assert.match(app.$("dialog").textContent, /当前剩余额度 3 次/);
  assert.equal(app.calls.some(call => call.operation === "retry"), false);
  const confirm = app.$("dialog").querySelector('[data-action="retry"]');
  await Promise.all([app.fire(confirm, "click"), app.fire(confirm, "click")]);
  assert.deepEqual(app.calls.filter(call => call.operation === "retry"), [{ operation: "retry", body: { id: "job0" } }]);
  finish();
  await new Promise(setImmediate);
  assert.match(app.$("dialog").textContent, /排队中/);
});

test("字幕语言不对时可以重新取，先说明后果和费用", async () => {
  const job = { id: "job0", state: "done", stage: "summarize", canRecollect: true };
  const app = page(fixture(), op => {
    if (op === "capabilities") return { subscriptionSources: true, episode: true, taskExecution: true, remaining: 3,
      episodeTerms: paidTerms };
    if (op === "jobs") return { items: [job] };
    if (op === "recollect") Object.assign(job, { state: "queued", stage: "collect", canRecollect: false });
    if (op === "status" || op === "recollect") return { ...job, execution: execution([]) };
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("job", "job0");
  await app.click("prepare-recollect");
  assert.match(app.$("dialog").textContent, /替换现在的整理稿和小结[^]*没有取到时，旧稿会恢复[^]*由 some\/model 翻译和写小结[^]*重新取字幕会消耗 1 次额度/);
  assert.equal(app.calls.some(call => call.operation === "recollect"), false);
  await app.click("recollect");
  assert.deepEqual(app.calls.filter(call => call.operation === "recollect"), [{ operation: "recollect", body: { id: "job0", model: "some/model" } }]);
  assert.match(app.$("dialog").textContent, /排队中/);
  assert.equal(app.$("dialog").querySelector('[data-action="prepare-recollect"]'), null);
});

test("从阅读页重新取字幕，没有取到时说明旧稿已恢复", async () => {
  const job = { id: "job0", state: "done", stage: "summarize", summary: "旧小结", canRecollect: true };
  const app = page(fixture(), op => {
    if (op === "capabilities") return { ...stage15Caps("team"), remaining: 3 };
    if (op === "jobs") return { items: [job] };
    if (op === "status") return { ...job, execution: { ...execution(["reader"]), waitReason: "youtube_limited" } };
    if (op === "reader") return readingItem("job", "job0", { video: stage15Video, body: "旧稿" });
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("job", "job0");
  assert.match(app.$("dialog").textContent, /没有取到新字幕，已恢复原来的整理稿/);
  await app.click("job-reader", "job0");
  await app.click("reader-recollect");
  await app.settle();
  assert.match(app.$("dialog").textContent, /重新取字幕会消耗 1 次额度/);
  assert.match(app.$("dialog").textContent, /现在没有选模型，取到新字幕后只有文字稿，旧的小结和译文会去掉/);
});

test("暂停时进入整理阶段，冲突后刷新状态且不再次提交", async () => {
  const job = { id: "job0", state: "running", stage: "collect" };
  const app = page(fixture(), op => {
    if (op === "capabilities") return { subscriptionSources: true, episode: true, taskExecution: true, jobPause: true };
    if (op === "jobs") return { items: [job] };
    if (op === "pause") {
      job.stage = "summarize";
      return { status: 409, body: { error: "not_pausable" } };
    }
    if (op === "status") return { ...job, execution: execution(job.stage === "collect" ? ["pause", "cancel"] : ["cancel"]) };
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("job", "job0");
  await app.click("pause");
  assert.deepEqual(app.calls.slice(-2).map(call => call.operation), ["pause", "status"]);
  assert.match(app.$("dialog").textContent, /处理中 · 整理[\s\S]*已刷新任务状态/);
  assert.equal(app.$("dialog").querySelector('[data-action="pause"]'), null);
});

test("有原任务的失败视频退出选择并重试原任务，仍可忽略和恢复", async () => {
  const snapshot = fixture();
  snapshot.episode = true;
  const video = snapshot.items.find(item => item.id === "video");
  const news = snapshot.items.find(item => item.id === "news");
  news.state = "failed";
  const job = { id: "existing", video: video.video, state: "failed", stage: "collect", error: "字幕未取得" };
  const app = page(snapshot, (op, body) => {
    if (op === "capabilities") return { subscriptionSources: true, episode: true, taskExecution: true, remaining: 2 };
    if (op === "status") return { ...job, execution: execution(job.state === "failed" ? ["retry"] : []) };
    if (op === "retry") return { ...job, state: "queued", error: "", execution: execution([]) };
    if (op === "subscription_plan") return {
      plan: "preview", service: "team", count: body.selected.length, groups: [], allowAudio: false, remaining: 2
    };
  });
  await app.connect();
  const selectVideo = () => app.$("main-list").querySelector('[data-select="video"]');
  selectVideo().checked = true;
  await app.fire(selectVideo(), "change");
  assert.match(app.$("selection").textContent, /已选 1/);
  Object.assign(video, { state: "failed", job: job.id });
  await app.click("reload");
  assert.match(app.$("selection").textContent, /已选 0/);
  assert.equal(selectVideo(), null);

  await app.change("state", "failed");
  await app.click("select-visible");
  assert.match(app.$("selection").textContent, /已选 1/);
  await app.click("preview");
  assert.deepEqual(app.calls.at(-1).body.selected, ["news"]);
  await app.click("close");

  const original = app.$("main-list").querySelector('[data-action="job"][data-value="existing"]');
  assert.equal(original.textContent, "查看原任务");
  await app.fire(original, "click");
  assert.match(app.$("dialog").textContent, /字幕未取得/);
  await app.click("prepare-retry");
  await app.click("retry");
  assert.deepEqual(app.calls.at(-1), { operation: "retry", body: { id: "existing" } });
  await app.click("close");
  await app.click("ignore", "video");
  video.state = "ignored";
  await app.click("preview");
  assert.deepEqual(app.calls.at(-1).body.ignore, ["video"]);
  await app.click("close");
  await app.click("reload");
  await app.change("state", "ignored");
  await app.click("restore", "video");
  await app.click("preview");
  assert.deepEqual(app.calls.at(-1).body.restore, ["video"]);
  assert.deepEqual(app.calls.at(-1).body.selected, ["news"]);
  assert.equal(app.calls.some(call => call.operation === "subscription_start"), false);
});

for (const [error, stage, message] of [
  ["captions_pending", "collect", /字幕可能还在生成/],
  ["captions_incomplete", "collect", /字幕或转写未覆盖完整节目，未作为完整稿保存。请重试采集/],
  ["youtube_access", "collect", /需要登录验证。未改用音轨/],
  ["youtube_limited", "collect", /YouTube 暂时限流，请稍后重试/],
  ["unavailable", "collect", /连接超时或服务不可用/],
  ["no_captions", "collect", /未取得字幕，请检查来源和转写授权/],
  ["model_unavailable", "summarize", /文稿已保留。请检查服务端小结模型后重试/]
]) {
  test(`节目故障 ${error} 刷新后待处理，重试原任务且完成后可重开`, async () => {
    const snapshot = fixture();
    const video = snapshot.items.find(item => item.id === "video");
    snapshot.items = [video];
    snapshot.sources = snapshot.sources.filter(source => source.id === video.source);
    snapshot.episode = true;
    const job = { id: "original", video: video.video, state: "failed", stage, error, allowAudio: false };
    if (stage === "summarize") job.transcript = "保留的离线字幕";
    Object.assign(video, { state: "failed", job: job.id });

    const respond = op => {
      if (op === "capabilities") return { subscriptionSources: true, episode: true, taskExecution: true, remaining: 2 };
      if (op === "jobs") return { items: [job] };
      if (op === "status") return { ...job, execution: execution(job.state === "failed" ? ["retry"] : []) };
      if (op === "retry") {
        job.state = "queued";
        delete job.error;
        video.state = "processing";
        return { ...job, execution: execution([]) };
      }
      if (op === "subscription_check") {
        snapshot.version = "refreshed";
        return snapshot;
      }
    };
    const app = page(snapshot, respond);
    await app.connect();
    await app.change("state", "attention");
    await app.click("check");
    assert.ok(app.calls.some(call => call.operation === "subscription_check"));
    assert.match(app.$("main-list").textContent, /样例 video[\s\S]*失败[\s\S]*查看原任务/);
    assert.equal(app.$("main-list").querySelector('[data-select="video"]'), null);
    assert.match(app.$("selection").textContent, /已选 0/);
    await app.click("job", job.id);
    assert.match(app.$("dialog").textContent, message);
    const stageLabel = stage === "collect" ? "采集" : "整理";
    assert.match(app.$("dialog").textContent, new RegExp(`失败 · ${stageLabel}`));
    await app.click("job", job.id);
    assert.match(app.$("dialog").textContent, message);
    if (stage === "summarize") assert.match(app.$("dialog").textContent, /保留的离线字幕/);
    await app.click("prepare-retry");
    assert.equal(app.$("dialog").querySelector("#allow-audio"), null);
    const mutations = () => app.calls.filter(call =>
      ["retry", "submit", "subscription_plan", "subscription_confirm", "subscription_start"].includes(call.operation));
    assert.deepEqual(mutations(), []);
    await app.click("retry");
    assert.deepEqual(mutations(), [{ operation: "retry", body: { id: "original" } }]);
    assert.match(app.$("dialog").textContent, new RegExp(`排队中 · ${stageLabel}`));
    assert.doesNotMatch(app.$("dialog").textContent, /失败原因/);

    Object.assign(job, { state: "done", stage: "summarize", transcript: "保留的离线字幕", summary: "离线小结" });
    video.state = "collected";
    const reopened = page(snapshot, respond);
    await reopened.connect();
    await reopened.click("view", "results");
    await reopened.click("job", job.id);
    assert.deepEqual(reopened.calls.at(-1), { operation: "status", body: { id: "original" } });
    assert.match(reopened.$("dialog").textContent, /已完成 · 整理[\s\S]*离线小结[\s\S]*保留的离线字幕/);
  });
}

test("切换任务筛选清空选择，批量暂停、恢复和取消仅提交当次所选版本", async () => {
  let items = [
    { id: "job0", state: "queued", revision: 3, execution: execution(["pause", "cancel"]) },
    { id: "job1", state: "running", stage: "collect", revision: 7, execution: execution(["pause", "cancel"]) },
    { id: "job2", state: "running", stage: "summarize", revision: 2 }
  ];
  const app = page(fixture(), (op, body) => {
    if (op === "capabilities") return { subscriptionSources: true, taskExecution: true, jobPause: true, jobBatch: true };
    if (op === "jobs") return { items };
    if (op === "job_batch") {
      const state = { pause: "paused", resume: "queued", cancel: "cancelled" }[body.action];
      const chosen = new Map(body.items.map(item => [item.id, item.revision]));
      items = items.map(job => {
        if (!chosen.has(job.id)) return job;
        assert.equal(job.revision, chosen.get(job.id));
        return { ...job, state, revision: job.revision + 1,
          execution: execution(state === "paused" ? ["resume", "cancel"] : state === "queued" ? ["pause", "cancel"] : []) };
      });
      return { items };
    }
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.change("job-state", "queued");
  await app.click("select-jobs");
  await app.change("job-state", "running");
  assert.match(app.$("main-list").textContent, /已选 0 条/);
  assert.equal(app.$("main-list").querySelector('[data-action="prepare-batch"]'), null);
  const checkbox = app.$("main-list").querySelector('[data-job-select="job1"]');
  checkbox.checked = true;
  await app.fire(checkbox, "change");
  await app.click("prepare-batch", "pause");
  assert.deepEqual(app.calls.at(-1), { operation: "job_batch",
    body: { action: "pause", items: [{ id: "job1", revision: 7 }] } });
  assert.match(app.$("main-list").textContent, /已选 0 条/);
  await app.change("job-state", "paused");
  await app.click("select-jobs");
  await app.click("prepare-batch", "resume");
  assert.equal(app.calls.at(-1).body.action, "resume");
  await app.change("job-state", "queued");
  await app.click("select-jobs");
  await app.click("prepare-batch", "cancel");
  assert.equal(app.calls.at(-1).body.action, "resume");
  assert.match(app.$("dialog").textContent, /确认批量取消/);
  await app.click("confirm-batch");
  assert.deepEqual(app.calls.at(-1).body, { action: "cancel",
    items: [{ id: "job0", revision: 3 }, { id: "job1", revision: 9 }] });
});

test("批量取消确认前刷新了任务版本时，整批旧确认作废", async () => {
  let items = [
    { id: "job0", state: "queued", revision: 3, execution: execution(["cancel"]) },
    { id: "job1", state: "queued", revision: 7, execution: execution(["cancel"]) }
  ];
  const app = page(fixture(), op => {
    if (op === "capabilities") return { subscriptionSources: true, taskExecution: true, jobPause: true, jobBatch: true };
    if (op === "jobs") return { items };
    if (op === "job_batch") return { items };
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("select-jobs");
  await app.click("prepare-batch", "cancel");
  items = [{ ...items[0], revision: 4 }, items[1]];
  await app.click("reload-jobs");
  await app.click("confirm-batch");
  assert.equal(app.calls.filter(call => call.operation === "job_batch").length, 0);
  assert.equal(app.$("dialog").open, false);
  assert.match(app.$("feedback").textContent, /请重新选择/);
  await app.click("select-jobs");
  await app.click("prepare-batch", "cancel");
  await app.click("confirm-batch");
  assert.deepEqual(app.calls.filter(call => call.operation === "job_batch"), [{
    operation: "job_batch",
    body: { action: "cancel", items: [{ id: "job0", revision: 4 }, { id: "job1", revision: 7 }] }
  }]);
});

test("批量重试显示额度与 100 条边界，409 只刷新任务并清除旧选择", async () => {
  let remaining = 99;
  let items = Array.from({ length: 100 }, (_, i) => ({ id: `job${i}`, state: "failed", revision: i, execution: execution(["retry"]) }));
  const app = page(fixture(), (op, body) => {
    if (op === "capabilities") return { subscriptionSources: true, taskExecution: true, jobPause: true, jobBatch: true, remaining };
    if (op === "jobs") return { items };
    if (op === "job_batch") {
      assert.equal(body.action, "retry");
      assert.equal(body.items.length, 100);
      items = items.map(job => ({ ...job, revision: job.revision + 1, state: "queued", execution: execution([]) }));
      return { status: 409, body: { error: "conflict" } };
    }
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("select-jobs");
  await app.click("prepare-batch", "retry");
  assert.match(app.$("dialog").textContent, /剩余额度 99 次，本批重试需要 100 次/);
  assert.ok(app.$("dialog").querySelector('[data-action="confirm-batch"]').disabled);
  await app.click("close");
  remaining = 100;
  await app.click("prepare-batch", "retry");
  await app.click("confirm-batch");
  assert.deepEqual(app.calls.slice(-2).map(call => call.operation), ["job_batch", "jobs"]);
  assert.equal(app.calls.filter(call => call.operation === "job_batch").length, 1);
  assert.match(app.$("feedback").textContent, /已刷新任务/);
  assert.match(app.$("main-list").textContent, /已选 0 条[\s\S]*排队中/);
});

test("没写成小结的任务可以和失败任务一起批量重试，并加起来说最多发多少次", async () => {
  const items = [
    { id: "a", state: "done", revision: 1, canSummarize: true, mostCalls: 30, execution: execution(["status"]) },
    { id: "b", state: "done", revision: 2, canSummarize: true, mostCalls: 12, execution: execution(["status"]) }
  ];
  const app = page(fixture(), (op) => {
    if (op === "capabilities") return { subscriptionSources: true, taskExecution: true, jobPause: true, jobBatch: true, remaining: 9, episodeTerms: paidTerms };
    if (op === "jobs") return { items };
    if (op === "job_batch") return { items };
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("select-jobs");
  await app.click("prepare-batch", "retry");
  assert.match(app.$("dialog").textContent, /已有文稿的 2 条最多发 42 次模型请求/);
  await app.click("confirm-batch");
  assert.equal(callsFor(app, "job_batch")[0].model, "some/model");
});

test("节目计划先说模型请求次数和费用", async () => {
  const snapshot = fixture();
  snapshot.episode = true;
  let priced = true;
  const app = page(snapshot, (op) => ({
    capabilities: { subscriptionSources: true, episode: true, taskExecution: true, service: snapshot.service, remaining: 5, episodeTerms: paidTerms },
    subscription_plan: { plan: "p", count: 1, groups: [], service: snapshot.service, allowAudio: false, remaining: 5, expectedCalls: 1,
      ...paidTerms, calls: 28, mostCalls: 62, unknownLengths: 1, ...(priced ? { usd: 0.12, mostUsd: 2.5 } : {}) },
    jobs: { items: [] }
  })[op]);
  await app.connect();
  const box = app.document.querySelector('[data-select="video"]');
  box.checked = true;
  await app.fire(box, "change");
  await app.click("preview");
  assert.match(app.$("dialog").textContent, /请求约 28 次，最多 62 次，到了就停；约 \$0\.12，最多约 \$2\.5。文章整理另计。 1 期不知道时长/);
  await app.click("close");
  priced = false;
  await app.click("preview");
  assert.match(app.$("dialog").textContent, /这个模型没有价格资料/);
});

test("来源自动检查、单独确认开启字幕加工、运行记录和规则冲突", async () => {
  const snapshot = fixture();
  Object.assign(snapshot.sources[0], { kind: "podcast", automationRevision: 4, interval: 0, autoCollect: false });
  Object.assign(snapshot.sources[1], { automationRevision: 1, interval: 60, autoCollect: false,
    nextCheck: 1760003600, lastRun: "quota", lastQueued: 2 });
  snapshot.sources.push({ ...snapshot.sources[0], id: "single-0" });
  let conflict = false;
  const app = page(snapshot, (op, body) => {
    if (op === "capabilities") return { subscriptionSources: true, subscriptionAutomation: true };
    if (op === "subscription_schedule") {
      if (conflict) return { status: 409, body: { error: "conflict" } };
      const source = snapshot.sources.find(source => source.id === body.ids[0]);
      Object.assign(source, { interval: body.interval, autoCollect: body.autoCollect,
        automationRevision: source.automationRevision + 1, nextCheck: 1760003600, lastRun: "checked" });
      return snapshot;
    }
  }, true);
  await app.connect();
  for (const theme of ["cloud", "pine", "ocean", "forest"]) {
    await app.change("theme", theme);
    assert.equal(app.document.documentElement.dataset.theme, theme);
  }
  await app.click("view", "sources");
  assert.equal(app.$("main-list").querySelector('[data-value="single-0"]'), null);
  await app.click("source-more", "s1");
  await app.click("schedule", "s1");
  assert.match(app.$("dialog").textContent, /下次[\s\S]*额度不足[\s\S]*最近入队 · 2 条/);
  assert.equal(app.$("dialog").querySelector("[name=autoCollect]"), null);
  app.$("schedule-form").querySelector("select").value = "1440";
  await app.fire(app.$("schedule-form"), "submit");
  assert.deepEqual(app.calls.at(-1).body, { ids: ["s1"], revisions: [1], interval: 1440, autoCollect: false });
  await app.click("source-more", "s0");
  await app.click("schedule", "s0");
  app.$("schedule-form").querySelector("select").value = "360";
  app.$("schedule-form").querySelector("[name=autoCollect]").checked = true;
  await app.fire(app.$("schedule-form"), "submit");
  assert.equal(app.calls.filter(call => call.operation === "subscription_schedule").length, 1);
  assert.match(app.$("dialog").textContent, /确认开启自动加工[\s\S]*新增视频[\s\S]*只取字幕/);
  await app.click("confirm-schedule");
  assert.deepEqual(app.calls.at(-1).body, { ids: ["s0"], revisions: [4], interval: 360, autoCollect: true });
  assert.match(app.$("main-list").textContent, /自动加工 · 下次/);
  conflict = true;
  await app.click("source-more", "s0");
  await app.click("schedule", "s0");
  app.$("schedule-form").querySelector("select").value = "0";
  await app.fire(app.$("schedule-form"), "submit");
  assert.deepEqual(app.calls.slice(-2), [
    { operation: "subscription_schedule", body: { ids: ["s0"], revisions: [5], interval: 0, autoCollect: false } },
    { operation: "subscription_inbox", body: {} }
  ]);
  assert.match(app.$("feedback").textContent, /已重新读取清单/);
});

// Three podcasts and one page in one group, with different rules.
function automated() {
  const source = (id, extra) => ({ id, name: `来源 ${id}`, kind: "podcast", group: "甲组", url: "https://fixture.invalid/" + id,
    revision: 1, checked: 0, error: "", automationRevision: 1, interval: 0, autoCollect: false, ...extra });
  return { version: "v1", service: "team", episode: true, sources: [
    source("off"), source("daily", { interval: 1440 }), source("auto", { interval: 60, autoCollect: true, automationRevision: 7 }),
    source("page", { kind: "info", automationRevision: 3 }), source("other", { group: "乙组" })],
    items: [{ id: "text", source: "page", state: "new", title: "网页文章", video: "", document: "", job: "", url: "", published: "" }] };
}
const pick = async (app, el, value) => { el.value = value; await app.fire(el, "change"); };

function automatedPage(snapshot, more = () => undefined) {
  return page(snapshot, (op, body) => {
    const reply = more(op, body);
    if (reply !== undefined) return reply;
    if (op === "capabilities") return { subscriptionSources: true, subscriptionAutomation: true };
    if (op !== "subscription_schedule") return;
    for (const [i, id] of body.ids.entries()) {
      const source = snapshot.sources.find(entry => entry.id === id);
      assert.equal(body.revisions[i], source.automationRevision);
      Object.assign(source, { interval: body.interval, autoCollect: body.autoCollect, automationRevision: source.automationRevision + 1 });
    }
    return snapshot;
  });
}
const interval = (app, id) => app.$("main-list").querySelector(`[data-interval="${id}"]`);
const groupInterval = (app, name) => app.$("main-list").querySelector(`[data-interval-group="group:${name}"]`);

test("在来源那一行直接改更新频率，自动加工保持原样，关掉时先说明", async () => {
  const app = automatedPage(automated());
  await app.connect();
  await app.click("view", "sources");
  assert.equal(interval(app, "daily").value, "1440");
  await pick(app, interval(app, "off"), "1440");
  assert.deepEqual(callsFor(app, "subscription_schedule"), [{ ids: ["off"], revisions: [1], interval: 1440, autoCollect: false }]);
  assert.equal(interval(app, "off").value, "1440");
  assert.match(app.$("feedback").textContent, /「来源 off」已改为每天检查/);
  await pick(app, interval(app, "auto"), "360");
  assert.deepEqual(callsFor(app, "subscription_schedule").at(-1), { ids: ["auto"], revisions: [7], interval: 360, autoCollect: true });
  await pick(app, interval(app, "auto"), "0");
  assert.equal(callsFor(app, "subscription_schedule").length, 2);
  assert.equal(interval(app, "auto").value, "360");
  assert.match(app.$("dialog").textContent, /开着自动加工，会一起关闭/);
  await app.click("confirm-schedule");
  assert.deepEqual(callsFor(app, "subscription_schedule").at(-1), { ids: ["auto"], revisions: [8], interval: 0, autoCollect: false });
});

test("整组改频率先说明影响，只发有变化的来源，自动加工分开保存", async () => {
  const app = automatedPage(automated());
  await app.connect();
  await app.click("view", "sources");
  await pick(app, groupInterval(app, "甲组"), "1440");
  assert.equal(callsFor(app, "subscription_schedule").length, 0);
  assert.match(app.$("dialog").textContent, /把 3 个来源改为每天[\s\S]*仅手动 2 个，每小时 1 个[\s\S]*1 个开着自动加工，会保持打开/);
  await app.click("close");
  assert.equal(callsFor(app, "subscription_schedule").length, 0);
  await pick(app, groupInterval(app, "甲组"), "1440");
  await app.click("confirm-schedule");
  assert.deepEqual(callsFor(app, "subscription_schedule"), [
    { ids: ["off", "page"], revisions: [1, 3], interval: 1440, autoCollect: false },
    { ids: ["auto"], revisions: [7], interval: 1440, autoCollect: true }]);
  assert.match(app.$("feedback").textContent, /3 个来源已改为每天检查/);
  await pick(app, groupInterval(app, "甲组"), "1440");
  assert.match(app.$("feedback").textContent, /已经是每天/);
  assert.equal(callsFor(app, "subscription_schedule").length, 2);
});

test("整组改频率中途失败时重新读取清单", async () => {
  let sent = 0;
  const app = automatedPage(automated(), op => op === "subscription_schedule" && ++sent === 2 ? { status: 400, body: { error: "bad_request" } } : undefined);
  await app.connect();
  await app.click("view", "sources");
  await pick(app, groupInterval(app, "甲组"), "1440");
  await app.click("confirm-schedule");
  assert.equal(app.calls.at(-1).operation, "subscription_inbox");
  assert.equal(app.$("dialog").open, false);
  assert.equal(interval(app, "off").value, "1440");
  assert.equal(interval(app, "auto").value, "60");
  assert.match(app.$("feedback").textContent, /已重新读取清单/);
});

test("检查更新只查设了自动更新的来源，其余按组检查，范围跟着搜索走", async () => {
  const app = automatedPage(automated());
  const checked = () => callsFor(app, "subscription_check").at(-1).ids;
  await app.connect();
  assert.match(app.$("check-actions").textContent, /检查更新 · 2 个来源/);
  await app.click("check");
  assert.deepEqual(checked(), ["daily", "auto"]);
  await app.click("view", "sources");
  await app.click("check-group", "group:甲组");
  assert.deepEqual(checked(), ["off", "daily", "auto", "page"]);
  app.$("search").value = "来源 o";
  await app.fire(app.$("search"), "input");
  assert.match(app.$("check-actions").textContent, /检查更新 · 2 个来源/);
  await app.click("check");
  assert.deepEqual(checked(), ["off", "other"]);
  app.$("search").value = "来源 a";
  await app.fire(app.$("search"), "input");
  await app.click("check");
  assert.deepEqual(checked(), ["auto"]);
});

test("一条节目单独允许转写，不带到别的条目；停用节目处理时整组只改其余来源", async () => {
  const snapshot = automated();
  Object.assign(snapshot.items[0], { audio: true });
  snapshot.items.push({ ...snapshot.items[0], id: "second", title: "另一期" });
  let episode = true;
  const app = automatedPage(snapshot, (op, body) => {
    if (op === "capabilities") return { subscriptionSources: true, subscriptionAutomation: true, episode };
    if (op === "subscription_plan") return { ...freeTerms, plan: "p", service: "team", count: 1, groups: [], allowAudio: body.allowAudio, model: "",
      remaining: 5, expectedCalls: body.allowAudio ? 1 : 0 };
  });
  await app.connect();
  await app.click("collect", "text");
  assert.equal(callsFor(app, "subscription_start").length, 0);
  app.$("allow-audio").checked = true;
  await app.fire(app.$("allow-audio"), "change");
  assert.deepEqual(callsFor(app, "subscription_plan").at(-1).selected, ["text"]);
  assert.equal(callsFor(app, "subscription_plan").at(-1).allowAudio, true);
  await app.click("close");
  const box = app.$("main-list").querySelector('[data-select="second"]');
  box.checked = true;
  await app.fire(box, "change");
  await app.click("preview");
  assert.equal(callsFor(app, "subscription_plan").at(-1).allowAudio, false);
  await app.click("close");
  episode = false;
  await app.fire(app.document, "visibilitychange");
  await app.click("view", "sources");
  await pick(app, groupInterval(app, "甲组"), "1440");
  assert.match(app.$("dialog").textContent, /把 2 个来源改为每天[\s\S]*另有 1 个开着自动加工/);
  await app.click("confirm-schedule");
  assert.deepEqual(callsFor(app, "subscription_schedule").map(body => body.ids), [["off", "page"]]);
});

test("一篇网页点一下就收录，已选的条目不受影响，启动失败会重新读取", async () => {
  for (const fails of [false, true]) {
    const snapshot = automated();
    snapshot.items.push({ ...snapshot.items[0], id: "second", title: "另一篇" });
    const app = automatedPage(snapshot, op => {
      if (op === "subscription_plan") return { plan: "p", service: "team", count: 1, groups: [], allowAudio: false, model: "", remaining: 0, expectedCalls: 0 };
      if (op === "subscription_confirm") return { plan: "p" };
      if (op === "subscription_start") {
        if (fails) return { status: 413, body: { error: "storage_limit" } };
        Object.assign(snapshot.items[0], { state: "collected", document: "doc" });
        return { jobs: [], documents: ["doc"], failed: [] };
      }
    });
    await app.connect();
    const box = app.$("main-list").querySelector('[data-select="second"]');
    box.checked = true;
    await app.fire(box, "change");
    await app.click("collect", "text");
    assert.deepEqual(callsFor(app, "subscription_plan").map(body => [body.selected, body.ignore, body.restore]), [[["text"], [], []]]);
    assert.deepEqual(callsFor(app, "subscription_start"), [{ plan: "p" }]);
    assert.equal(app.$("dialog").open, false);
    assert.equal(app.calls.at(-1).operation, "subscription_inbox");
    assert.match(app.$("selection").textContent, /已选 1/);
    assert.match(app.$("feedback").textContent, fails ? /已重新读取清单/ : /已收录到书架/);
  }
});

test("工作概览跳转需处理、失败、任务和成果，旧服务及撤权隐藏新增控件", async () => {
  const snapshot = fixture();
  snapshot.items.push({ id: "docrow", title: "历史成果", source: "s0", state: "collected", document: "doc0" });
  Object.assign(snapshot.sources[0], { kind: "podcast", automationRevision: 2, interval: 0 });
  let caps = { subscriptionSources: true };
  const app = page(snapshot, op => {
    if (op === "capabilities") return caps;
    if (op === "jobs") return { items: [{ id: "job0", state: "failed", revision: 1 }, { id: "late", state: "done", revision: 2 }] };
  });
  await app.connect();
  await app.click("view", "overview");
  assert.match(app.$("main-list").textContent, /需处理 · 2[\s\S]*失败任务 · 1/);
  await app.click("attention");
  assert.equal(app.$("state").value, "attention");
  await app.click("view", "overview");
  await app.click("failed-jobs");
  assert.equal(app.$("job-state").value, "failed");
  assert.equal(app.$("main-list").querySelector("[data-job-select]"), null);
  await app.click("view", "overview");
  await app.click("view", "jobs");
  assert.equal(app.$("job-state").value, "");
  await app.click("view", "overview");
  await app.click("view", "results");
  assert.match(app.$("main-list").textContent, /已完成[\s\S]*历史成果/);
  await app.click("view", "sources");
  assert.equal(app.$("main-list").querySelector("[data-interval], [data-interval-group]"), null);
  caps = { ...caps, subscriptionAutomation: true, jobBatch: true };
  await app.fire(app.document, "visibilitychange");
  await app.click("source-more", "s0");
  await app.click("schedule", "s0");
  caps = { subscriptionSources: true };
  await app.fire(app.document, "visibilitychange");
  assert.equal(app.$("dialog").open, false);
  assert.equal(app.$("main-list").querySelector("[data-interval], [data-interval-group]"), null);
  caps = { ...caps, jobBatch: true, subscriptionAutomation: true, episode: false };
  await app.fire(app.document, "visibilitychange");
  await app.click("source-more", "s0");
  await app.click("schedule", "s0");
  assert.ok(app.$("schedule-form").querySelector("[name=autoCollect]").disabled);
  await app.click("close");
  await app.click("view", "jobs");
  assert.equal(app.$("main-list").querySelector('[data-job-select="job0"]'), null);
  assert.ok(app.calls.every(call => !["subscription_schedule", "job_batch"].includes(call.operation)));
});

const shelfItem = (kind, id, title = id) => ({ kind, id, title, rev: "r1", updated: 1760000000 });
const readingItem = (kind, id, extra = {}) => ({
  ...shelfItem(kind, id), body: " 第一段\r\n \t\r\n  <script>第二段</script>\r\n\r\n第三段 ",
  summary: kind === "job" ? "小结第一段\n\n小结第二段" : "", version: 1, section: "body", paragraph: 0, marks: [], ...extra
});
const callsFor = (app, op) => app.calls.filter(call => call.operation === op).map(call => call.body);
const searchShelf = async (app, query) => {
  app.$("shelf-query").value = query;
  await app.fire(app.$("shelf-form"), "submit");
};
const typeNote = async (app, note) => {
  app.$("reader-note").value = note;
  await app.fire(app.$("reader-note"), "input");
};

test("今天本地零时，书架服务端搜索、双向分页，过期及失败的清单清空", async () => {
  let finishSlow;
  let fail = false;
  const app = page(fixture(), (op, body) => {
    if (op !== "shelf") return;
    if (body.query === "旧请求") return new Promise(resolve => { finishSlow = resolve; });
    if (fail) return { status: 503, body: { error: "fixture unavailable" } };
    return body.after ? { items: [shelfItem("job", "episode", "下一页")], next: null } :
      { items: [shelfItem("doc", "doc", "<script>标题</script>")], next: "opaque&next" };
  });
  await app.connect();
  const midnight = new Date();
  midnight.setHours(0, 0, 0, 0);
  await app.click("view", "today");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: midnight.getTime() / 1000 });
  await app.click("view", "shelf");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0 });
  await searchShelf(app, "  正文 匹配  ");
  assert.match(app.$("main-list").textContent, /<script>标题<\/script>/);
  assert.equal(app.$("main-list").querySelector("script"), null);
  await app.click("shelf-next");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "正文 匹配", after: "opaque&next", today: 0 });
  assert.match(app.$("main-list").textContent, /下一页[\s\S]*第 2 页/);
  assert.equal(app.$("main-list").querySelector('[data-action="shelf-next"]').disabled, true);
  await app.click("shelf-prev");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "正文 匹配", after: "", today: 0 });
  await searchShelf(app, "旧请求");
  assert.doesNotMatch(app.$("main-list").textContent, /标题/);
  fail = true;
  await searchShelf(app, "新请求");
  assert.match(app.$("main-list").textContent, /服务暂不可用/);
  finishSlow({ items: [shelfItem("doc", "stale", "旧响应")], next: null });
  await app.settle();
  assert.doesNotMatch(app.$("main-list").textContent, /旧响应|标题/);
  fail = false;
  await app.click("shelf-retry");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "新请求", after: "", today: 0 });
});

test("成果和书架统一打开，窄窗四主题、节目切稿和阅读进度重开定位", async () => {
  const snapshot = fixture();
  snapshot.items.push({ id: "result", title: "文档成果", source: "s0", state: "collected", document: "doc" });
  const episode = readingItem("job", "job0", { section: "summary", paragraph: 1 });
  const app = page(snapshot, (op, body) => {
    if (op === "capabilities") return stage15Caps("team");
    if (op === "jobs") return { items: [{ id: "job0", state: "done", execution: execution(["reader"]) }] };
    if (op === "shelf") return { items: [shelfItem("doc", "doc"), shelfItem("job", "job0")], next: null };
    if (op === "reader") return body.kind === "doc" ? readingItem("doc", "doc") : episode;
    if (op === "reading_save") {
      assert.equal(body.version, episode.version);
      Object.assign(episode, { ...body, version: episode.version + 1 });
      return { version: episode.version };
    }
  }, true);
  await app.connect();
  await app.click("view", "results");
  await app.click("document", "doc");
  assert.equal(app.$("reader-p-2").querySelector(".reader-text").textContent, "第三段");
  await app.click("close");
  assert.equal(app.focus().dataset.value, "doc");
  await app.click("episode-reader", "job0");
  assert.equal(app.$("reader-progress").textContent, "第 2 段，共 2 段");
  assert.equal(app.$("reader-p-1").querySelector(".reader-text").textContent, "小结第二段");
  for (const theme of ["cloud", "pine", "ocean", "forest"]) {
    await app.change("theme", theme);
    assert.equal(app.document.documentElement.dataset.theme, theme);
    assert.equal(app.$("reader-progress").textContent, "第 2 段，共 2 段");
  }
  await app.click("reader-section", "body");
  assert.equal(app.$("reader-p-1").querySelector("script"), null);
  assert.equal(app.$("reader-p-1").querySelector(".reader-text").textContent, "<script>第二段</script>");
  const pane = app.$("reader-scroll");
  pane.scrollTop = 42;
  app.$("reader-p-2").getBoundingClientRect = () => ({ bottom: 100 });
  await app.fire(pane, "scroll");
  await app.flushTimers();
  assert.deepEqual(callsFor(app, "reading_save"), [{
    kind: "job", id: "job0", rev: "r1", version: 1, section: "body", paragraph: 2, marks: []
  }]);
  await app.fire(app.$("dialog"), "cancel");
  assert.equal(app.focus().dataset.action, "episode-reader");
  await app.click("view", "shelf");
  await app.click("episode-reader", "job0");
  assert.equal(app.$("reader-progress").textContent, "第 3 段，共 3 段");
  await app.click("close");
  assert.equal(app.focus().dataset.value, "job0");
  await app.click("document", "doc");
  assert.deepEqual(callsFor(app, "reader"), [
    { kind: "doc", id: "doc" }, { kind: "job", id: "job0" }, { kind: "job", id: "job0" }, { kind: "doc", id: "doc" }
  ]);
});

test("切稿和返回保留未提交批注，保存与移除使用同段唯一标记并确认删除批注", async () => {
  const episode = readingItem("job", "episode");
  const app = page(fixture(), (op, body) => {
    if (op === "shelf") return { items: [shelfItem("job", "episode")], next: null };
    if (op === "reader") return episode;
    if (op === "reading_save") {
      assert.equal(body.version, episode.version);
      Object.assign(episode, { ...body, version: episode.version + 1 });
      return { version: episode.version };
    }
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("episode-reader", "episode");
  await app.click("reader-mark", "1");
  await app.click("reader-note", "1");
  await typeNote(app, "<script>待保存</script>");
  await app.click("reader-section", "summary");
  await app.click("reader-note", "0");
  await typeNote(app, "小结草稿");
  await app.click("reader-section", "body");
  await app.click("reader-note", "1");
  assert.equal(app.$("reader-note").value, "<script>待保存</script>");
  await app.fire(app.$("reader-note-form"), "submit");
  assert.equal(app.$("dialog").querySelector("script"), null);
  assert.equal(app.$("reader-p-1").querySelector(".reader-note").textContent, "<script>待保存</script>");
  assert.deepEqual(episode.marks, [{ section: "body", paragraph: 1, note: "<script>待保存</script>" }]);
  const count = callsFor(app, "reading_save").length;
  let confirmation;
  app.confirmWith(message => { confirmation = message; return false; });
  await app.click("reader-mark", "1");
  assert.match(confirmation, /划线和批注/);
  assert.equal(callsFor(app, "reading_save").length, count);
  app.confirmWith(() => true);
  await app.click("reader-mark", "1");
  assert.deepEqual(episode.marks, []);
  await app.click("close");
  await app.click("episode-reader", "episode");
  await app.click("reader-section", "summary");
  await app.click("reader-note", "0");
  assert.equal(app.$("reader-note").value, "小结草稿");
  await typeNote(app, "字".repeat(2001));
  await app.fire(app.$("reader-note-form"), "submit");
  assert.match(app.$("dialog").textContent, /最多 2000 字/);
  await typeNote(app, "𠮷".repeat(2000));
  await app.fire(app.$("reader-note-form"), "submit");
  assert.equal(episode.marks[0].note, "𠮷".repeat(2000));
});

for (const changed of ["rev", "version"]) {
  test(`未提交批注重开时校验 ${changed}，断网保留、冲突仅可复制、撤权清除`, async () => {
    let doc = readingItem("doc", "doc", { body: "原首段\n\n原第二段", paragraph: 1 });
    let offline = false;
    let revoked = false;
    const app = page(fixture(), op => {
      if (op === "shelf") return { items: [shelfItem("doc", "doc")], next: null };
      if (op === "reader") {
        if (offline) throw new Error("fixture offline");
        return revoked ? { status: 403, body: { error: "revoked" } } : doc;
      }
      if (op === "reading_save") assert.fail("重开草稿不应写入阅读状态");
    });
    await app.connect();
    await app.click("view", "shelf");
    await app.click("document", "doc");
    await app.click("reader-note", "1");
    await typeNote(app, "未提交原第二段批注");
    await app.click("close");

    offline = true;
    await app.click("document", "doc");
    assert.match(app.$("dialog").textContent, /连接中断/);
    assert.equal(app.$("dialog").querySelector("textarea"), null);
    offline = false;
    await app.click("reader-reload");
    await app.click("reader-note", "1");
    assert.equal(app.$("reader-note").value, "未提交原第二段批注");
    await app.click("close");

    doc = changed === "rev"
      ? { ...doc, rev: "r2", body: "新增首段\n\n原首段\n\n原第二段" }
      : { ...doc, version: 2, marks: [{ section: "body", paragraph: 1, note: "他端已保存批注" }] };
    await app.click("document", "doc");
    assert.match(app.$("dialog").textContent, /版本冲突 · 仅供复制/);
    assert.equal(app.$("dialog").querySelector("textarea[readonly]").value, "未提交原第二段批注");
    await app.click("reader-note", "1");
    assert.equal(app.$("reader-note").value, changed === "rev" ? "" : "他端已保存批注");
    await app.click("close");

    revoked = true;
    await app.click("document", "doc");
    assert.match(app.$("dialog").textContent, /访问权限已撤销/);
    assert.equal(app.$("dialog").querySelector("textarea"), null);
    await app.click("close");
    revoked = false;
    await app.click("view", "shelf");
    await app.click("document", "doc");
    assert.equal(app.$("dialog").querySelector("textarea[readonly]"), null);
    assert.equal(callsFor(app, "reading_save").length, 0);
  });
}

test("断网保存后同页重试成功，未提交的另一段批注随回执更新版本", async () => {
  let doc = readingItem("doc", "doc");
  let offline = true;
  const app = page(fixture(), (op, body) => {
    if (op === "shelf") return { items: [shelfItem("doc", "doc")], next: null };
    if (op === "reader") return doc;
    if (op === "reading_save") {
      if (offline) throw new Error("fixture offline");
      assert.equal(body.version, doc.version);
      doc = { ...doc, ...body, version: 2 };
      return { version: doc.version };
    }
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "doc");
  await app.click("reader-note", "0");
  await typeNote(app, "另一段未提交批注");
  await app.click("reader-mark", "1");
  await app.click("close");
  await app.click("document", "doc");
  assert.match(app.$("dialog").textContent, /阅读状态未能保存/);
  offline = false;
  await app.click("reader-retry-save");
  const saves = callsFor(app, "reading_save");
  assert.equal(saves.length, 2);
  assert.deepEqual(saves[0], saves[1]);
  assert.equal(app.$("dialog").querySelector("textarea[readonly]"), null);
  await app.click("reader-note", "0");
  assert.equal(app.$("reader-note").value, "另一段未提交批注");
});

test("阅读器跳过仅有 BOM 的空段，并把 CR 和 CRLF 规范为 LF", async () => {
  const items = [
    readingItem("doc", "bom", { body: "甲\n\n\uFEFF\n\n乙" }),
    readingItem("doc", "lines", { body: "甲\r乙\r\n丙\r\r丁" })
  ];
  const app = page(fixture(), (op, { id }) => {
    if (op === "shelf") return { items, next: null };
    if (op === "reader") return items.find(item => item.id === id);
  });
  await app.connect();
  await app.click("view", "shelf");
  for (const [id, expected] of [["bom", ["甲", "乙"]], ["lines", ["甲\n乙\n丙", "丁"]]]) {
    await app.click("document", id);
    assert.deepEqual([...app.$("reader-scroll").querySelectorAll(".reader-text")].map(el => el.textContent), expected);
    assert.match(app.$("reader-progress").textContent, /共 2 段/);
    await app.click("close");
  }
});

test("保存断网保留可复制内容，明确重试遇到 409 后保留草稿并禁止覆盖最新版", async () => {
  let offline = true;
  let accessOffline = false;
  let readerOffline = false;
  let doc = readingItem("doc", "doc", { body: "旧正文" });
  const app = page(fixture(), (op, body) => {
    if (op === "capabilities" && accessOffline) throw new Error("fixture offline");
    if (op === "shelf") return { items: [shelfItem("doc", "doc")], next: null };
    if (op === "reader") {
      if (readerOffline) throw new Error("fixture offline");
      return doc;
    }
    if (op === "reading_save") {
      if (offline) throw new Error("fixture offline");
      if (body.version !== doc.version) return { status: 409, body: { error: "conflict" } };
      assert.fail("不得使用最新版自动重放旧草稿");
    }
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "doc");
  await app.click("reader-note", "0");
  await typeNote(app, "离线草稿");
  await app.fire(app.$("reader-note-form"), "submit");
  assert.doesNotMatch(app.$("dialog").textContent, /旧正文/);
  assert.equal(app.$("dialog").querySelector("textarea[readonly]").value, "离线草稿");
  accessOffline = true;
  await app.fire(app.document, "visibilitychange");
  assert.equal(app.$("dialog").querySelector("textarea[readonly]").value, "离线草稿");
  await app.click("close");
  readerOffline = true;
  await app.click("document", "doc");
  assert.match(app.$("dialog").textContent, /连接中断/);
  assert.doesNotMatch(app.$("dialog").textContent, /离线草稿|旧正文/);
  assert.equal(app.$("dialog").querySelector("textarea[readonly]"), null);
  assert.equal(app.$("dialog").querySelector('[data-action="reader-retry-save"]'), null);
  readerOffline = false;
  await app.click("reader-reload");
  assert.equal(callsFor(app, "reading_save").length, 1);
  assert.equal(callsFor(app, "reader").length, 3);
  assert.equal(app.$("dialog").querySelector("textarea[readonly]").value, "离线草稿");
  await app.click("reader-retry-save");
  assert.equal(callsFor(app, "reading_save").length, 1);
  accessOffline = false;
  offline = false;
  doc = readingItem("doc", "doc", { body: "最新正文", version: 2, marks: [{ section: "body", paragraph: 0, note: "其他设备批注" }] });
  await app.click("reader-retry-save");
  assert.deepEqual(callsFor(app, "reading_save")[0], callsFor(app, "reading_save")[1]);
  assert.equal(app.$("dialog").querySelector("textarea[readonly]").value, "离线草稿");
  assert.match(app.$("dialog").textContent, /服务端进度或批注已更新/);
  assert.equal(callsFor(app, "reader").length, 3);
  await app.click("reader-reload");
  assert.equal(app.$("dialog").querySelector("textarea[readonly]").value, "离线草稿");
  assert.match(app.$("dialog").textContent, /最新正文[\s\S]*其他设备批注/);
  assert.equal(callsFor(app, "reading_save").length, 2);
});

test("断网待重试的批注重开时发现版本冲突，直接显示最新版和只读副本", async () => {
  let doc = readingItem("doc", "doc");
  const app = page(fixture(), op => {
    if (op === "shelf") return { items: [shelfItem("doc", "doc")], next: null };
    if (op === "reader") return doc;
    if (op === "reading_save") throw new Error("fixture offline");
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "doc");
  await app.click("reader-note", "0");
  await typeNote(app, "待重试批注");
  await app.fire(app.$("reader-note-form"), "submit");
  await app.click("close");
  doc = { ...doc, version: 2, marks: [{ section: "body", paragraph: 0, note: "最新版批注" }] };
  await app.click("document", "doc");
  assert.equal(app.$("dialog").querySelector('[data-action="reader-retry-save"]'), null);
  assert.equal(app.$("dialog").querySelector("textarea[readonly]").value, "待重试批注");
  assert.equal(app.$("reader-p-0").querySelector(".reader-note").textContent, "最新版批注");
  assert.equal(callsFor(app, "reading_save").length, 1);
});

for (const status of [403, 404]) {
  test(`重开待保存草稿时先校验 reader，遇到 ${status} 清除草稿`, async () => {
    let delayReader = false;
    let finishReader;
    const app = page(fixture(), (op, body) => {
      if (op === "shelf") return { items: [shelfItem("doc", "shared", "共享标题")], next: null };
      if (op === "reader" && delayReader) return new Promise(resolve => { finishReader = resolve; });
      if (op === "reader") return readingItem("doc", body.id, { body: "共享正文" });
      if (op === "reading_save") throw new Error("fixture offline");
    });
    await app.connect();
    await app.click("view", "shelf");
    await app.click("document", "shared");
    await app.click("reader-note", "0");
    await typeNote(app, "仅本地保存的草稿");
    await app.fire(app.$("reader-note-form"), "submit");
    assert.equal(app.$("dialog").querySelector("textarea[readonly]").value, "仅本地保存的草稿");
    await app.click("close");
    delayReader = true;
    await app.click("document", "shared");
    assert.deepEqual(callsFor(app, "reader"), [
      { kind: "doc", id: "shared" }, { kind: "doc", id: "shared" }
    ]);
    assert.match(app.$("dialog").textContent, /正在打开资料/);
    assert.doesNotMatch(app.$("dialog").textContent, /草稿|共享正文/);
    assert.equal(app.$("dialog").querySelector('[data-action="reader-retry-save"]'), null);

    finishReader({ status, body: { error: "revoked" } });
    await app.settle();
    assert.match(app.$("dialog").textContent, /访问权限已撤销/);
    assert.doesNotMatch(app.$("dialog").textContent, /草稿|共享正文/);
    assert.doesNotMatch(app.$("main-list").textContent, /共享标题/);
    assert.equal(callsFor(app, "read").length, 0);
    assert.equal(callsFor(app, "reading_save").length, 1);

    await app.click("close");
    delayReader = false;
    await app.click("view", "shelf");
    await app.click("document", "shared");
    await app.click("reader-note", "0");
    assert.equal(app.$("reader-note").value, "");
  });
}

test("重开待保存草稿时迟到的授权响应无法带回旧会话草稿", async () => {
  let delayReader = false;
  let finishReader;
  const app = page(fixture(), (op, body) => {
    if (op === "shelf") return { items: [shelfItem("doc", "shared")], next: null };
    if (op === "reader" && delayReader) return new Promise(resolve => { finishReader = resolve; });
    if (op === "reader") return readingItem("doc", body.id, { body: "当前会话正文" });
    if (op === "reading_save") throw new Error("fixture offline");
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "shared");
  await app.click("reader-note", "0");
  await typeNote(app, "旧会话待保存草稿");
  await app.fire(app.$("reader-note-form"), "submit");
  await app.click("close");
  delayReader = true;
  await app.click("document", "shared");
  app.confirmWith(() => true);
  await app.fire(app.$("disconnect"), "click");
  delayReader = false;
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "shared");
  finishReader(readingItem("doc", "shared", { body: "旧会话迟到正文" }));
  await app.settle();
  assert.match(app.$("dialog").textContent, /当前会话正文/);
  assert.doesNotMatch(app.$("dialog").textContent, /旧会话待保存草稿|旧会话迟到正文/);
  assert.equal(app.$("dialog").querySelector('[data-action="reader-retry-save"]'), null);
});

test("保存串行使用最新版本，失败可用原版本重试，403 和 404 清理批注与内容", async () => {
  let doc = readingItem("doc", "doc");
  let finish;
  let offline = false;
  let denied;
  const app = page(fixture(), (op, body) => {
    if (op === "shelf") return { items: [shelfItem("doc", "doc")], next: null };
    if (op === "reader") return denied ? { status: denied, body: { error: "revoked" } } : doc;
    if (op === "reading_save") {
      if (denied) return { status: denied, body: { error: "revoked" } };
      if (offline) throw new Error("offline");
      assert.equal(body.version, doc.version);
      const save = () => {
        doc = { ...doc, ...body, version: doc.version + 1 };
        return { version: doc.version };
      };
      if (body.version === 1) return new Promise(resolve => { finish = () => resolve(save()); });
      return save();
    }
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "doc");
  await app.click("reader-mark", "0");
  await app.click("reader-mark", "1");
  await app.click("close");
  assert.equal(callsFor(app, "reading_save").length, 1);
  assert.equal(app.$("dialog").open, true);
  finish();
  await app.settle();
  assert.equal(app.$("dialog").open, false);
  assert.deepEqual(callsFor(app, "reading_save").map(body => body.version), [1, 2]);
  assert.equal(doc.marks.length, 2);
  await app.click("document", "doc");
  offline = true;
  await app.click("reader-mark", "2");
  assert.match(app.$("dialog").textContent, /未能保存/);
  offline = false;
  await app.click("reader-retry-save");
  assert.equal(app.$("reader-p-2").querySelector(".underlined")?.textContent, "第三段");
  assert.equal(doc.marks.length, 3);
  await app.click("reader-note", "2");
  await typeNote(app, "撤权后应清空");
  denied = 403;
  await app.fire(app.$("reader-note-form"), "submit");
  assert.match(app.$("dialog").textContent, /访问权限已撤销/);
  assert.doesNotMatch(app.$("dialog").textContent, /撤权后应清空|第三段/);
  await app.click("close");
  assert.equal(app.$("main-list").querySelector('[data-action="document"]'), null);
  await app.click("view", "shelf");
  denied = 404;
  await app.click("document", "doc");
  assert.match(app.$("dialog").textContent, /资料已不可用/);
  assert.equal(callsFor(app, "read").length, 0);
  denied = null;
  await app.click("close");
  await app.click("view", "shelf");
  await app.click("document", "doc");
  await app.click("reader-note", "2");
  assert.equal(app.$("reader-note").value, "");
});

test("断开清除草稿和延迟中的旧阅读响应，重连后只显示当前会话正文", async () => {
  let finish;
  let delayed = false;
  const app = page(fixture(), (op, { id } = {}) => {
    if (op === "shelf") return { items: [shelfItem("doc", "doc")], next: null };
    if (op === "reader" && delayed) return new Promise(resolve => { finish = resolve; });
    if (op === "reader") return readingItem("doc", id, { body: "当前会话正文" });
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "doc");
  await app.click("reader-note", "0");
  await typeNote(app, "旧会话草稿");
  await app.click("close");
  delayed = true;
  await app.click("document", "doc");
  await app.fire(app.$("disconnect"), "click");
  assert.match(app.$("dialog").textContent, /正在打开资料/);
  app.confirmWith(() => true);
  await app.fire(app.$("disconnect"), "click");
  assert.equal(app.$("dialog").textContent, "");
  assert.equal(app.$("main-list").textContent, "");
  delayed = false;
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "doc");
  finish(readingItem("doc", "doc", { body: "迟到的旧正文" }));
  await app.settle();
  assert.match(app.$("dialog").textContent, /当前会话正文/);
  assert.doesNotMatch(app.$("dialog").textContent, /迟到的旧正文/);
  await app.click("reader-note", "0");
  assert.equal(app.$("reader-note").value, "");
});

test("100 条后仍能编辑现有批注，异常清单响应不会触发旧文档接口", async () => {
  const body = Array.from({ length: 101 }, (_, index) => `段落 ${index + 1}`).join("\n\n");
  const marks = Array.from({ length: 100 }, (_, paragraph) => ({ section: "body", paragraph, note: "" }));
  const app = page(fixture(), (op, { id } = {}) => {
    if (op === "shelf") return { items: [shelfItem("doc", "doc"), shelfItem("doc", "bad")], next: null };
    if (op === "reader") return id === "doc" ? readingItem("doc", "doc", { body, marks }) : fixture();
    if (op === "reading_save") return { version: 2 };
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "doc");
  await app.click("reader-mark", "100");
  assert.match(app.$("dialog").textContent, /最多保留 100 条/);
  assert.equal(callsFor(app, "reading_save").length, 0);
  await app.click("reader-note", "99");
  await typeNote(app, "修改已有标记");
  await app.fire(app.$("reader-note-form"), "submit");
  const saved = callsFor(app, "reading_save").at(-1);
  assert.equal(saved.marks.length, 100);
  assert.deepEqual(saved.marks.filter(mark => mark.paragraph === 99), [{ section: "body", paragraph: 99, note: "修改已有标记" }]);
  await app.click("close");
  await app.click("document", "bad");
  assert.match(app.$("dialog").textContent, /阅读内容格式不匹配/);
  assert.equal(callsFor(app, "read").length, 0);
});

test("权限轮询批量检查书架文档，清除正文、标题和两篇草稿，保留节目与其他文档", async () => {
  let availability = "offline";
  let finishSave;
  const items = [shelfItem("doc", "shared", "共享标题"), shelfItem("doc", "archived", "归档标题"),
    shelfItem("doc", "kept", "保留标题"), shelfItem("job", "archived", "同编号节目")];
  const app = page(fixture(), (op, body) => {
    if (op === "shelf") return { items, next: null };
    if (op === "reader") return readingItem(body.kind, body.id, { title: "打开的共享标题", body: "共享正文" });
    if (op === "reading_save") return new Promise(resolve => { finishSave = resolve; });
    if (op === "versions") {
      if (availability === "offline") throw new Error("fixture offline");
      if (availability === "revoked") return { kept: 2 };
      return { shared: 3, archived: 4, kept: 2 };
    }
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "archived");
  await app.click("reader-note", "0");
  await typeNote(app, "归档草稿");
  await app.click("close");
  await app.click("document", "shared");
  await app.click("reader-note", "0");
  await typeNote(app, "正在保存的草稿");
  await app.fire(app.$("reader-note-form"), "submit");
  await app.click("reader-note", "0");
  await typeNote(app, "尚未保存的草稿");
  await app.fire(app.document, "visibilitychange");
  assert.deepEqual(callsFor(app, "versions"), [{ ids: ["shared", "archived", "kept"] }]);
  assert.match(app.$("dialog").textContent, /打开的共享标题[\s\S]*共享正文/);
  assert.equal(app.$("reader-note").value, "尚未保存的草稿");
  assert.match(app.$("main-list").textContent, /归档标题/);

  availability = "revoked";
  await app.fire(app.document, "visibilitychange");
  assert.match(app.$("dialog").textContent, /访问权限已撤销/);
  assert.doesNotMatch(app.$("dialog").textContent, /共享标题|共享正文|草稿/);
  assert.doesNotMatch(app.$("main-list").textContent, /共享标题|归档标题/);
  assert.match(app.$("main-list").textContent, /保留标题[\s\S]*同编号节目/);
  assert.equal(app.$("workspace").hidden, false);

  finishSave({ status: 409, body: { error: "conflict" } });
  await app.settle();
  assert.match(app.$("dialog").textContent, /访问权限已撤销/);
  assert.doesNotMatch(app.$("dialog").textContent, /草稿|最新版/);
  await app.click("close");
  assert.equal(app.focus(), app.$("shelf-query"));

  availability = "restored";
  await app.click("view", "shelf");
  for (const id of ["shared", "archived"]) {
    await app.click("document", id);
    await app.click("reader-note", "0");
    assert.equal(app.$("reader-note").value, "");
    await app.click("close");
  }
});

test("成果里的打开请求也受单篇权限轮询保护，迟到正文无法恢复标题或内容", async () => {
  const snapshot = fixture();
  snapshot.items.push({ id: "result", title: "共享成果标题", source: "s0", state: "collected", document: "shared" });
  let finishOpen;
  const app = page(snapshot, op => {
    if (op === "reader") return new Promise(resolve => { finishOpen = resolve; });
    if (op === "versions") return {};
  });
  await app.connect();
  await app.click("view", "results");
  await app.click("document", "shared");
  assert.match(app.$("dialog").textContent, /正在打开/);
  await app.fire(app.document, "visibilitychange");
  assert.deepEqual(callsFor(app, "versions"), [{ ids: ["shared"] }]);
  finishOpen(readingItem("doc", "shared", { body: "迟到正文", title: "迟到标题" }));
  await app.settle();
  assert.match(app.$("dialog").textContent, /访问权限已撤销/);
  assert.doesNotMatch(app.$("dialog").textContent, /迟到/);
  assert.doesNotMatch(app.$("main-list").textContent, /共享成果标题/);
});

test("权限轮询期间换页，先发出的分页响应无法重新展示已撤权文档", async () => {
  let finishVersions;
  let finishNext;
  const doc = shelfItem("doc", "shared", "过期共享标题");
  const app = page(fixture(), (op, body) => {
    if (op === "shelf" && body.after) return new Promise(resolve => { finishNext = resolve; });
    if (op === "shelf") return { items: [doc], next: "next" };
    if (op === "versions") return new Promise(resolve => { finishVersions = resolve; });
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.fire(app.document, "visibilitychange");
  await app.click("shelf-next");
  finishVersions({});
  await app.settle();
  finishNext({ items: [doc, shelfItem("doc", "visible", "下一页保留标题")], next: null });
  await app.settle();
  assert.doesNotMatch(app.$("main-list").textContent, /过期共享标题/);
  assert.match(app.$("main-list").textContent, /下一页保留标题[\s\S]*第 2 页/);
});

test("旧会话的权限轮询结果不会影响重连后打开的同编号文档", async () => {
  const pending = [];
  const app = page(fixture(), (op, body) => {
    if (op === "shelf") return { items: [shelfItem("doc", "shared", "当前标题")], next: null };
    if (op === "reader") return readingItem("doc", body.id, { body: "当前正文" });
    if (op === "versions") return new Promise(resolve => pending.push(resolve));
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.fire(app.document, "visibilitychange");
  await app.fire(app.$("disconnect"), "click");
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "shared");
  await app.fire(app.document, "visibilitychange");
  assert.equal(pending.length, 2);
  pending[0]({});
  await app.settle();
  assert.match(app.$("dialog").textContent, /当前正文/);
  assert.match(app.$("main-list").textContent, /当前标题/);
  await app.fire(app.document, "visibilitychange");
  assert.equal(pending.length, 2);
  pending[1]({ shared: 7 });
  await app.settle();
  assert.match(app.$("dialog").textContent, /当前正文/);
});

test("Team 与 Cloud 按私人订阅权限决定工作台入口，设备任务权限不能代替订阅权限", async () => {
  for (const service of ["team", "cloud"]) {
    for (const [role, paired] of [["owner", false], ["member", false], ["guest", false],
                                  ["owner", true], ["member", true]]) {
      const subscribes = !paired && role !== "guest", canOpen = !paired;
      const snapshot = { ...fixture(), service };
      const app = page(snapshot, op => {
        if (op === "capabilities") return {
          role, paired, service, subscriptionSources: subscribes, subscriptionAutomation: subscribes,
          jobBatch: role !== "guest", episode: role !== "guest", jobPause: role !== "guest"
        };
      });
      await app.connect({ stay: role === "guest" });
      assert.equal(app.$("workspace").hidden, !canOpen);
      assert.equal(app.$("token").value, "");
      assert.equal(callsFor(app, "subscription_inbox").length, Number(subscribes));
      if (!canOpen) {
        assert.deepEqual(app.calls.map(call => call.operation), ["capabilities"]);
        assert.match(app.$("feedback").textContent, /订阅权限|私人订阅/);
        assert.equal(app.$("main-list").textContent, "");
      }
    }
  }
});

test("同一页面换号、切换服务和访客拒绝后均不保留旧订阅", async () => {
  let identity;
  const app = page(fixture(), op => {
    if (op === "capabilities") return {
      member: identity.name, service: identity.service, subscriptionSources: !identity.guest
    };
    if (op === "subscription_inbox") {
      const snapshot = fixture();
      snapshot.service = identity.service;
      snapshot.sources[0].name = identity.name;
      return snapshot;
    }
  }, false, () => "fixture-" + identity.name);
  const names = [];
  for (identity of [{ name: "甲专属", service: "team" }, { name: "乙专属", service: "team" },
                    { name: "丙专属", service: "cloud" }, { name: "访客", service: "cloud", guest: true }]) {
    await app.connect();
    if (!identity.guest) {
      await app.click("view", "sources");
      assert.ok(app.$("main-list").textContent.includes(identity.name));
    }
    for (const old of names) assert.ok(!app.$("workspace").textContent.includes(old));
    if (!identity.guest) await app.fire(app.$("disconnect"), "click");
    assert.equal(app.$("main-list").textContent, "");
    names.push(identity.name);
  }
});

const reviewControls = (app, action) => [...app.document.querySelectorAll(`[data-action="${action}"]`)]
  .filter(el => !el.hidden && !el.disabled);
const openReview = app => app.click("view", "review");
const reviewText = app => app.$("dialog").open ? app.$("dialog").textContent : app.$("main-list").textContent;
const reviewSnapshot = { sources: [], items: [], version: "v1", service: "team", episode: false };
const reviewDoc = { kind: "doc", id: "review-doc" };

test("阅读器可切换选材，复盘先重验权限，报告引用回跳原段并可移除选材", async () => {
  const doc = readingItem(reviewDoc.kind, reviewDoc.id, {
    body: "点两次取消的材料\n\n未选的材料\n\n用于报告的第三段"
  });
  let finishRecheck;
  const app = page(reviewSnapshot, op => {
    if (op === "shelf") return { items: [shelfItem(doc.kind, doc.id)], next: null };
    if (op === "reader") {
      if (callsFor(app, "reader").length === 2) {
        return new Promise(resolve => { finishRecheck = resolve; });
      }
      return doc;
    }
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", doc.id);
  await app.click("reader-pick", "0");
  await app.click("reader-pick", "0");
  await app.click("reader-pick", "2");
  await app.click("close");

  await openReview(app);
  assert.deepEqual(callsFor(app, "reader"), [reviewDoc, reviewDoc]);
  assert.doesNotMatch(reviewText(app), /用于报告的第三段/);
  assert.equal(typeof finishRecheck, "function");
  await app.fire(app.document, "visibilitychange");
  assert.equal(callsFor(app, "reader").length, 2);
  assert.doesNotMatch(reviewText(app), /用于报告的第三段/);
  finishRecheck(doc);
  await app.settle();
  assert.match(reviewText(app), /用于报告的第三段/);
  assert.doesNotMatch(reviewText(app), /点两次取消的材料|未选的材料/);
  assert.equal(reviewControls(app, "review-cite").length, 0);

  await app.click("review-build");
  assert.match(reviewText(app), /用于报告的第三段/);
  assert.doesNotMatch(reviewText(app), /点两次取消的材料|未选的材料/);
  assert.deepEqual(reviewControls(app, "review-cite").map(button => button.dataset.value), ["0"]);
  await app.click("review-cite", "0");
  assert.equal(app.$("dialog").open, true);
  assert.equal(app.$("reader-progress").textContent, "第 3 段，共 3 段");
  assert.equal(app.$("reader-p-2").querySelector(".reader-text").textContent, "用于报告的第三段");
  await app.click("close");

  await openReview(app);
  await app.click("review-remove");
  assert.doesNotMatch(reviewText(app), /用于报告的第三段/);
  assert.equal(reviewControls(app, "review-cite").length, 0);
});

for (const change of ["rev", 403, 404]) {
  test(`复盘重验收到 ${change} 后清除失效材料和已有报告引用`, async () => {
    const doc = readingItem(reviewDoc.kind, reviewDoc.id, { body: "失效前保留在报告的段落" });
    let changed = false;
    const app = page(reviewSnapshot, op => {
      if (op === "shelf") return { items: [shelfItem(doc.kind, doc.id)], next: null };
      if (op === "reader") {
        if (!changed) return doc;
        if (change === "rev") return { ...doc, rev: "r2", body: "同段号上的新版内容" };
        return { status: change, body: { error: "revoked" } };
      }
    });
    await app.connect();
    await app.click("view", "shelf");
    await app.click("document", doc.id);
    await app.click("reader-pick", "0");
    await app.click("close");
    await openReview(app);
    await app.click("review-build");
    assert.match(reviewText(app), /失效前保留在报告的段落/);
    assert.equal(reviewControls(app, "review-cite").length, 1);

    if (app.$("dialog").open) await app.click("close");
    await app.click("view", "shelf");
    changed = true;
    const reads = callsFor(app, "reader").length;
    await openReview(app);
    assert.deepEqual(callsFor(app, "reader").slice(reads), [reviewDoc]);
    assert.doesNotMatch(reviewText(app), /失效前保留在报告的段落|同段号上的新版内容/);
    assert.equal(reviewControls(app, "review-remove").length, 0);
    assert.equal(reviewControls(app, "review-cite").length, 0);
  });
}

test("同页换号清空复盘选材和报告，即使新账号可读同编号同版本的文档", async () => {
  let account = "first";
  const oldText = "旧账号的私人复盘段落";
  const app = page(reviewSnapshot, op => {
    if (op === "capabilities") return { member: account, service: "team", subscriptionSources: true };
    if (op === "shelf") return { items: [shelfItem(reviewDoc.kind, reviewDoc.id)], next: null };
    if (op === "reader") return readingItem(reviewDoc.kind, reviewDoc.id, {
      body: account === "first" ? oldText : "新账号的同编号段落"
    });
  }, false, () => "fixture-" + account);

  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", reviewDoc.id);
  await app.click("reader-pick", "0");
  await app.click("close");
  await openReview(app);
  await app.click("review-build");
  assert.ok(reviewText(app).includes(oldText));
  assert.equal(reviewControls(app, "review-cite").length, 1);
  if (app.$("dialog").open) await app.click("close");
  await app.fire(app.$("disconnect"), "click");
  assert.ok(!app.document.body.textContent.includes(oldText));

  account = "second";
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", reviewDoc.id);
  assert.equal(app.$("reader-p-0").querySelector(".reader-text").textContent, "新账号的同编号段落");
  await app.click("close");
  const reads = callsFor(app, "reader").length;
  await openReview(app);
  assert.equal(callsFor(app, "reader").length, reads);
  assert.doesNotMatch(reviewText(app), /旧账号的私人复盘段落|新账号的同编号段落/);
  assert.equal(reviewControls(app, "review-remove").length, 0);
  assert.equal(reviewControls(app, "review-cite").length, 0);
});

test("旧服务不支持 reader 时仍可读取正文，且不显示选材控件", async () => {
  const snapshot = { ...reviewSnapshot, items: [{
    id: "legacy-result", title: "旧服务成果", source: "legacy-source", state: "collected", document: reviewDoc.id
  }], sources: [{ id: "legacy-source", name: "旧服务样例来源", kind: "info" }] };
  const app = page(snapshot, op => {
    if (op === "reader") return { status: 404, body: { error: "unknown_operation" } };
    if (op === "read") return { title: "旧服务成果", body: "旧服务返回的正文" };
  });
  await app.connect();
  await app.click("view", "results");
  await app.click("document", reviewDoc.id);
  assert.deepEqual(callsFor(app, "reader"), [reviewDoc]);
  assert.deepEqual(callsFor(app, "read"), [{ id: reviewDoc.id }]);
  assert.equal(app.$("dialog").querySelector("pre").textContent, "旧服务返回的正文");
  assert.equal(app.$("dialog").querySelector('[data-action="reader-pick"]:not([hidden])'), null);
});

test("我的 · 不显示完整标识、权限可刷新、换空间立即清空", async () => {
  const caps = { member:"private-123456", role:"owner", workspace:"A", service:"team",
    subscriptionSources:true, quota:12, remaining:3, jobPause:true };
  const app = page(fixture(), op => op === "capabilities" ? caps : undefined);
  await app.connect();
  await app.click("view","profile");
  const content = () => app.$("main-list").textContent;
  assert.match(content(), /所有者/);
  assert.match(content(), /…123456/);
  assert.doesNotMatch(content(), /private-/);
  assert.match(content(), /剩余 3 次/);
  caps.remaining = 0;
  await app.click("profile-refresh");
  assert.match(content(), /剩余 0 次/);
  assert.equal(app.focus().dataset.action, "profile-refresh");
  caps.workspace = "B";
  await app.fire(app.document, "visibilitychange");
  assert.ok(app.$("workspace").hidden);
  assert.equal(content(),"");
});

test("旧服务未声明阅读与费用能力，隐藏新入口，仍可管理信息来源", async () => {
  const snapshot = fixture();
  snapshot.episode = true;
  const app = page(snapshot, op => op === "capabilities" ?
    { subscriptionSources:true, reading:undefined, episodeTerms:undefined } : undefined);
  await app.connect();
  for (const value of ["today","shelf","review"]) {
    assert.ok(app.$("navigation").querySelector('[data-value="'+value+'"]').hidden);
  }
  assert.equal(app.$("main-list").querySelector('[data-select="video"]'), null);
  await app.click("view","profile");
  assert.equal(app.$("main-list").querySelector('[data-value="review"]'),null);
  await app.fire(app.$("main-list").querySelector('[data-value="sources"]'),"click");
  assert.ok(app.$("main-list").textContent.includes(snapshot.sources[0].name));
});

async function episodePlan(changes = {}) {
  const snapshot = fixture();
  snapshot.episode = true;
  const caps = { subscriptionSources:true, service:"team", remaining:3, episodeTerms:freeTerms };
  const app = page(snapshot, op => {
    if (op === "capabilities") return caps;
    if (op === "subscription_plan") return { plan:"p", groups:[], count:1, service:"team",
      remaining:3, allowAudio:false, expectedCalls:1, ...freeTerms, ...changes };
    if (op === "subscription_confirm") return { plan:"p" };
    if (op === "subscription_start") return { jobs:[], documents:[], failed:[] };
  });
  await app.connect();
  const checkbox = app.$("main-list").querySelector('[data-select="video"]');
  checkbox.checked = true;
  await app.fire(checkbox, "change");
  await app.click("preview");
  return { app, caps };
}

test("费用、上传、归属、额度或服务不匹配，不能保存节目计划", async () => {
  for (const change of [{paidModel:true},{paidModel:undefined},{modelCost:0.01},{audioUploadBytes:1},
    {result:"shared"},{service:"cloud"},{remaining:0},{expectedCalls:0}]) {
    const {app} = await episodePlan(change);
    assert.ok(!app.$("dialog").open);
    assert.match(app.$("feedback").textContent,/无法确认/);
    assert.ok(!app.calls.some(c => c.operation === "subscription_confirm"));
  }
});

test("普通播客：允许转写才成为节目任务，自带文字稿的总是节目任务", async () => {
  for (const [media, allowed, calls] of [[{audio:true}, false, 0], [{audio:true}, true, 1], [{audio:true, captions:true}, false, 1]]) {
    const snapshot = fixture();
    snapshot.episode = true;
    Object.assign(snapshot.items.find(item => item.id === "backlog"), media);
    const app = page(snapshot, (op, body) => {
      if (op === "capabilities") return { subscriptionSources:true, service:"team", remaining:3, episodeTerms:freeTerms };
      if (op === "subscription_plan") return { plan:"p", groups:[], count:1, service:"team", remaining:3,
        allowAudio:body.allowAudio, expectedCalls:media.captions || body.allowAudio ? 1 : 0, ...freeTerms };
    });
    await app.connect();
    const checkbox = app.$("main-list").querySelector('[data-select="backlog"]');
    checkbox.checked = true;
    await app.fire(checkbox, "change");
    await app.click("preview");
    if (allowed) {
      const listen = app.$("allow-audio");
      listen.checked = true;
      await app.fire(listen, "change");
    }
    assert.ok(app.$("dialog").open);
    assert.match(app.$("dialog").textContent, new RegExp(`节目任务 ${calls} 个`));
    assert.equal(/服务器下载音频并转写/.test(app.$("dialog").textContent), allowed);
  }
});

test("一次确认后先保存再启动，两步之前都核对收费条件，免费任务只启动一次", async () => {
  for (const step of ["save","start","free"]) {
    const {app,caps} = await episodePlan();
    assert.match(app.$("dialog").textContent,/模型费用 0/);
    const changed = {...freeTerms,paidModel:true};
    if (step === "save") caps.episodeTerms = changed;
    // The terms change after the plan is saved and before it starts.
    if (step === "start") Object.defineProperty(caps, "episodeTerms", { enumerable: true, configurable: true,
      get: () => app.calls.some(c => c.operation === "subscription_confirm") ? changed : freeTerms });
    await app.click("start");
    const count = op => app.calls.filter(c => c.operation === op).length;
    assert.equal(count("subscription_confirm"),step === "save" ? 0 : 1);
    assert.equal(count("subscription_start"),step === "free" ? 1 : 0);
  }
});

test("恢复前复核本地处理条款，费用变更时保留取消入口", async () => {
  const caps = {subscriptionSources:true, taskExecution:true, jobPause:true, episode:true, episodeTerms:freeTerms};
  const job = {id:"paused-1",video:"abcdefghijk",state:"paused",revision:1,stage:"collect",execution:execution(["resume","cancel"])};
  const app = page(fixture(), op => {
    if (op === "capabilities") return caps;
    if (op === "jobs") return {items:[job]};
    if (op === "status") return job;
  });
  await app.connect();
  await app.click("view","jobs");
  await app.click("job",job.id);
  caps.episodeTerms = {...freeTerms,modelCost:2};
  await app.click("resume");
  assert.ok(!app.calls.some(c => c.operation === "resume"));
  await app.click("job",job.id);
  assert.equal(app.$("dialog").querySelector('[data-action="resume"]'),null);
  assert.ok(app.$("dialog").querySelector('[data-action="cancel"]'));
});

const stage15Video = "Stg15_-Test";
const stage15Caps = service => ({
  service, subscriptionSources: true, taskExecution: true, jobPause: true, remaining: 3
});
const stage15Job = (id, location, state, waitReason, actions, extra = {}) => ({
  id, state, stage: "collect", video: stage15Video,
  execution: { location, waitReason, actions }, ...extra
});
const dialogActions = app => [...app.$("dialog").querySelectorAll("button[data-action]")]
  .filter(button => !button.hidden && !button.disabled).map(button => button.dataset.action);
const executionFacts = app => Object.fromEntries([...app.$("dialog").querySelectorAll(".execution-facts > div")]
  .map(row => [row.querySelector("dt").textContent, row.querySelector("dd").textContent]));

test("第15阶段：任务列表和详情以服务端允许的动作为准", async () => {
  const entries = [
    stage15Job("paused-only-cancel", "team", "paused", "paused", ["cancel"]),
    stage15Job("failed-no-retry", "team", "failed", "model_unavailable", ["status"]),
    stage15Job("done-no-reader", "team", "done", "", ["status"])
  ];
  const app = page(fixture(), (op, { id }) => {
    if (op === "capabilities") return stage15Caps("team");
    if (op === "jobs") return { items: entries };
    if (op === "status") return entries.find(job => job.id === id);
    if (op === "cancel") return stage15Job(id, "team", "cancelled", "", []);
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("job", entries[0].id);
  assert.deepEqual(callsFor(app, "status"), []);
  assert.equal(executionFacts(app).等待原因, "任务已暂停");
  assert.deepEqual(dialogActions(app), ["copy-job-id", "close", "cancel"]);
  await app.click("cancel");
  await app.click("back-job");
  assert.deepEqual(callsFor(app, "status"), []);
  assert.deepEqual(callsFor(app, "cancel"), []);
  await app.click("cancel");
  await app.click("confirm-cancel");
  assert.deepEqual(callsFor(app, "cancel"), [{ id: entries[0].id }]);
  assert.deepEqual(dialogActions(app), ["copy-job-id", "close"]);
  await app.click("close");

  await app.click("job", entries[1].id);
  assert.deepEqual(dialogActions(app), ["copy-job-id", "close", "job"]);
  assert.deepEqual(callsFor(app, "status"), [{ id: entries[1].id }]);
  assert.deepEqual(callsFor(app, "retry"), []);
  await app.click("close");

  await app.click("view", "results");
  assert.equal(app.$("main-list").querySelector('[data-action="episode-reader"][data-value="done-no-reader"]'), null);
  await app.click("job", entries[2].id);
  assert.deepEqual(dialogActions(app), ["copy-job-id", "close", "job"]);
  assert.deepEqual(callsFor(app, "reader"), []);
});

test("第15阶段：刷新状态替换等待原因和可用动作，使用取消及重试回执", async () => {
  const id = "stage15-refresh";
  let job = stage15Job(id, "cloud", "queued", "queued", ["status", "pause", "cancel"]);
  const app = page({ ...fixture(), service: "cloud" }, op => {
    if (op === "capabilities") return stage15Caps("cloud");
    if (op === "jobs") return { items: [job] };
    if (op === "status") return job;
    if (op === "cancel") return stage15Job(id, "cloud", "cancelling", "cancel_requested", ["status"]);
    if (op === "retry") return stage15Job(id, "cloud", "queued", "queued", ["status", "pause", "cancel"]);
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("job", id);
  assert.deepEqual(executionFacts(app), { 执行位置: "Cloud · 云端服务", 等待原因: "等待队列处理" });
  assert.deepEqual(dialogActions(app), ["copy-job-id", "close", "job", "pause", "cancel"]);

  job = stage15Job(id, "cloud", "queued", "worker_disabled", ["status", "cancel"]);
  await app.click("job", id);
  assert.equal(executionFacts(app).等待原因, "执行器未启用");
  assert.deepEqual(dialogActions(app), ["copy-job-id", "close", "job", "cancel"]);

  const code = "<script>other_error</script>";
  job = stage15Job(id, "local", "running", code, ["status", "cancel"], { stage: "summarize" });
  await app.click("job", id);
  assert.deepEqual(executionFacts(app), { 执行位置: "本机", 等待原因: code });
  assert.equal(app.$("dialog").querySelector("script"), null);

  await app.click("cancel");
  await app.click("confirm-cancel");
  assert.deepEqual(app.calls.at(-1), { operation: "cancel", body: { id } });
  assert.equal(executionFacts(app).等待原因, "等待取消任务");
  assert.deepEqual(dialogActions(app), ["copy-job-id", "close", "job"]);

  job = stage15Job(id, "cloud", "failed", "model_unavailable", ["status", "retry"], { stage: "summarize" });
  await app.click("job", id);
  assert.equal(executionFacts(app).等待原因, "整理模型不可用");
  await app.click("prepare-retry");
  await app.click("retry");
  assert.deepEqual(app.calls.at(-1), { operation: "retry", body: { id } });
  assert.equal(executionFacts(app).等待原因, "等待队列处理");
  assert.deepEqual(dialogActions(app), ["copy-job-id", "close", "job", "pause", "cancel"]);
});

test("第15阶段：成果经任务详情打开阅读器，校验原视频链接并返回焦点", async () => {
  const id = "stage15-result";
  const job = stage15Job(id, "team", "done", "", ["status", "reader"], {
    stage: "summarize", title: "合成节目成果", summary: "任务详情小结", transcript: "任务详情整理稿"
  });
  let readerVideo = stage15Video;
  const app = page(fixture(), op => {
    if (op === "capabilities") return stage15Caps("team");
    if (op === "jobs") return { items: [job] };
    if (op === "status") return job;
    if (op === "reader") return readingItem("job", id, { video: readerVideo, body: "阅读器整理稿" });
  });
  await app.connect();
  await app.click("view", "results");
  const resultButton = () => app.$("main-list").querySelector('[data-action="job"][data-value="stage15-result"]');
  for (const video of [stage15Video, undefined, "Stg15_-Tes", "Stg15_-Test\n", "Stg15?Test1", "https://example.invalid/watch"]) {
    readerVideo = video;
    await app.fire(resultButton(), "click");
    assert.deepEqual(app.calls.at(-1), { operation: "status", body: { id } });
    assert.equal(app.focus(), app.$("dialog-title"));
    assert.match(app.$("dialog").textContent, /任务详情小结[\s\S]*任务详情整理稿/);
    assert.equal(executionFacts(app).等待原因, "无");

    await app.click("job-reader", id);
    assert.deepEqual(app.calls.at(-1), { operation: "reader", body: { kind: "job", id } });
    assert.equal(app.$("reader-p-0").querySelector(".reader-text").textContent, "阅读器整理稿");
    assert.equal(app.focus(), app.$("dialog-title"));
    const links = [...app.$("dialog").querySelectorAll("a[href]")];
    if (video === stage15Video) {
      assert.equal(links.length, 1);
      const [original] = links;
      assert.equal(original.getAttribute("href"), "https://www.youtube.com/watch?v=Stg15_-Test");
      assert.equal(original.getAttribute("target"), "_blank");
      assert.deepEqual(original.getAttribute("rel").split(/\s+/).sort(), ["noopener", "noreferrer"]);
      assert.equal(original.getAttribute("referrerpolicy"), "no-referrer");
    } else {
      assert.deepEqual(links, [], `video=${JSON.stringify(video)}`);
    }
    await app.click("close");
    assert.equal(app.$("dialog").open, false);
    assert.equal(app.focus(), resultButton());
  }
});

test("第15阶段：旧服务仅能按 ID 查询，不推测任务动作", async () => {
  const id = "legacy-done";
  const job = { id, state: "done", revision: 4, execution: execution(["reader", "pause", "cancel"]) };
  const app = page(fixture(), op => {
    if (op === "capabilities") return { service: "team", subscriptionSources: true, jobPause: true, jobBatch: true };
    if (op === "jobs") return { items: [{ ...job, id: "legacy-listed" }] };
    if (op === "status") return job;
  });
  await app.connect();
  await app.click("view", "jobs");
  assert.equal(app.$("main-list").querySelector("[data-job-select]"), null);
  app.$("job-lookup-id").value = id;
  await app.fire(app.$("job-lookup"), "submit");
  assert.deepEqual(callsFor(app, "status"), [{ id }]);
  assert.deepEqual(executionFacts(app), { 执行位置: "服务未提供", 等待原因: "服务未提供" });
  assert.deepEqual(dialogActions(app), ["copy-job-id", "close", "job"]);
  await app.click("job", id);
  assert.deepEqual(callsFor(app, "status"), [{ id }, { id }]);
  await app.click("close");
  await app.click("view", "results");
  assert.equal(app.$("main-list").querySelector('[data-action="episode-reader"]'), null);
  assert.deepEqual(callsFor(app, "reader"), []);
});

for (const [service, location] of [["team", "Team · 团队服务"], ["cloud", "Cloud · 云端服务"]]) {
  test(`第15阶段：${service} 计划显示执行位置及私人成果去向，并核对启动回执`, async () => {
    const id = `stage15-${service}`;
    const snapshot = { ...fixture(), service, episode: true };
    const job = stage15Job(id, service, "queued", "queued", ["status", "pause", "cancel"], {
      title: "合成订阅节目"
    });
    const plan = { ...freeTerms, plan: "preview15", service, count: 1, expectedCalls: 1, groups: [],
      allowAudio: false, remaining: 3 };
    const app = page(snapshot, op => {
      if (op === "capabilities") return stage15Caps(service);
      if (op === "subscription_plan") return plan;
      if (op === "subscription_confirm") return { plan: plan.plan };
      if (op === "subscription_start") return { jobs: [job], documents: [], failed: [] };
      if (op === "status") return job;
    });
    await app.connect();
    const checkbox = app.$("main-list").querySelector('[data-select="video"]');
    checkbox.checked = true;
    await app.fire(checkbox, "change");
    await app.click("preview");
    assert.deepEqual(callsFor(app, "subscription_plan").map(body => body.selected), [["video"]]);
    const planFacts = { 执行位置: location, 结果去向: "当前账号的私人成果，可在工作台的「成果」查看" };
    assert.deepEqual(executionFacts(app), planFacts);
    assert.deepEqual(callsFor(app, "subscription_confirm"), []);
    await app.click("start");
    assert.deepEqual(callsFor(app, "subscription_confirm"), [{ plan: "preview15" }]);
    assert.deepEqual(callsFor(app, "subscription_start"), [{ plan: "preview15" }]);
    assert.match(app.$("main-list").textContent, /收录成果与提交回执[\s\S]*合成订阅节目[\s\S]*排队中/);
    assert.ok(!app.$("main-list").textContent.includes(id));
    await app.click("job", id);
    assert.deepEqual(callsFor(app, "status"), [{ id }]);
    assert.deepEqual(executionFacts(app), { 执行位置: location, 等待原因: "等待队列处理" });
  });
}

test("我的 · 配对码生成、已配对设备解绑与断开清空", async () => {
  let deviceList = [{ id: "dev-1", label: "iPhone 17", expires: 1802592000 }];
  const caps = {
    member: "member-123456", role: "member", workspace: "ws-1", service: "team",
    version: 1, paired: false, subscriptionSources: true, quota: 12, remaining: 10
  };
  const app = page(fixture(), (op, body) => {
    if (op === "capabilities") return caps;
    if (op === "devices") return { items: deviceList };
    if (op === "pair") return { id: "pair-1", pairing: "ONE_TIME_PAIR_CODE_12345678901234567890", expires: 1800000300 };
    if (op === "unpair") {
      deviceList = deviceList.filter(item => item.id !== body.id);
      return { revoked: true };
    }
  });
  app.confirmWith(() => true);
  await app.connect();
  await app.click("view", "profile");
  assert.deepEqual(callsFor(app, "devices"), [{}]);
  assert.match(app.$("main-list").textContent, /iPhone 17/);

  await app.click("device-pair");
  assert.deepEqual(callsFor(app, "pair"), [{ confirm: true }]);
  assert.equal(app.document.querySelector(".pairing-qr"), null);
  assert.equal(app.$("pairing-code").textContent, "ONE_TIME_PAIR_CODE_12345678901234567890");

  await app.click("device-unpair", "dev-1");
  assert.deepEqual(callsFor(app, "unpair"), [{ id: "dev-1" }]);
  assert.doesNotMatch(app.$("main-list").textContent, /iPhone 17/);
  assert.match(app.$("main-list").textContent, /尚未配对移动设备/);

  await app.click("profile-disconnect");
  assert.equal(app.$("pairing-code"), null);
  assert.equal(app.$("main-list").textContent, "");
});

const pairingCaps = {
  member: "member-123456", role: "member", workspace: "ws-1", service: "team",
  version: 1, paired: false, subscriptionSources: true, quota: 12, remaining: 10
};
const decodeLink = link => JSON.parse(Buffer.from(link.split("?d=")[1], "base64url").toString());

function pairingPage(receipt, caps = pairingCaps, address) {
  const state = { items: [], requests: [], answer: null };
  const code = "ONE_TIME_PAIR_CODE_12345678901234567890";
  const app = page({ ...fixture(), service: caps.service }, (op, body) => {
    if (op === "capabilities") return caps;
    if (op === "devices") return { items: state.items, requests: state.requests };
    if (op === "pair") return { id: "pair-1", pairing: code, expires: 9000000300, confirm: true, ...receipt };
    if (op === "unpair") return { revoked: true };
    if (op === "pair_allow" || op === "pair_deny") {
      if (state.answer) return state.answer;
      const [request] = state.requests.splice(0);
      if (op === "pair_allow") state.items.push({ id: request.id, label: request.label, expires: 9002592000 });
      return { state: op === "pair_allow" ? "allowed" : "denied" };
    }
  }, false, undefined, undefined, address);
  return { app, state, code, open: async () => {
    await app.connect();
    await app.click("view", "profile");
    await app.click("device-pair");
  } };
}

test("我的 · 二维码带地址和指纹，手机扫码后核对数字再允许", async () => {
  const cert = "ab".repeat(32), at = ["https://spark-mac.local:18763", "https://192.168.1.20:18763"];
  const { app, state, code, open } = pairingPage({ at, cert });
  await open();
  assert.ok(app.document.querySelector(".pairing-qr path").getAttribute("d").length > 1000);
  assert.equal(app.document.querySelector(".pairing-qr").getAttribute("style"), null);
  // The fingerprint cannot be typed, so neither address nor code is offered for typing.
  assert.equal(app.$("pairing-code"), null);
  assert.doesNotMatch(app.$("main-list").textContent, new RegExp(code));
  await app.click("copy-pairing");
  assert.deepEqual(decodeLink(app.copied[0]), { spark: 1, service: "team", at, cert, code });

  const seen = callsFor(app, "devices").length;
  await app.tick(2000);
  assert.equal(callsFor(app, "devices").length, seen + 1);
  assert.ok(app.document.querySelector(".pairing-qr"));
  state.requests = [{ id: "pair-1", label: "<b>我的</b> iPhone", digits: "0421", expires: 9000000300 }];
  await app.tick(2000);
  assert.equal(app.document.querySelector(".pairing-qr"), null);
  assert.equal(app.document.querySelector(".pairing-digits").textContent, "0421");
  assert.match(app.$("main-list").textContent, /「<b>我的<\/b> iPhone」请求配对/);
  await app.click("pair-allow", "pair-1");
  assert.deepEqual(callsFor(app, "pair_allow"), [{ id: "pair-1" }]);
  assert.match(app.$("feedback").textContent, /已允许/);
  assert.equal(app.document.querySelector(".pairing-digits"), null);
  assert.equal(app.document.querySelectorAll(".device-list li").length, 1);
  // Nothing is waiting any more, so the page stops asking.
  const settled = callsFor(app, "devices").length;
  await app.tick(2000);
  assert.equal(callsFor(app, "devices").length, settled);
});

test("我的 · 拒绝陌生手机，过期的请求如实提示", async () => {
  const { app, state, open } = pairingPage({ at: ["https://192.168.1.20:18763"], cert: "ab".repeat(32) });
  await open();
  state.requests = [{ id: "pair-1", label: "陌生手机", digits: "7777", expires: 9000000300 }, { id: "x", label: "坏", digits: "<i>", expires: 1 }];
  await app.tick(2000);
  assert.equal(app.document.querySelectorAll(".pairing-digits").length, 1);
  await app.click("pair-deny", "pair-1");
  assert.deepEqual(callsFor(app, "pair_deny"), [{ id: "pair-1" }]);
  assert.match(app.$("feedback").textContent, /已拒绝/);
  assert.equal(app.document.querySelector(".pairing-digits"), null);
  state.requests = [{ id: "late", label: "手机", digits: "1234", expires: 9000000300 }];
  await app.click("devices-refresh");
  state.answer = { status: 404, body: { error: "unknown_device" } };
  state.requests = [];
  await app.click("pair-allow", "late");
  assert.match(app.$("feedback").textContent, /已经过期或已有答复/);
  assert.equal(app.$("workspace").hidden, false);
});

test("我的 · Cloud 用本页的 HTTPS 地址，可以手动填写，离开页面移除二维码", async () => {
  const { app, code, open } = pairingPage({}, { ...pairingCaps, service: "cloud", reading: true }, "https://spark.example.com/");
  await open();
  assert.equal(app.$("pairing-code").textContent, code);
  await app.click("copy-pairing");
  assert.deepEqual(decodeLink(app.copied[0]), { spark: 1, service: "cloud", at: ["https://spark.example.com"], code });
  await app.click("view", "shelf");
  await app.click("view", "profile");
  assert.equal(app.document.querySelector(".pairing-qr"), null);
});

test("我的 · 手机连不上时不显示二维码，并撤销刚生成的配对码", async () => {
  const { app, open } = pairingPage({});
  await open();
  assert.equal(app.document.querySelector(".pairing-ticket"), null);
  assert.deepEqual(callsFor(app, "unpair"), [{ id: "pair-1" }]);
  assert.match(app.$("feedback").textContent, /手机还连不上这个服务/);
});

test("今天 · continuity.recent 开启时显示继续阅读并可直接打开，旧服务不请求", async () => {
  const recentItem = {
    activityID: "act-1",
    type: "reading",
    target: { kind: "doc", id: "doc-cont" },
    title: "跨端续读文章",
    stateVersion: 2,
    sourceRev: 1,
    confirmedAt: 1760000000,
    deviceLabel: "MacBook Pro"
  };
  const docBody = {
    kind: "doc", id: "doc-cont", title: "跨端续读文章", rev: 1, updated: 1760000000,
    body: "第一段\n\n第二段", summary: "", section: "body", paragraph: 1, marks: [], version: 2
  };
  const modernApp = page(fixture(), op => {
    if (op === "capabilities") return {
      version: 1, service: "team", role: "member", paired: false, workspace: "ws", member: "member",
      subscriptionSources: true,
      reading: true,
      continuity: { version: 1, recent: true, personal: true, exactMarks: false, review: false, handoff: true }
    };
    if (op === "shelf") return { items: [], next: null };
    if (op === "continuity_list") return { items: [recentItem], next: null };
    if (op === "reader") return docBody;
  });
  await modernApp.connect({ stay: true });
  assert.deepEqual(callsFor(modernApp, "continuity_list"), [{ type: "reading", limit: 5 }]);
  const section = modernApp.$("main-list").querySelector(".continuity-recent");
  assert.ok(section);
  assert.match(section.textContent, /继续阅读[\s\S]*跨端续读文章[\s\S]*MacBook Pro/);
  await modernApp.fire(section.querySelector('button[data-action="document"]'), "click");
  assert.deepEqual(callsFor(modernApp, "reader"), [{ kind: "doc", id: "doc-cont" }]);
  assert.equal(modernApp.$("reader-p-1").querySelector(".reader-text").textContent, "第二段");

  const legacyApp = page(fixture(), op => {
    if (op === "capabilities") return { subscriptionSources: true, reading: true };
    if (op === "shelf") return { items: [], next: null };
  });
  await legacyApp.connect();
  await legacyApp.click("view", "today");
  assert.deepEqual(callsFor(legacyApp, "continuity_list"), []);
  assert.equal(legacyApp.$("main-list").querySelector(".continuity-recent"), null);
});

function syncedReview(version = 1, service = "team") {
  const doc = readingItem("doc", "example", {rev:3,body:"开头\n\n完整引用"});
  const state = {doc,now:100000,expires:101,member:"A", continuity:{version,recent:true,review:true,handoff:true}};
  const app = page({...reviewSnapshot, service}, (op, body) => {
    if (op === "capabilities") return {version:1, service, role:"member", paired:false, workspace:"ws",
      member:state.member, subscriptionSources:true, continuity:state.continuity};
    if (op === "shelf") return {items:[doc],next:null};
    if (op === "reader") return state.denied ? {status:403,body:{error:"forbidden"}} : doc;
    if (op === "continuity_list") return {items:state.item ? [state.item] : []};
    if (op === "review_save") {
      if (state.fail) return {status:503,body:{error:"retry"}};
      state.item = {type:"review",target:body.target,stateVersion:1,title:body.content.title};
      state.remote = {sources:body.sources,content:body.content,version:1,confirmedAt:123};
      return {version:1,confirmedAt:123};
    }
    if (op === "review_get") return state.remote;
    if (op === "versions") return {example:doc.rev};
    if (op === "handoff_issue") return {ref:"opaque",workspace:"w",expires:9999999999};
    if (op === "handoff_resolve") return {...state.item,expires:state.expires};
    if (op === "review_delete") { state.item = null; return {version:2,deleted:true}; }
  }, false, undefined, class extends Date { static now() { return state.now; } });
  return {app,state};
}
async function selectReview(app) {
  await app.connect();
  await app.click("view","shelf");
  await app.click("document","example");
  await app.click("reader-pick","1");
  await app.click("close");
  await openReview(app);
}
test("复盘保存重试复用请求、最近恢复、接力重读、消息定位和删除", async () => {
  const {app,state} = syncedReview();
  await selectReview(app);
  app.$("review-draft").value = "同步草稿";
  await app.fire(app.$("review-draft"),"input");
  state.fail = true;
  await app.click("review-save");
  state.fail = false;
  await app.click("review-save");
  const [first,second] = callsFor(app,"review_save");
  assert.deepEqual(first,second);
  assert.equal(first.baseVersion,0);
  assert.deepEqual(first.sources,[{kind:"doc",id:"example",rev:3,section:"body",paragraph:1,quote:"完整引用"}]);
  assert.deepEqual(first.content,{title:"复盘摘录",messages:[],draft:"同步草稿"});
  assert.equal(first.target.kind,"session");
  assert.deepEqual(callsFor(app,"continuity_list").at(-1),{type:"review",limit:5});
  await app.click("review-issue");
  assert.deepEqual(callsFor(app,"handoff_issue"),[{type:"review",target:first.target,stateVersion:1}]);
  assert.match(reviewText(app),/opaque/);
  await app.click("review-clear");
  state.remote.content.messages = [
    {id:"question",role:"user",text:"合成问题",sourceIndices:[]},
    {id:"m",role:"assistant",text:"合成回答",sourceIndices:[0]}
  ];
  await app.click("review-open");
  assert.match(reviewText(app),/合成回答/);
  await app.click("review-cite","0");
  assert.equal(app.$("dialog").querySelector(".review-focus .reader-text").textContent,"完整引用");
  await app.click("close");
  app.$("review-ref").value = "opaque";
  await app.click("review-resolve");
  assert.deepEqual(callsFor(app,"handoff_resolve"),[{ref:"opaque"}]);
  assert.equal(app.$("review-draft").value,"同步草稿");
  app.confirmWith(() => true);
  await app.click("review-delete");
  const [deletion] = callsFor(app,"review_delete");
  assert.ok(deletion.request);
  assert.deepEqual(deletion,{target:first.target,baseVersion:1,request:deletion.request});
  assert.doesNotMatch(reviewText(app),/完整引用|合成回答|同步草稿/);
});
test("生成摘录报告前先复核会话，远端删除后清除引用和已同步草稿", async () => {
  const {app,state} = syncedReview();
  await selectReview(app);
  app.$("review-draft").value = "已同步草稿";
  await app.fire(app.$("review-draft"),"input");
  await app.click("review-save");
  const { target } = callsFor(app,"review_save")[0];
  state.item = null;
  state.remote = {status:404,body:{error:"not_found"}};
  const start = app.calls.length;
  await app.click("review-build");
  assert.deepEqual(app.calls.slice(start), [{operation:"review_get",body:{target}}]);
  assert.doesNotMatch(reviewText(app),/完整引用|已同步草稿|摘录报告 ·|恢复 ·/);
  assert.equal(app.$("review-draft"),null);
});
test("复盘可恢复 NFC 引文并定位仍使用组合字符的原段", async () => {
  const {app,state} = syncedReview();
  const decomposed = "Cafe\u0301 原段";
  const composed = "Café 原段";
  state.doc.body = "开头\n\n" + decomposed;
  await selectReview(app);
  await app.click("review-save");
  assert.equal(callsFor(app,"review_save")[0].sources[0].quote,composed);
  await app.click("review-build");
  assert.match(reviewText(app),/摘录报告 · 1 段/);
  await app.click("review-clear");
  await app.click("review-open");
  assert.ok(reviewText(app).includes(composed));
  await app.click("review-cite","0");
  assert.equal(app.$("dialog").querySelector(".review-focus .reader-text").textContent,decomposed);
});
for (const change of ["撤权","改稿","错段","过期"]) test("复盘恢复阻止" + change, async () => {
  const {app,state} = syncedReview();
  await selectReview(app);
  await app.click("review-save");
  state.remote.content.draft = "隐私草稿";
  if (change === "撤权") state.denied = true;
  if (change === "改稿") Object.assign(state.doc, { rev: 4, body: "开头\n\n改过了" });
  if (change === "错段") state.doc.body = "开头\n\n替代内容";
  if (change === "过期") state.item = {status:404,body:{error:"not_found"}};
  app.$("review-ref").value = "opaque";
  await app.click("review-resolve");
  assert.doesNotMatch(reviewText(app),/完整引用|隐私草稿|替代内容/);
  assert.equal(app.$("review-draft"),null);
});
test("未知连续性版本只允许本地摘录",async () => {
  const {app} = syncedReview("1");
  await selectReview(app);
  await app.click("review-build");
  assert.match(reviewText(app),/完整引用/);
  assert.equal(reviewControls(app,"review-save").length,0);
  assert.deepEqual(callsFor(app,"continuity_list"),[]);
});
test("打开原段后改稿清除阅读器与复盘缓存",async () => {
  const {app,state} = syncedReview();
  await selectReview(app);
  await app.click("review-save");
  await app.click("review-open");
  await app.click("review-cite","0");
  state.doc.rev++;
  await app.fire(app.document,"visibilitychange");
  assert.equal(app.$("dialog").open,false);
  assert.doesNotMatch(app.$("dialog").textContent + reviewText(app),/完整引用/);
});
test("并发改动保留仍获授权的本地草稿，另存为新会话",async () => {
  const {app,state} = syncedReview();
  await selectReview(app);
  await app.click("review-save");
  app.$("review-draft").value = "未保存";
  await app.fire(app.$("review-draft"),"input");
  state.remote.version++;
  await app.fire(app.document,"visibilitychange");
  assert.equal(app.$("review-draft").value,"未保存");
  await app.click("review-save");
  const [first,second] = callsFor(app,"review_save");
  assert.notEqual(first.target.id,second.target.id);
  assert.equal(second.baseVersion,0);
});

for (const change of ["已删除","改版","同版本改文","同版本换源","切号"]) test("点击原段前复核 " + change, async () => {
  const {app,state} = syncedReview();
  await selectReview(app);
  await app.click("review-save");
  await app.click("review-open");
  const reads = callsFor(app,"reader").length;
  const gets = callsFor(app,"review_get").length;
  if (change === "已删除") state.remote = {status:404,body:{}};
  if (change === "改版") state.remote.version++;
  if (change === "同版本改文") state.remote.content.title = "替换";
  if (change === "同版本换源") state.remote.sources[0].paragraph = 0;
  if (change === "切号") state.member = "B";
  await app.click("review-cite","0");
  assert.equal(callsFor(app,"review_get").length,gets + Number(change !== "切号"));
  assert.equal(callsFor(app,"reader").length,reads);
  assert.doesNotMatch(reviewText(app),/完整引用|恢复 ·/);
});
for (const expires of [undefined,100,"101",101.5]) test("拒绝接力期限 " + expires, async () => {
  const {app,state} = syncedReview();
  await selectReview(app);
  await app.click("review-save");
  state.expires = expires;
  app.$("review-ref").value = "opaque";
  await app.click("review-resolve");
  assert.doesNotMatch(reviewText(app),/完整引用|恢复 ·/);
});
test("接力到期立即关闭原段并清空会话", async () => {
  const {app,state} = syncedReview();
  await selectReview(app);
  await app.click("review-save");
  app.$("review-ref").value = "opaque";
  await app.click("review-resolve");
  await app.click("review-cite","0");
  assert.equal(app.$("dialog").open,true);
  state.now = 101000;
  await app.flushTimers();
  assert.equal(app.$("dialog").open,false);
  assert.doesNotMatch(app.$("dialog").textContent + reviewText(app),/完整引用|恢复 ·/);
});
test("接力读取会话途中到期不展示迟到响应", async () => {
  const {app,state} = syncedReview();
  await selectReview(app);
  await app.click("review-save");
  const original = state.remote;
  let finish;
  state.remote = new Promise(resolve => { finish = resolve; });
  app.$("review-ref").value = "opaque";
  await app.click("review-resolve");
  state.now = 101000;
  finish(original);
  await app.settle();
  assert.doesNotMatch(reviewText(app),/完整引用|恢复 ·/);
  assert.equal(app.$("review-draft"),null);
});
test("未打开会话也在返回前台时清理失效近期标题", async () => {
  const {app,state} = syncedReview();
  await selectReview(app);
  await app.click("review-save");
  await app.click("review-clear");
  assert.match(reviewText(app),/恢复 ·/);
  state.item = null;
  await app.fire(app.document,"visibilitychange");
  assert.doesNotMatch(reviewText(app),/恢复 ·/);
});

test("第15阶段：列表外的本人任务可按 ID 查询、复制并打开同 ID 成果", async () => {
  const id = "older-than-list";
  const job = stage15Job(id, "team", "done", "", ["status", "reader"]);
  const app = page(fixture(), (op, body) => {
    if (op === "capabilities") return stage15Caps("team");
    if (op === "jobs") return { items: [] };
    if (op === "status") return body.id === id ? job : { status: 403, body: { error: "access_denied" } };
    if (op === "reader") return readingItem("job", id, { body: "历史任务成果" });
  });
  await app.connect();
  await app.click("view", "jobs");
  const lookup = async value => {
    app.$("job-lookup-id").value = value;
    await app.fire(app.$("job-lookup"), "submit");
  };
  await lookup("other-member");
  assert.equal(app.$("dialog").open, false);
  assert.match(app.$("feedback").textContent, /任务不存在或不可访问/);
  await lookup(" " + id + " ");
  assert.deepEqual(callsFor(app, "status"), [{ id: "other-member" }, { id }]);
  await app.click("copy-job-id", id);
  assert.deepEqual(app.copied, [id]);
  await app.click("job-reader", id);
  assert.deepEqual(callsFor(app, "reader"), [{ kind: "job", id }]);
  assert.match(app.$("dialog").textContent, /历史任务成果/);
  await app.click("close");
  assert.equal(app.focus().id, "job-lookup-id");
  assert.deepEqual(app.calls.map(call => call.operation),
    ["capabilities", "subscription_inbox", "shelf", "jobs", "status", "status", "reader"]);
});

function personalReader(version = 1) {
  const item = readingItem("doc", "personal-doc", { rev: 9, version: 12 });
  const state = { member: "member-a", version: 3, fields: {}, item };
  const app = page(fixture(), (op, body) => {
    if (op === "capabilities") return { version: 1, subscriptionSources: true, service: "team", role: "member",
      workspace: "fixture-workspace", member: state.member, paired: false, continuity: { version, personal: true } };
    if (op === "shelf") return { items: [item], next: null };
    if (op === "reader") return item;
    if (op === "versions") return { [item.id]: item.rev };
    if (op === "personal_get") return state.load?.() ?? { version: state.version, fields: state.fields };
    if (op === "personal_patch") {
      if (state.writeError) return { status: state.writeError, body: { error: "fixture_error" } };
      assert.equal(body.baseVersion, state.version);
      for (const key of body.remove) delete state.fields[key];
      Object.assign(state.fields, body.set);
      return { version: ++state.version, confirmedAt: 100 };
    }
    if (op === "reading_save") return { version: ++item.version };
  });
  const open = async () => {
    await app.connect();
    await app.click("view", "shelf");
    await app.click("document", item.id);
  };
  const save = () => app.fire(app.$("reader-personal-form"), "submit");
  return { app, state, open, save };
}

test("第16阶段：个人状态独立版本，重试沿用请求，进度与标记仍走 reading_save", async () => {
  const { app, state, open, save } = personalReader();
  await open();
  const target = { kind: "doc", id: state.item.id };
  assert.deepEqual(callsFor(app, "personal_get"), [{ target }]);
  for (const flag of ["starred", "read", "later"]) app.$("reader-personal-" + flag).checked = true;
  app.$("reader-personal-tags").value = "论文\n待复查\n论文";
  app.$("reader-personal-remark").value = "<script>合成备注</script>";
  state.writeError = 503;
  await save();
  state.writeError = null;
  await save();
  const [first, retry] = callsFor(app, "personal_patch");
  assert.match(first.request, /^[0-9a-f-]{36}$/);
  assert.deepEqual(first, retry);
  assert.deepEqual(first, { target, sourceRev: 9, baseVersion: 3, request: first.request,
    set: { starred: true, read: true, later: true, tags: ["论文", "待复查"], remark: "<script>合成备注</script>" }, remove: [] });
  assert.equal(app.$("dialog").querySelector("script"), null);

  await app.click("reader-position", "1");
  await app.click("reader-mark", "1");
  const reading = callsFor(app, "reading_save");
  assert.ok(reading.length >= 1);
  assert.equal(reading[0].version, 12);
  assert.ok(reading.some(write => write.marks.some(mark => mark.paragraph === 1)));
  await app.click("close");
  await app.click("document", state.item.id);
  assert.equal(app.$("reader-personal-remark").value, "<script>合成备注</script>");
  app.$("reader-personal-tags").value = "";
  app.$("reader-personal-remark").value = "";
  await save();
  const clear = callsFor(app, "personal_patch").at(-1);
  assert.equal(clear.baseVersion, 4);
  assert.deepEqual(clear.set, {});
  assert.deepEqual(clear.remove, ["tags", "remark"]);
});

test("第16阶段：个人状态冲突回读最新值并保留本地修改，换号时拒绝写入", async () => {
  const { app, state, open, save } = personalReader();
  await open();
  app.$("reader-personal-remark").value = "过期的编辑";
  state.writeError = 409;
  state.version++;
  state.fields.remark = "另一端已保存";
  await save();
  assert.equal(app.$("reader-personal-remark").value, "过期的编辑");
  assert.match(app.$("reader-personal-conflicts").textContent, /另一端的备注：另一端已保存/);
  assert.match(app.$("reader-personal-status").textContent, /最新版/);
  assert.equal(callsFor(app, "personal_patch").length, 1);
  app.$("reader-personal-remark").value = "不应发送";
  state.member = "member-b";
  await save();
  assert.equal(callsFor(app, "personal_patch").length, 1);
  assert.equal(app.$("dialog").textContent, "");
});

async function editRemark(app, value) {
  app.$("reader-personal-remark").value = value;
  await app.fire(app.$("reader-personal-remark"), "input");
}

function warnsOnLeave(app) {
  const window = app.document.defaultView;
  const event = new window.Event("beforeunload", { cancelable: true });
  window.dispatchEvent(event);
  return event.defaultPrevented;
}

test("返回列表时自动保存个人状态", async () => {
  const { app, state, open } = personalReader();
  await open();
  assert.equal(warnsOnLeave(app), false);
  app.$("reader-personal-starred").checked = true;
  await editRemark(app, "返回前的备注");
  assert.equal(warnsOnLeave(app), true);
  await app.click("close");
  await app.settle();
  assert.equal(app.$("dialog").open, false);
  assert.equal(state.fields.starred, true);
  assert.equal(state.fields.remark, "返回前的备注");
  assert.equal(warnsOnLeave(app), false);
});

test("返回时保存失败会提示，再次返回可离开，重开恢复修改并列出另一端的改动", async () => {
  const { app, state, open, save } = personalReader();
  await open();
  await editRemark(app, "离线写的备注");
  state.writeError = 503;
  await app.click("close");
  assert.equal(app.$("dialog").open, true);
  assert.match(app.$("dialog").textContent, /尚未保存/);
  await app.click("close");
  assert.equal(app.$("dialog").open, false);
  assert.equal(warnsOnLeave(app), true);
  state.writeError = null;
  state.version++;
  state.fields = { remark: "另一端的备注", starred: true };
  await app.click("document", state.item.id);
  assert.equal(app.$("reader-personal-remark").value, "离线写的备注");
  assert.equal(app.$("reader-personal-starred").checked, true);
  assert.match(app.$("reader-personal-conflicts").textContent, /另一端的备注/);
  await save();
  assert.deepEqual(callsFor(app, "personal_patch").at(-1).set, { remark: "离线写的备注" });
  assert.equal(app.$("reader-personal-conflicts"), null);
  assert.equal(warnsOnLeave(app), false);
});

test("撤权后清除未保存的个人状态", async () => {
  const { app, state, open } = personalReader();
  await open();
  await editRemark(app, "撤权后应清空");
  state.writeError = 403;
  await app.click("close");
  assert.doesNotMatch(app.$("dialog").innerHTML, /撤权后应清空/);
  assert.equal(warnsOnLeave(app), false);
});

test("断网不退出登录，恢复后提示消失，会话失效仍立即清空", async () => {
  let mode;
  const app = page(fixture(), op => {
    if (op !== "capabilities") return;
    if (mode === "offline") throw new Error("fixture offline");
    if (mode) return { status: mode, body: { error: "fixture_error" } };
  });
  await app.connect();
  for (mode of ["offline", 408, 429, 503]) {
    await app.fire(app.document, "visibilitychange");
    assert.equal(app.$("workspace").hidden, false);
    assert.match(app.$("feedback").textContent, /连接中断/);
  }
  mode = null;
  await app.fire(app.document, "visibilitychange");
  assert.equal(app.$("feedback").textContent, "");
  mode = 401;
  await app.fire(app.document, "visibilitychange");
  assert.equal(app.$("workspace").hidden, true);
  assert.equal(app.$("main-list").textContent, "");
});

async function draftReview() {
  const fixture = syncedReview();
  await selectReview(fixture.app);
  await writeDraft(fixture.app, "未保存的草稿");
  return fixture;
}
async function writeDraft(app, value) {
  app.$("review-draft").value = value;
  await app.fire(app.$("review-draft"), "input");
}

test("复盘断网时保留选材和草稿，恢复后仍可保存", async () => {
  const { app, state } = await draftReview();
  const { doc } = state;
  const continuity = state.continuity;
  Object.defineProperty(state, "continuity", { configurable: true, get() { throw new Error("fixture offline"); } });
  await app.click("review-save");
  assert.equal(app.$("review-draft").value, "未保存的草稿");
  assert.match(reviewText(app), /完整引用/);
  assert.match(reviewText(app), /连接中断/);
  assert.equal(warnsOnLeave(app), true);
  Object.defineProperty(state, "continuity", { value: continuity });
  await app.click("review-save");
  assert.equal(callsFor(app, "review_save").at(-1).content.draft, "未保存的草稿");
  assert.equal(callsFor(app, "review_save").at(-1).sources[0].rev, doc.rev);
  assert.equal(warnsOnLeave(app), false);
});

test("增减选材保留标题和草稿", async () => {
  const { app } = await draftReview();
  await app.click("view", "shelf");
  await app.click("document", "example");
  await app.click("reader-pick", "0");
  await app.click("close");
  await openReview(app);
  assert.equal(app.$("review-draft").value, "未保存的草稿");
  await app.click("review-remove", "1");
  await app.click("review-remove", "0");
  assert.equal(app.$("review-draft").value, "未保存的草稿");
  assert.match(reviewText(app), /重新选材后可保存/);
});

test("清空选材和断开连接前确认未保存的草稿", async () => {
  const { app } = await draftReview();
  await app.click("review-clear");
  await app.fire(app.$("disconnect"), "click");
  assert.equal(app.$("review-draft").value, "未保存的草稿");
  assert.equal(app.$("workspace").hidden, false);
  app.confirmWith(() => true);
  await app.click("review-clear");
  assert.equal(app.$("review-draft"), null);
  assert.equal(warnsOnLeave(app), false);
});

test("来源改稿保留未保存的草稿，撤权则清除", async () => {
  for (const denied of [false, true]) {
    const { app, state } = await draftReview();
    if (denied) state.denied = true;
    else Object.assign(state.doc, { rev: 4, body: "开头\n\n改过了" });
    await app.click("review-build");
    assert.doesNotMatch(reviewText(app), /完整引用/);
    assert.equal(app.$("review-draft")?.value, denied ? undefined : "未保存的草稿");
  }
});

test("第16阶段：迟到的个人状态跨身份丢弃，未知连续性版本保持阅读", async () => {
  const { app, state, open } = personalReader();
  let respond;
  state.load = () => new Promise(resolve => { respond = resolve; });
  await open();
  state.member = "member-b";
  await app.fire(app.document, "visibilitychange");
  respond({ version: 3, fields: { remark: "前账号私有备注" } });
  await app.settle();
  assert.equal(app.$("dialog").textContent, "");
  const legacy = personalReader("1");
  await legacy.open();
  assert.deepEqual(callsFor(legacy.app, "personal_get"), []);
  assert.equal(legacy.app.$("reader-personal-form"), null);
  assert.match(legacy.app.$("dialog").textContent, /第一段/);
});

test("private import requires confirmation, preserves receipt on a lost response and clears on switch", async () => {
  const caps = { version:1, service:"team", role:"member", paired:false, member:"one", workspace:"w",
    subscriptionSources:true, reading:true, documentImport:true };
  let attempts = 0;
  const app = page(fixture(), (op, body) => {
    if (op === "capabilities") return caps;
    if (op === "shelf") return {items:[], next:""};
    if (op === "versions") return { [body.ids[0]]:attempts === 3 ? 2 : 1 };
    if (op === "put") {
      if (++attempts === 1) throw new Error("lost");
      return { id:body.id, rev:1 };
    }
  });
  await app.connect();
  await app.click("view","shelf");
  const file = app.$("import-file");
  // Hashing the file takes longer than one turn of the event loop.
  const submit = async () => {
    await app.fire(app.$("import-form"),"submit");
    await new Promise(resolve => setTimeout(resolve, 30));
  };
  assert.equal(app.$("import-panel").hidden, false);
  file.files = [{name:"资料.md",size:4,arrayBuffer:async () => Buffer.from("测试")}];
  await app.fire(file, "change");
  assert.equal(attempts, 0);
  await submit();
  await app.click("view","today");
  await app.fire(app.$("disconnect"),"click");
  await app.connect();
  await app.click("view","shelf");
  await app.fire(file, "change");
  await submit();
  const writes = callsFor(app,"put");
  assert.equal(writes.length,2);
  assert.deepEqual(writes[0],writes[1]);
  assert.equal(writes[0].base,0);
  assert.equal(writes[0].body,"测试");
  assert.equal(writes[0].title,"资料");
  await submit();
  assert.match(app.$("feedback").textContent,/已归档/);
  caps.member = "two";
  await submit();
  assert.equal(attempts,3);
  assert.equal(app.$("workspace").hidden,true);
});

test("legacy server cannot receive a private file", async () => {
  const app = page(fixture(), op => op === "capabilities" ?
    { version:1, service:"team", role:"member", paired:false, member:"one", workspace:"w", subscriptionSources:true } : undefined);
  await app.connect();
  await app.click("view","shelf");
  assert.equal(app.$("import-panel").hidden,true);
  await app.fire(app.$("import-form"),"submit");
  assert.deepEqual(callsFor(app,"put"),[]);
});

for (const service of ["team", "cloud"]) {
  test(`G5 ${service} 主会话：只有 404 unknown_operation 才回退，只读正文`, async () => {
    for (const [status, error] of [[403, "access_denied"], [403, "unknown_operation"],
      [404, "not_found"], [404, "unknown_operation"]]) {
      const target = { kind: "doc", id: "g5-doc" };
      const app = page({ ...reviewSnapshot, service }, op => {
        if (op === "capabilities") return { service, subscriptionSources: true, reading: true };
        if (op === "shelf") return { items: [{ ...target, title: "合成文档标题" }], next: null };
        if (op === "reader") return { status, body: { error } };
        if (op === "read") return { title: "只读标题", body: "旧接口合成正文", marks: [{ note: "不可展示的批注" }] };
      });
      await app.connect();
      await app.click("view", "shelf");
      await app.click("document", target.id);
      assert.deepEqual(callsFor(app, "reader"), [target]);
      const fallback = status === 404 && error === "unknown_operation";
      assert.deepEqual(callsFor(app, "read"), fallback ? [{ id: target.id }] : []);
      if (fallback) {
        assert.equal(app.$("dialog").querySelector("pre").textContent, "旧接口合成正文");
        assert.deepEqual(dialogActions(app), ["close"]);
        assert.doesNotMatch(app.$("dialog").textContent, /不可展示的批注/);
      } else {
        assert.match(app.$("dialog").textContent, /访问权限已撤销/);
        assert.doesNotMatch(app.document.body.textContent, /合成文档标题|旧接口合成正文/);
      }
      await app.click("close");
      assert.deepEqual(callsFor(app, "reading_save"), []);
    }
  });

  test(`G5 ${service} 主会话：复盘写入前重新检查能力并清空旧会话`, async () => {
    for (const [action, operation, continuity] of [
      ["review-save", "review_save", undefined],
      ["review-delete", "review_delete", { version: 1, recent: true, review: false, handoff: true }],
      ["review-issue", "handoff_issue", { version: 2, recent: true, review: true, handoff: true }]
    ]) {
      const { app, state } = syncedReview(1, service);
      await selectReview(app);
      app.$("review-draft").value = "仅在旧会话显示的草稿";
      await app.fire(app.$("review-draft"), "input");
      await app.click("review-save");
      app.confirmWith(() => true);
      state.continuity = continuity;
      const before = app.calls.length;
      await app.click(action);
      assert.deepEqual(app.calls.slice(before), [{ operation: "capabilities", body: {} }]);
      assert.equal(callsFor(app, operation).length, operation === "review_save" ? 1 : 0);
      assert.equal(app.$("review-draft"), null);
      assert.doesNotMatch(reviewText(app), /完整引用|仅在旧会话显示的草稿/);
      assert.equal(reviewControls(app, "review-save").length, 0);
    }
  });
}

test("G5 旧服务明确不支持 review 时停用当前连接的远端复盘", async () => {
  const { app, state } = syncedReview();
  await selectReview(app);
  await app.click("review-save");
  state.remote = { status: 404, body: { error: "unknown_operation" } };
  const before = app.calls.length;
  await app.click("review-build");
  assert.deepEqual(app.calls.slice(before).map(call => call.operation), ["review_get"]);
  assert.doesNotMatch(reviewText(app), /完整引用|恢复 ·/);
  assert.equal(reviewControls(app, "review-save").length, 0);
  await app.fire(app.document, "visibilitychange");
  assert.equal(reviewControls(app, "review-save").length, 0);
  assert.equal(reviewControls(app, "review-open").length, 0);

  await app.click("view", "shelf");
  await app.click("document", "example");
  await app.click("reader-pick", "1");
  await app.click("close");
  await openReview(app);
  assert.match(reviewText(app), /完整引用/);
  assert.equal(reviewControls(app, "review-save").length, 0);
  assert.deepEqual(callsFor(app, "read"), []);
});

test("G5 最近阅读在撤权或能力缺失后隐藏旧标题，迟到的活动列表无效", async () => {
  const target = { kind: "doc", id: "recent-doc" };
  const activity = { target, title: "旧续读标题", confirmedAt: 100 };
  let recent = true, versions = { [target.id]: 1 };
  let defer, resolveRecent;
  const app = page(reviewSnapshot, op => {
    if (op === "capabilities") return { version: 1, service: "team", role: "member", paired: false,
      workspace: "ws", member: "member", subscriptionSources: true, continuity: { version: 1, recent } };
    if (op === "continuity_list") {
      if (defer) return new Promise(resolve => { resolveRecent = resolve; });
      return { items: [activity] };
    }
    if (op === "shelf") return { items: [], next: null };
    if (op === "versions") return versions;
  });
  await app.connect();
  await app.click("view", "today");
  assert.match(reviewText(app), /旧续读标题/);
  versions = {};
  await app.fire(app.document, "visibilitychange");
  assert.deepEqual(callsFor(app, "versions"), [{ ids: [target.id] }]);
  assert.doesNotMatch(reviewText(app), /旧续读标题/);

  defer = true;
  await app.click("view", "today");
  recent = false;
  await app.fire(app.document, "visibilitychange");
  resolveRecent({ items: [{ ...activity, title: "迟到的旧标题" }] });
  await app.settle();
  recent = true;
  await app.fire(app.document, "visibilitychange");
  assert.equal(app.$("main-list").querySelector(".continuity-recent"), null);
});

test("G5 阅读能力消失时禁止回放待保存批注并移除草稿", async () => {
  const item = readingItem("doc", "g5-draft", { body: "不可再见的旧正文" });
  let reading = true;
  const app = page(reviewSnapshot, op => {
    if (op === "capabilities") return { subscriptionSources: true, reading };
    if (op === "shelf") return { items: [item], next: null };
    if (op === "reader") return item;
    if (op === "reading_save") throw Error("离线");
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", item.id);
  await app.click("reader-note", "0");
  await typeNote(app, "前次未确认的批注");
  await app.fire(app.$("reader-note-form"), "submit");
  assert.equal(app.$("dialog").querySelector("textarea[readonly]").value, "前次未确认的批注");
  reading = undefined;
  await app.click("reader-retry-save");
  assert.equal(callsFor(app, "reading_save").length, 1);
  assert.equal(app.$("workspace").hidden, true);
  assert.equal(app.$("dialog").innerHTML, "");
});

for (const deletionState of ["pending", "frozen"]) {
  test(`G5 Cloud 主会话：${deletionState} 清除旧内容且拒绝重新载入`, async () => {
    const item = readingItem("doc", "g5-account", { body: "旧账号的合成正文" });
    const snapshot = { ...fixture(), service: "cloud" };
    const caps = { version: 1, service: "cloud", role: "member", paired: false, workspace: "ws",
      member: "member", subscriptionSources: true, reading: true, accountSelfService: true, deletionState: "active" };
    const app = page(snapshot, op => {
      if (op === "capabilities") return caps;
      if (op === "shelf") return { items: [item], next: null };
      if (op === "reader") return item;
    });
    await app.connect();
    await app.click("view", "shelf");
    await app.click("document", item.id);
    assert.match(reviewText(app), /旧账号的合成正文/);
    caps.deletionState = deletionState;
    const before = app.calls.length;
    await app.fire(app.document, "visibilitychange");
    assert.equal(app.$("workspace").hidden, true);
    assert.doesNotMatch(app.document.body.textContent, /旧账号的合成正文/);
    assert.equal(app.$("dialog").innerHTML, "");
    await app.connect();
    assert.deepEqual(app.calls.slice(before).map(call => call.operation), ["capabilities", "capabilities"]);
  });
}

test("G5 旧任务能力在确认取消前消失时只保留状态查询", async () => {
  const id = "g5-cancel";
  const caps = stage15Caps("team");
  const job = { id, title: "合成任务", state: "queued", execution: execution(["cancel"]) };
  const app = page(fixture(), op => {
    if (op === "capabilities") return caps;
    if (op === "jobs") return { items: [job] };
    if (op === "status") return job;
  });
  await app.connect();
  await app.click("view", "jobs");
  await app.click("job", id);
  await app.click("cancel", id);
  delete caps.taskExecution;
  await app.click("confirm-cancel", id);
  assert.deepEqual(callsFor(app, "cancel"), []);
  await app.click("job", id);
  assert.deepEqual(dialogActions(app), ["copy-job-id", "close", "job"]);
});

test("G5 待保存草稿无法通过旧正文接口重新取得或提交", async () => {
  const item = readingItem("doc", "g5-legacy-draft", { body: "旧文稿" });
  let legacy = false;
  const app = page(reviewSnapshot, op => {
    if (op === "shelf") return { items: [item], next: null };
    if (op === "reader") return legacy ? { status: 404, body: { error: "unknown_operation" } } : item;
    if (op === "read") return item;
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", item.id);
  await app.click("reader-note", "0");
  await typeNote(app, "仅在访问已核验时可见的旧草稿");
  await app.click("close");
  legacy = true;
  await app.click("document", item.id);
  assert.match(reviewText(app), /无法校验待保存草稿/);
  assert.doesNotMatch(reviewText(app), /旧文稿|仅在访问已核验时可见的旧草稿/);
  assert.equal(app.$("dialog").querySelector("textarea"), null);
  assert.deepEqual(callsFor(app, "read"), []);
  assert.deepEqual(callsFor(app, "reading_save"), []);
});

test("G5 Team 旧身份快照禁止签发配对码，账号自助不适用", async () => {
  const caps = { version: 1, service: "team", role: "member", paired: false,
    workspace: "ws", member: "member", subscriptionSources: true, accountSelfService: false };
  const app = page(fixture(), op => {
    if (op === "capabilities") return caps;
    if (op === "devices") return { items: [] };
  });
  await app.connect();
  await app.click("view", "profile");
  delete caps.version;
  const before = app.calls.length;
  await app.click("device-pair");
  assert.deepEqual(app.calls.slice(before), [{ operation: "capabilities", body: {} }]);
  assert.equal(app.$("main-list").querySelector('[data-action="device-pair"]'), null);
  assert.equal(app.calls.some(call => call.operation.startsWith("account_")), false);
});

test("G5 订阅自动化缺失时禁止保存仅检查规则", async () => {
  const snapshot = fixture();
  snapshot.sources[0].automationRevision = 1;
  const caps = { service: "team", subscriptionSources: true, subscriptionAutomation: true };
  const app = page(snapshot, op => op === "capabilities" ? caps : undefined);
  await app.connect();
  await app.click("view", "sources");
  await app.click("source-more", snapshot.sources[0].id);
  await app.click("schedule", snapshot.sources[0].id);
  delete caps.subscriptionAutomation;
  app.$("schedule-form").querySelector("select").value = "1440";
  await app.fire(app.$("schedule-form"), "submit");
  assert.deepEqual(callsFor(app, "subscription_schedule"), []);
  assert.equal(app.$("dialog").open, false);
  assert.equal(app.$("main-list").querySelector("[data-interval], [data-interval-group]"), null);
});

test("G5 Cloud 写入收到 account_frozen 时立即清空页面且不再请求旧接口", async () => {
  const item = readingItem("doc", "g5-frozen-write", { title: "冻结前标题", body: "冻结前正文" });
  const app = page({ ...reviewSnapshot, service: "cloud" }, op => {
    if (op === "capabilities") return { service: "cloud", subscriptionSources: true, deletionState: "active" };
    if (op === "shelf") return { items: [item], next: null };
    if (op === "reader") return item;
    if (op === "reading_save") return { status: 403, body: { error: "account_frozen" } };
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", item.id);
  const before = app.calls.length;
  await app.click("reader-mark", "0");
  assert.deepEqual(app.calls.slice(before).map(call => call.operation), ["capabilities", "reading_save"]);
  assert.equal(app.$("workspace").hidden, true);
  assert.equal(app.$("dialog").innerHTML, "");
  assert.doesNotMatch(app.document.body.textContent, /冻结前标题|冻结前正文/);
});

test("import permission polling removes selected files immediately and restores the empty picker", async () => {
  const caps = {version:1,service:"team",workspace:"w",role:"member",member:"m",paired:false,
                reading:true,documentImport:true,subscriptionSources:true};
  const app = page(fixture(), op => op === "capabilities" ? caps : op === "shelf" ? {items:[],next:""} : undefined);
  await app.connect();
  await app.click("view","shelf");
  app.$("import-file").value = "private.md";
  for (const enabled of [false,true]) {
    caps.documentImport = enabled;
    await app.fire(app.document,"visibilitychange");
    assert.equal(app.$("import-panel").hidden,!enabled);
    assert.equal(app.$("import-file").value,"");
  }
  assert.deepEqual(callsFor(app,"put"),[]);
});

function publicFixture(overrides = {}) {
  const snapshot = { ...fixture(), service: "cloud" };
  const caps = { version: 1, subscriptionSources: true, service: "cloud", role: "member", paired: false, member: "me",
    workspace: "space", publicSources: true, publicManage: false, ...overrides };
  const source = { id: "p1", name: "公共来源", kind: "info", url: "https://fixture.invalid/feed", about: "<b>简介</b>", revision: 1,
    active: true, followed: false, checked: 1760000000, error: "" };
  const state = { snapshot, caps, source, posts: [], fail: null,
    item: { id: "x", source: "p1", sourceName: "公共来源", kind: "info", title: "<img src=x>条目", url: "https://fixture.invalid/x",
      video: "", at: 1760000000, document: "", job: "", waiting: false } };
  const respond = (op, body) => {
    const failure = state.fail?.(op, body);
    if (failure) return failure;
    if (op === "capabilities") return state.caps;
    if (op === "public_sources") return { sources: [source], suggestions: [], ...(state.caps.publicManage ? { review: [] } : {}) };
    if (op === "public_latest") return { items: source.followed || body.source ? [state.item] : [], next: null };
    if (op === "public_follow") { source.followed = body.follow; return { id: body.id, followed: body.follow }; }
    if (op === "public_collect") { snapshot.items.push({ ...snapshot.items.find(i => i.id === "news"), id: "x" }); return { item: "x" }; }
    if (op === "shelf") return { items: [{ kind: "doc", id: "d1", title: "我的剪藏", updated: 1 }, { kind: "job", id: "j", title: "节目", updated: 1 }], next: null };
    if (op === "publication_prepare") return { title: "我的剪藏", text: "正文 <script>x</script>", url: "https://fixture.invalid/a", notes: 2, images: 1, localPaths: false, rev: 4 };
    if (op === "publication_publish") {
      const post = { id: "post" + state.posts.length, created: 1760000000, withdrawn: 0, seq: state.posts.length + 1, ...body };
      state.posts.push(post);
      return post;
    }
    if (op === "publication_withdraw") { state.posts.find(p => p.id === body.id).withdrawn = 1760000001; return { id: body.id, withdrawn: 1760000001 }; }
    if (op === "publication_history") return { items: state.posts, next: null };
    if (op === "publication_list") return { items: state.posts.filter(p => !p.withdrawn), next: null };
  };
  return Object.assign(state, { app: page(snapshot, respond) });
}
const sent = (app, operation) => app.calls.filter(call => call.operation === operation).map(call => call.body);

test("公共订阅：关注、加入私人待处理、取消关注，无权限时没有入口", async () => {
  const state = publicFixture(), { app } = state;
  await app.connect();
  await app.click("view", "shelf");
  await app.click("view", "public");
  assert.equal(app.$("workspace-title").textContent, "公共订阅");
  assert.equal(app.$("main-list").querySelector("b"), null);
  await app.click("public-follow", "p1");
  assert.equal(app.$("main-list").querySelector("img"), null);
  assert.match(app.$("main-list").textContent, /条目/);
  await app.click("public-collect");
  assert.deepEqual(sent(app, "public_collect"), [{ source: "p1", id: "x" }]);
  assert.match(app.$("feedback").textContent, /确认计划后才会抓取/);
  assert.equal(sent(app, "subscription_start").length, 0);
  assert.ok(app.$("main-list").querySelector('[data-action="view"][data-value="inbox"]'));
  await app.click("public-unfollow", "p1");
  assert.match(app.$("feedback").textContent, /笔记保留/);

  state.caps = { ...state.caps, publicSources: false };
  await app.fire(app.document, "visibilitychange");
  assert.equal(app.$("workspace").hidden, false);
  assert.equal(app.$("workspace-title").textContent, "订阅工作台");
  await app.click("view", "shelf");
  assert.equal(app.document.querySelector('[data-value="square"]'), null);
});

test("推荐剪藏先预览再公开，回执丢失后沿用同一请求，可撤回", async () => {
  const state = publicFixture(), { app } = state;
  await app.connect();
  await app.click("view", "shelf");
  await app.click("view", "square");
  await app.click("compose-clip");
  assert.equal(app.$("dialog").querySelectorAll('[data-action="compose-choose"]').length, 1);
  await app.click("compose-choose", "d1");
  const form = () => app.$("compose-form");
  assert.match(app.$("dialog").textContent, /已去掉 2 处私人批注[\s\S]*1 处图片引用也已去掉/);
  form().querySelector('[name="nickname"]').value = "昵称";
  await app.fire(form(), "submit");
  assert.match(app.$("dialog").textContent, /先确认有权/);
  form().querySelector('[name="rights"]').checked = true;
  await app.fire(form(), "submit");
  assert.match(app.$("dialog").textContent, /所有成员[\s\S]*昵称[\s\S]*<script>x<\/script>/);
  assert.equal(app.$("dialog").querySelector("script"), null);
  assert.equal(sent(app, "publication_publish").length, 0);

  state.fail = op => op === "publication_publish" ? { status: 500, body: { error: "internal" } } : null;
  await app.click("compose-publish");
  assert.match(app.$("dialog").textContent, /没有收到结果/);
  assert.equal(app.$("dialog").querySelector('[data-action="compose-edit"]'), null);
  // Closing keeps the draft. Nothing is sent again without a new confirmation.
  await app.click("close");
  assert.match(app.$("main-list").textContent, /未发布的草稿/);
  assert.equal(sent(app, "publication_publish").length, 1);
  state.fail = null;
  await app.click("compose-resume");
  await app.click("compose-publish");
  const [first, second] = sent(app, "publication_publish");
  assert.deepEqual(second, first);
  assert.deepEqual(first.source, { id: "d1", rev: 4 });
  assert.equal(app.$("workspace-title").textContent, "我公开的");
  assert.doesNotMatch(app.$("main-list").textContent, /未发布的草稿/);

  await app.click("square-withdraw", "post0");
  assert.equal(sent(app, "publication_withdraw").length, 0);
  await app.click("square-withdraw-confirm", "post0");
  assert.match(app.$("main-list").textContent, /已撤回/);
  await app.click("view", "square");
  assert.match(app.$("main-list").textContent, /暂无内容/);
});

test("私人批注无法分离时不生成草稿，原文变化后需再次确认", async () => {
  const state = publicFixture(), { app } = state;
  await app.connect();
  await app.click("view", "profile");
  await app.click("view", "square");
  await app.click("compose-clip");
  state.fail = op => op === "publication_prepare" ? { status: 409, body: { error: "private_notes_unresolved" } } : null;
  await app.click("compose-choose", "d1");
  assert.match(app.$("dialog").textContent, /无法可靠分离/);
  assert.equal(app.$("compose-form"), null);
  state.fail = null;
  await app.click("compose-choose", "d1");
  app.$("compose-form").querySelector('[name="nickname"]').value = "昵称";
  app.$("compose-form").querySelector('[name="rights"]').checked = true;
  await app.fire(app.$("compose-form"), "submit");
  state.fail = (op, body) => op === "publication_publish" && body.source ? { status: 409, body: { error: "revision_conflict" } } : null;
  await app.click("compose-publish");
  assert.match(app.$("dialog").textContent, /没有发布/);
  assert.equal(state.posts.length, 0);
  await app.click("compose-publish");
  assert.equal(state.posts.length, 1);
});

test("只有自己的批注能从阅读器公开，断开后清空草稿", async () => {
  for (const owner of ["me", "other"]) {
    const state = publicFixture(), { app } = state;
    state.fail = op => op === "reader" ? { kind: "doc", id: "d1", rev: 1, version: 1, owner, title: "标题", section: "body", paragraph: 0,
      body: "链接: https://fixture.invalid/a\n\n第一段", summary: "", marks: [{ section: "body", paragraph: 1, note: "我的想法" }] } : null;
    await app.connect();
    await app.click("view", "shelf");
    await app.click("document", "d1");
    const control = app.$("dialog").querySelector('[data-action="compose-note"]');
    assert.equal(Boolean(control), owner === "me");
    if (!control) continue;
    await app.click("compose-note", "1");
    const value = name => app.$("compose-form").querySelector(`[name="${name}"]`).value;
    assert.equal(value("text"), "> 第一段\n\n我的想法");
    assert.equal(value("url"), "https://fixture.invalid/a");
    app.confirmWith(() => true);
    await app.click("close");
    await app.fire(app.$("disconnect"), "click");
    await app.connect();
    await app.click("view", "shelf");
    await app.click("view", "square");
    assert.doesNotMatch(app.$("main-list").textContent, /未发布的草稿/);
  }
});

test("管理员处理目录和下架，普通成员看不到管理操作", async () => {
  const member = publicFixture();
  await member.app.connect();
  await member.app.click("view", "shelf");
  await member.app.click("view", "public");
  for (const action of ["public-add", "public-edit", "public-remove"]) {
    assert.equal(member.app.document.querySelector(`[data-action="${action}"]`), null);
  }
  const state = publicFixture({ role: "owner", publicManage: true }), { app } = state;
  state.posts.push({ id: "post", kind: "clip", title: "t", text: "x", nickname: "n", created: 1, withdrawn: 0, seq: 1 });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("view", "public");
  await app.click("public-remove", "p1");
  await app.click("public-remove-confirm", "p1");
  assert.deepEqual(sent(app, "public_source_remove"), [{ id: "p1", revision: 1 }]);
  await app.click("view", "square");
  await app.click("square-hide", "post");
  await app.click("square-hide-confirm", "post");
  assert.deepEqual(sent(app, "publication_hide"), [{ id: "post", hidden: true, confirm: true }]);
  await app.click("square-hidden");
  assert.deepEqual(sent(app, "publication_list").at(-1), { hidden: true });
});

test("图片默认随正文公开，可以取消勾选，并预览处理后的版本", async () => {
  const state = publicFixture({ publicationPictures: true }), { app } = state;
  state.fail = (op, body) => {
    if (op === "publication_prepare") return { title: "剪藏", text: "正文", url: "", notes: 0, images: 2, localPaths: false, rev: 4,
      pictures: [{ name: "<b>a.png", type: "image/png", bytes: 3 }, { name: "bad.jpg", type: "image/jpeg", bytes: 3 }] };
    if (op === "publication_picture") return body.name === "bad.jpg" ? { status: 415, body: { error: "unsupported_picture" } } :
      { type: "image/png", data: "YWJj" };
    return null;
  };
  await app.connect();
  await app.click("view", "shelf");
  await app.click("view", "square");
  await app.click("compose-clip");
  await app.click("compose-choose", "d1");
  const form = app.$("compose-form");
  const boxes = [...form.querySelectorAll('[name="picture"]')];
  assert.deepEqual(boxes.map(box => [Boolean(box.checked), box.disabled]), [[true, false], [false, true]]);
  assert.equal(form.querySelector("b"), null);
  form.querySelector('[name="nickname"]').value = "昵称";
  form.querySelector('[name="rights"]').checked = true;
  await app.fire(form, "submit");
  assert.match(app.$("dialog").textContent, /含下面 1 张图片/);
  assert.equal(app.$("dialog").querySelectorAll(".public-pictures img").length, 1);
  await app.click("compose-publish");
  const [body] = sent(app, "publication_publish");
  assert.deepEqual([body.pictures, body.source], [["<b>a.png"], { id: "d1", rev: 4 }]);
  assert.equal(app.blobs.size, 0);

  state.posts[0].pictures = 1;
  await app.click("view", "square");
  assert.equal(app.$("main-list").querySelector(".public-pictures"), null);
  await app.click("square-pictures", "post0");
  assert.deepEqual(sent(app, "publication_picture").at(-1), { id: "post0", position: 0 });
  assert.equal(app.$("main-list").querySelectorAll(".public-pictures img").length, 1);
  await app.fire(app.$("disconnect"), "click");
  assert.equal(app.blobs.size, 0);
});

test("公开的图片留在正文原位，取消的图片连同位置一起去掉", async () => {
  const state = publicFixture({ publicationPictures: true, publicationLayout: true }), { app } = state;
  const names = ["a.png", "b.png", "c.png"];
  state.fail = op => op === "publication_prepare" ? { title: "剪藏", text: "一\n\n［图片 1］\n\n二\n\n［图片 2］\n\n三", url: "", notes: 0,
    images: 2, localPaths: false, rev: 4, pictures: names.map(name => ({ name, type: "image/png", bytes: 3 })) } :
    op === "publication_picture" ? { type: "image/png", data: "YWJj" } : null;
  await app.connect();
  await app.click("view", "shelf");
  await app.click("view", "square");
  await app.click("compose-clip");
  await app.click("compose-choose", "d1");
  assert.deepEqual(sent(app, "publication_prepare"), [{ id: "d1", placed: true }]);
  const form = app.$("compose-form");
  const boxes = [...form.querySelectorAll('[name="picture"]')];
  // 正文没有引用的图片不默认勾选，例如只在私人批注里出现的。
  assert.deepEqual(boxes.map(box => Boolean(box.checked)), [true, true, false]);
  assert.match(form.querySelector('[data-picture="2"]').textContent, /正文没有引用/);
  assert.doesNotMatch(form.querySelector('[data-picture="1"]').textContent, /正文没有引用/);
  boxes[2].checked = true;
  await app.fire(boxes[2], "change");
  boxes[0].checked = false;
  await app.fire(boxes[0], "change");
  form.querySelector('[name="nickname"]').value = "昵称";
  form.querySelector('[name="rights"]').checked = true;
  await app.fire(form, "submit");
  assert.equal(app.$("dialog").querySelectorAll(".public-text img").length, 1);
  assert.equal(app.$("dialog").querySelectorAll(".public-pictures img").length, 1);
  await app.click("compose-publish");
  const [body] = sent(app, "publication_publish");
  assert.deepEqual([body.pictures, body.text], [["b.png", "c.png"], "一\n\n二\n\n［图片 1］\n\n三"]);
  state.posts[0].pictures = 2;
  await app.click("view", "square");
  await app.click("square-pictures", "post0");
  assert.equal(app.$("main-list").querySelectorAll(".public-text img").length, 1);
});

test("读取整篇副本的时限按附件上限放宽，其他请求不变", async t => {
  const limits = [], state = publicFixture({ reading: true }), { app } = state;
  const timeout = AbortSignal.timeout.bind(AbortSignal);
  t.mock.method(AbortSignal, "timeout", value => { limits.push(value); return timeout(value); });
  state.fail = op => op === "reader" ? { kind: "doc", id: "d1", rev: 3, version: 1, owner: "me", title: "标题", section: "body", paragraph: 0,
    body: "![图](<attachments/a.png>)", summary: "", marks: [] } : op === "read" ? { id: "d1", rev: 3, body: "", attachments: [] } : null;
  await app.connect();
  await app.click("view", "shelf");
  assert.ok(limits.every(value => value === 30000));
  await app.click("document", "d1");
  await new Promise(resolve => setTimeout(resolve, 20));
  assert.ok(sent(app, "read").length && Math.max(...limits) >= 30000 + 10 * 1024 * 1024 * 4 / 3 / 100);
});

test("正文只有图片时，取消全部图片后不能预览，原文改动后回到编辑", async () => {
  const state = publicFixture({ publicationPictures: true, publicationLayout: true }), { app } = state;
  state.fail = op => op === "publication_prepare" ? { title: "剪藏", text: "［图片 1］", url: "", notes: 0, images: 1, localPaths: false, rev: 4,
    pictures: [{ name: "a.png", type: "image/png", bytes: 3 }] } : op === "publication_picture" ? { type: "image/png", data: "YWJj" } :
    op === "publication_publish" ? { status: 409, body: { error: "revision_conflict" } } : null;
  await app.connect();
  await app.click("view", "shelf");
  await app.click("view", "square");
  await app.click("compose-clip");
  await app.click("compose-choose", "d1");
  const form = app.$("compose-form"), box = form.querySelector('[name="picture"]');
  form.querySelector('[name="nickname"]').value = "昵称";
  form.querySelector('[name="rights"]').checked = true;
  box.checked = false;
  await app.fire(box, "change");
  await app.fire(form, "submit");
  assert.ok(app.$("compose-form"));
  assert.match(app.$("dialog").querySelector("[data-dialog-feedback]").textContent, /正文/);
  box.checked = true;
  await app.fire(box, "change");
  await app.fire(form, "submit");
  assert.equal(app.$("compose-form"), null);
  await app.click("compose-publish");
  assert.ok(app.$("compose-form"));
  assert.match(app.$("dialog").querySelector("[data-dialog-feedback]").textContent, /原文在预览后有修改/);
});

test("私人阅读里，图片显示在正文原位，关闭后释放", async () => {
  const state = publicFixture({ reading: true }), { app } = state;
  const text = "看 ![图](<attachments/a%25.png>) 和 ![](<attachments/没有.png>)";
  state.fail = op => op === "reader" ? { kind: "doc", id: "d1", rev: 3, version: 1, owner: "me", title: "标题", section: "body", paragraph: 0,
    body: text, summary: "", marks: [] } : op === "read" ? { id: "d1", rev: 3, body: text, attachments: [{ name: "a%.png", data: "YWJj", sha256: "x" }] } : null;
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "d1");
  await new Promise(resolve => setTimeout(resolve, 20));
  assert.equal(app.$("reader-scroll").querySelectorAll(".reader-text img").length, 1);
  assert.match(app.$("reader-scroll").textContent, /［图片：没有.png］/);
  assert.equal(app.blobs.size, 1);
  await app.fire(app.$("disconnect"), "click");
  assert.equal(app.blobs.size, 0);
});

test("公开划线：人数默认不参与，批注显示在对应段落，公开时带上位置", async () => {
  const state = publicFixture({ publicMarks: true }), { app } = state;
  let counting = false;
  state.fail = (op, body) => {
    if (op === "reader") return { kind: "doc", id: "d1", rev: 3, version: 1, owner: "me", title: "标题", section: "body", paragraph: 0,
      body: "链接: https://fixture.invalid/a\n\n第一段[^note-1]\n\n第二段", summary: "", marks: [{ section: "body", paragraph: 1, note: "" }] };
    if (op === "public_count") counting = body.count;
    if (["public_marks", "public_count"].includes(op)) return { listed: true, counting, counts: [{ paragraph: 1, count: 3 }], notes: [
      { id: "n1", text: "> 第一段\n\n<img src=x>看法", nickname: "甲", created: 1760000000, paragraph: 1, mine: false },
      { id: "n2", text: "> 旧段落\n\n旧看法", nickname: "乙", created: 1760000000, paragraph: null, mine: false }] };
    if (op === "publication_prepare") return { title: "标题", quote: "第一段", url: "https://fixture.invalid/a", listed: true };
    return null;
  };
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "d1");
  const beside = app.$("dialog").querySelector('[data-beside="1"]');
  assert.match(beside.textContent, /3 人划过[\s\S]*看法[\s\S]*甲/);
  assert.doesNotMatch(beside.textContent, /> 第一段/);
  assert.equal(beside.querySelector("img"), null);
  assert.match(app.$("reader-public").textContent, /我未参与人数统计[\s\S]*未能对应到段落的公开批注 · 1[\s\S]*旧段落/);
  assert.equal(sent(app, "public_count").length, 0);
  await app.click("reader-public-count");
  assert.deepEqual(sent(app, "public_count"), [{ kind: "doc", id: "d1", count: true }]);
  assert.match(app.$("reader-public").textContent, /我已参与人数统计/);

  await app.click("compose-note", "1");
  const form = app.$("compose-form");
  assert.equal(form.querySelector('[name="text"]').value, "> 第一段");
  assert.match(form.textContent, /这一段旁边/);
  form.querySelector('[name="nickname"]').value = "昵称";
  form.querySelector('[name="rights"]').checked = true;
  await app.fire(form, "submit");
  await app.click("compose-publish");
  assert.deepEqual(sent(app, "publication_publish")[0].anchor, { kind: "doc", id: "d1", rev: 3, paragraph: 1 });
});

test("别人分享的文章不读取公开划线", async () => {
  const state = publicFixture({ publicMarks: true }), { app } = state;
  state.fail = op => op === "reader" ? { kind: "doc", id: "d1", rev: 1, version: 1, owner: "other", title: "标题", section: "body",
    paragraph: 0, body: "第一段", summary: "", marks: [] } : null;
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "d1");
  assert.equal(sent(app, "public_marks").length, 0);
  assert.equal(app.$("reader-public").innerHTML, "");
});

test("文章移出公共目录后仍可退出人数统计", async () => {
  const state = publicFixture({ publicMarks: true }), { app } = state;
  let counting = true;
  state.fail = (op, body) => {
    if (op === "reader") return { kind: "doc", id: "d1", rev: 1, version: 1, owner: "me", title: "标题", section: "body", paragraph: 0,
      body: "第一段", summary: "", marks: [] };
    if (op === "public_count") counting = body.count;
    return ["public_marks", "public_count"].includes(op) ? { listed: false, counting, counts: [], notes: [] } : null;
  };
  await app.connect();
  await app.click("view", "shelf");
  await app.click("document", "d1");
  await app.click("reader-public-count", "off");
  assert.deepEqual(sent(app, "public_count"), [{ kind: "doc", id: "d1", count: false }]);
  assert.equal(app.$("reader-public").innerHTML, "");
});

const researcher = { subscriptionSources: true, service: "team", member: "m1", role: "member", paired: false, version: 1,
  investment: { version: 1, projects: true, participants: true, tracking: true } };
const sampleThesis = { type: "thesis", id: "t1", rev: 1, at: 1797926400, author: "m2", seq: 2, data: { statement: "<b>毛利率</b>稳定", status: "pending", owner: "m1" } };
const sampleProject = (records = [sampleThesis]) => ({
  project: { id: "p1", kind: "enterprise", state: "active", lead: "m1", rev: 2, seq: 1, created: 1, updated: 1, access: "lead", readonly: false,
    data: { name: "封装产线", timezone: "Asia/Shanghai" } },
  records, next: null, members: [{ member: "m1", name: "", access: "lead", duties: [], active: true }], materials: [], tracks: [], updates: [],
  mark: { seen: 0, confirmed: 0, hidden: {} }, conditions: {}, sources: {}, today: "2026-12-22", due: [], blocking: [], locked: []
});
const researchPage = (answer = () => null) => page(fixture(), (op, body) => op === "capabilities" ? researcher : answer(op, body) ??
  (op === "investment_list" ? { items: body.state === "archived" ? [] : [sampleProject().project], next: null }
    : op === "investment_get" ? sampleProject(body.since ? [] : undefined) : null));

test("服务没有研究项目能力时不显示入口", async () => {
  for (const investment of [undefined, { version: 2, projects: true }, { version: 1, projects: false }]) {
    const app = page(fixture(), op => op === "capabilities" ? { ...researcher, investment } : null);
    await app.connect();
    assert.equal(app.document.querySelector('[data-value="research"]').hidden, true);
    assert.ok(!app.calls.some(call => call.operation.startsWith("investment_")));
  }
});

test("研究项目：内容转义，保存被拒绝时保留表单和会话，重试沿用请求号", async () => {
  let replies = [{ status: 403, body: { error: "not_responsible" } }, { status: 503, body: { error: "busy" } }];
  const app = researchPage(op => op === "investment_write" ? replies.shift() ?? { id: "p1", rev: 3, records: [], signals: [] } : null);
  await app.connect();
  await app.click("view", "research");
  await app.click("inv-open", "p1");
  assert.equal(app.$("workspace-title").textContent, "封装产线");
  await app.click("inv-tab", "judgement");
  assert.equal(app.$("main-list").querySelector("b"), null);
  assert.match(app.$("main-list").textContent, /<b>毛利率<\/b>稳定/);
  await app.click("inv-edit", "thesis:t1");
  app.document.querySelector('#inv-form [name="reason"]').value = "数据改善";
  await app.fire(app.$("inv-form"), "submit");
  assert.match(app.$("dialog").textContent, /责任人能做这个修改/);
  assert.equal(app.$("workspace").hidden, false);
  await app.fire(app.$("inv-form"), "submit");
  assert.match(app.$("dialog").textContent, /内容还在/);
  await app.fire(app.$("inv-form"), "submit");
  const writes = app.calls.filter(call => call.operation === "investment_write").map(call => call.body);
  assert.equal(writes.length, 3);
  assert.equal(new Set(writes.map(body => body.request)).size, 1);
  assert.equal(writes[0].changes[0].data.reason, "数据改善");
  assert.equal(app.$("dialog").open, false);
});

test("研究项目：竞争与行业分析的日记不出现买卖", async () => {
  const kind = { project: { ...sampleProject().project, kind: "competition" } };
  const app = researchPage((op, body) => op === "investment_get" ? { ...sampleProject(), ...kind } : op === "investment_write" ? { id: body.id, rev: 9, records: [], signals: [] } : null);
  await app.connect();
  await app.click("view", "research");
  await app.click("inv-create");
  const field = name => app.document.querySelector(`#inv-form [name="${name}"]`);
  for (const [topic, expected] of [["竞争分析", "competition"], ["产业研究", "competition"], ["尽职调查", "enterprise"], ["公司研究", "security"]]) {
    field("topic").value = topic;
    await app.fire(field("topic"), "input");
    assert.equal(field("kind").value, expected);
  }
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "reports");
  assert.match(app.$("main-list").textContent, /研究日记/);
  await app.click("inv-new", "decision|diary");
  assert.deepEqual([...field("action").options].map(item => item.textContent), ["继续跟踪", "调整判断", "建议应对"]);
  field("reason").value = "对手降价 8%";
  await app.fire(app.$("inv-form"), "submit");
  assert.equal(app.calls.find(call => call.operation === "investment_write").body.changes[0].data.action, "track");
});

test("研究类型的问题模板和契约一致", () => {
  const context = vm.createContext({ console, document: parseHTML(html).document, window: {} });
  vm.runInContext(research, context);
  const { templates } = context.createInvestment({ $: () => null });
  const contract = JSON.parse(fs.readFileSync(path.join(__dirname, "../../contracts/schemas/investment/questions.json"), "utf8"));
  assert.deepEqual(JSON.parse(JSON.stringify(templates)), contract.topics);
});

test("研究项目：失去参与资格后清除内容", async () => {
  let removed = false;
  const app = researchPage(op => removed && op.startsWith("investment_") ? op === "investment_list" ? { items: [], next: null } : { status: 404, body: { error: "not_found" } } : null);
  await app.connect();
  await app.click("view", "research");
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "judgement");
  removed = true;
  await app.click("inv-edit", "thesis:t1");
  await app.fire(app.$("inv-form"), "submit");
  assert.equal(app.$("dialog").open, false);
  assert.doesNotMatch(app.document.querySelector("main").textContent, /封装产线|毛利率/);
  assert.match(app.$("feedback").textContent, /不在这个项目里/);
});

test("研究项目：材料撤回后数值保留并注明出处，无权查看的数值不显示，确认失效的条件有提示", async () => {
  const at = 1797926400, item = (type, id, rev, seq, data) => ({ type, id, rev, at, author: "m1", seq, data });
  const figure = value => ({ metric: "gm", kind: "actual", value, confirmed: true, period: { type: "quarter", year: 2026, n: 3, end: "2026-09-30" } });
  const position = { section: "body", paragraph: 0 };
  const records = [
    item("metric", "gm", 1, 2, { name: "毛利率", unit: "%", scope: "consolidated", span: "single" }),
    item("observation", "o1", 1, 3, figure("38.77")), item("observation", "o1", 2, 4, { ...figure("38.66"), correction: "录错" }),
    item("evidence", "e1", 1, 5, { material: "m1", position, nature: "third" }),
    item("link", "l1", 1, 6, { evidence: "e1", target: { type: "observation", id: "o1" }, relation: "supports" }),
    item("suggestion", "g1", 1, 7, { material: "m1", position, state: "pending", model: "fixture", proposal: { type: "observation", ...figure("38.55"), confirmed: undefined, kind: undefined } }),
    item("condition", "c1", 1, 8, { text: "两家客户完成验收", kind: "count", purpose: "prerequisite", owner: "m1", blocking: true, met: true, metReason: "已核对", rule: { needed: 2 } })
  ];
  let withdrawn = 0, restricted = false;
  const app = researchPage(op => op === "investment_get" ? { ...sampleProject(records),
    materials: [{ id: "m1", owner: "m1", title: "公告", kind: "manual", withdrawn, readable: !withdrawn, ...(withdrawn ? { excerpts: { e1: "假设降价持续，<b>毛利率</b>为 38.66%。" } } : {}), added: at, model: "none", export: false, published: "", origin: "" }],
    locked: restricted ? ["o1"] : [], restricted,
    conditions: { c1: { outcome: "ready", fulfilled: !withdrawn, window: [], subjects: [] } } } : null);
  await app.connect();
  const history = async () => { await app.click("inv-history", ""); return app.$("dialog").textContent; };
  await app.click("view", "research");
  await app.click("inv-open", "p1");
  assert.match(await history(), /38\.77.*38\.66|38\.66.*38\.77/s);
  const reopen = async () => {
    app.$("dialog").close();
    await app.click("inv-list");
    await app.click("inv-open", "p1");
    return history();
  };
  withdrawn = at;
  let text = await reopen();
  assert.match(text, /38\.77.*38\.66|38\.66.*38\.77/s);
  // A figure that a model only proposed was never taken over.
  assert.doesNotMatch(text, /38\.55/);
  app.$("dialog").close();
  await app.click("inv-tab", "metrics");
  assert.match(app.$("main-list").textContent, /38\.66%[^]*公告（原文已撤回）/);
  assert.equal(app.document.querySelector('[data-action="inv-quote"]'), null);
  await app.click("inv-excerpt", "e1");
  assert.match(app.$("dialog").textContent, /公告[^]*撤回，只保留这一段[^]*假设降价持续，<b>毛利率<\/b>为/);
  app.$("dialog").close();
  await app.click("inv-edit", "observation:o1");
  assert.equal(app.document.querySelector('#inv-form [name="value"]').value, "38.66");
  restricted = true;
  text = await reopen();
  assert.doesNotMatch(text, /38\.\d/);
  assert.match(text, /依据的材料你无权查看/);
  app.$("dialog").close();
  await app.click("inv-tab", "judgement");
  assert.match(app.$("main-list").textContent, /需重新确认/);
  await app.click("inv-tab", "metrics");
  await app.click("inv-edit", "observation:o1");
  assert.equal(app.document.querySelector('#inv-form [name="value"]').value, "");
});

test("研究项目：材料按分类筛选，可以修改分类，旧服务不显示", async () => {
  const base = { owner: "m1", kind: "manual", withdrawn: 0, readable: true, added: 1797926400, model: "none", export: false, published: "", origin: "" };
  for (const categories of [true, false]) {
    const app = page(fixture(), (op, body) => op === "capabilities" ? { ...researcher, investment: { ...researcher.investment, categories } }
      : op === "investment_material_save" ? { id: "p1", rev: 3 }
        : op === "investment_get" ? { ...sampleProject([]), materials: [{ ...base, id: "m1", title: "三季报", category: "disclosure" }, { ...base, id: "m2", title: "随手记" }] }
          : op === "investment_list" ? { items: body.state === "archived" ? [] : [sampleProject().project], next: null } : null);
    await app.connect();
    await app.click("view", "research");
    await app.click("inv-open", "p1");
    await app.click("inv-tab", "judgement");
    const shown = () => app.$("main-list").textContent;
    assert.match(shown(), /公告与财报 1[^]*未分类 1/);
    await app.click("inv-category", "disclosure");
    assert.match(shown(), /三季报/);
    assert.doesNotMatch(shown(), /随手记/);
    await app.click("inv-category", "");
    assert.match(shown(), /随手记/);
    assert.doesNotMatch(shown(), /三季报/);
    await app.click("inv-permission", "m2");
    const control = app.document.querySelector('#inv-form [name="category"]');
    assert.equal(Boolean(control), categories);
    if (control) control.value = "news";
    await app.fire(app.$("inv-form"), "submit");
    assert.equal(app.calls.filter(call => call.operation === "investment_material_save").at(-1).body.category, categories ? "news" : undefined);
  }
});

test("研究项目：撤回前列出保留的段落，可以选择不保留", async () => {
  const app = researchPage((op, body) => op === "investment_material_withdraw"
    ? body.confirm ? { confirmed: true } : { confirmed: false, evidence: 2, observations: 1, reports: 0, excerpts: { e1: "假设降价持续。" } }
    : op === "investment_get" ? { ...sampleProject([]), materials: [{ id: "m1", owner: "m1", title: "公告", kind: "manual", withdrawn: 0, readable: true, added: 1797926400, model: "none", export: false, published: "", origin: "" }] } : null);
  await app.connect();
  await app.click("view", "research");
  await app.click("inv-open", "p1");
  for (const keep of [true, false]) {
    await app.click("inv-tab", "judgement");
    await app.click("inv-withdraw", "m1");
    assert.match(app.$("dialog").textContent, /假设降价持续。[^]*有 1 条证据没有可以保留的段落/);
    app.document.querySelector('#inv-form [name="excerpts"]').checked = keep;
    await app.fire(app.$("inv-form"), "submit");
    assert.equal(app.calls.filter(call => call.operation === "investment_material_withdraw").at(-1).body.excerpts, keep);
  }
});

// Reviews and committee memos

const reviewing = { ...researcher, investment: { ...researcher.investment, analysis: true, review: true } };
test("研究项目：保存成功但没读到最新内容时，不让人再保存一次", async () => {
  let written = false;
  const app = researchPage(op => {
    if (op === "investment_write") { written = true; return { id: "p1", rev: 3, records: [], signals: [] }; }
    return written && op === "investment_get" ? { status: 503, body: { error: "busy" } } : null;
  });
  await app.connect();
  await app.click("view", "research");
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "judgement");
  await app.click("inv-edit", "thesis:t1");
  app.document.querySelector('#inv-form [name="reason"]').value = "数据改善";
  await app.fire(app.$("inv-form"), "submit");
  assert.equal(app.$("dialog").open, false);
  assert.match(app.$("feedback").textContent, /已保存，但没有读到最新内容/);
  assert.doesNotMatch(app.$("feedback").textContent, /内容还在/);
});

test("研究项目：版本冲突后读不到最新内容时，仍然说明原因并保留表单", async () => {
  let refused = false;
  const app = researchPage(op => {
    if (op === "investment_write") { refused = true; return { status: 409, body: { error: "revision_conflict" } }; }
    return refused && op === "investment_get" ? { status: 503, body: { error: "busy" } } : null;
  });
  await app.connect();
  await app.click("view", "research");
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "judgement");
  await app.click("inv-edit", "thesis:t1");
  app.document.querySelector('#inv-form [name="reason"]').value = "数据改善";
  await app.fire(app.$("inv-form"), "submit");
  assert.equal(app.document.querySelector('#inv-form [name="reason"]').value, "数据改善");
  assert.notEqual(app.$("dialog").querySelector("[data-dialog-feedback]").textContent, "");
});

test("加入研究项目：没有可编辑的项目或读取失败时，阅读器照常可用", async () => {
  for (const [list, expected] of [[{ items: [], next: null }, /还没有可以编辑/], [{ status: 503, body: { error: "busy" } }, /连接中断/]]) {
    const state = publicFixture(), { app } = state;
    state.fail = op => op === "capabilities" ? { ...state.caps, investment: researcher.investment }
      : op === "investment_list" ? list
      : op === "reader" ? { kind: "doc", id: "d1", rev: 1, version: 1, owner: "me", title: "标题", section: "body", paragraph: 0, body: "第一段\n\n第二段", summary: "", marks: [] } : null;
    await app.connect();
    await app.click("view", "shelf");
    await app.click("document", "d1");
    await app.click("reader-project", "1");
    assert.match(app.$("dialog").textContent, expected);
    await app.click("reader-note", "1");
    assert.ok(app.$("reader-note"));
  }
});

const noted = (type, id, data, author = "m1", rev = 1, seq = 5) => ({ type, id, rev, at: 1797926400, author, seq, data });
const sampleRound = noted("round", "r1", { question: "风险能不能<b>承受</b>？", materials: ["x9"], due: "2026-12-30", timezone: "Asia/Shanghai",
  reviewers: [{ member: "m1", role: "finance" }, { member: "m2", role: "risk" }] });
const objection = noted("opinion", "o2", { round: "r1", state: "submitted", role: "risk", stance: "oppose",
  points: [{ kind: "failure", text: "订单可能不来。\n产线会<i>闲置</i>。", evidence: ["e1"] }, { kind: "question", text: "补贴能到位吗？" }] }, "m2");
const cited = noted("evidence", "e1", { material: "m1", position: { section: "body", paragraph: 0 }, nature: "disclosed" });
const sealedState = { r1: { state: "sealed", submitted: 1, total: 2 } };
const reviewProject = (more = {}) => ({ ...sampleProject([sampleRound, cited]), today: "2026-12-22", view: "v1", restricted: false, reviews: sealedState, memos: {},
  members: [{ member: "m1", name: "", access: "lead", duties: [], active: true }, { member: "m2", name: "周明", access: "edit", duties: [], active: true }],
  materials: [{ id: "m1", owner: "m1", title: "公告", kind: "document", withdrawn: 0, readable: true, added: 1797926400, model: "none", export: false, published: "", origin: "" }], ...more });
async function reviewPage(answer = () => null, capabilities = reviewing) {
  const app = page(fixture(), (op, body) => op === "capabilities" ? capabilities : answer(op, body)
    ?? (op === "investment_list" ? { items: body.state === "archived" ? [] : [sampleProject().project], next: null } : op === "investment_get" ? reviewProject()
      : op === "investment_write" ? { id: "p1", rev: 3, records: [], signals: [] } : null));
  await app.connect();
  await app.click("view", "research");
  return app;
}
const sentChange = app => app.calls.filter(call => call.operation === "investment_write").at(-1).body.changes[0];

test("评审：开启前只显示人数，可以先存草稿再提交", async () => {
  const app = await reviewPage();
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "review");
  assert.match(content(app), /已提交 1 \/ 2/);
  assert.match(content(app), /存在你无权查看的材料/);
  assert.equal(app.$("main-list").querySelector("b"), null);
  await app.click("inv-opinion", "r1");
  const form = app.$("inv-form"), box = (name, value) => { form.querySelector(name).value = value; };
  box('[data-part="text"]', "回报太低");
  await app.fire(form, "submit");
  assert.match(app.$("dialog").textContent, /请选择结论/);
  await app.fire(form.querySelector('button[value="draft"]'), "click");
  await app.fire(form, "submit");
  assert.deepEqual(sentChange(app).data, { round: "r1", state: "draft", role: "finance", points: [{ kind: "reason", text: "回报太低" }] });
  assert.equal(app.$("dialog").open, false);
  assert.match(app.$("feedback").textContent, /草稿已保存/);
  await app.click("inv-opinion", "r1");
  const again = app.$("inv-form");
  again.querySelector('[data-part="text"]').value = "回报太低";
  again.querySelector('[name="stance"]').value = "oppose";
  await app.fire(again, "submit");
  assert.equal(sentChange(app).data.state, "submitted");
  assert.equal(sentChange(app).data.stance, "oppose");
  assert.match(app.$("feedback").textContent, /意见已提交/);
});

test("评审：开启后显示统计和意见，回应必须引用证据", async () => {
  const tally = { people: 2, models: 1, stances: { support: [1, 0], conditional: [0, 0], oppose: [1, 1], undecided: [0, 0] }, evidence: 1, sources: 1 };
  const model = noted("opinion", "o3", { round: "r1", state: "submitted", role: "technology", stance: "oppose", model: "模拟模型", materials: ["gone"], points: [{ kind: "failure", text: "机密 38.66" }] });
  const app = await reviewPage(op => op === "investment_get" ? { ...reviewProject({ reviews: { r1: { state: "open", submitted: 2, total: 2, tally } } }), records: [sampleRound, cited, objection, model] } : null);
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "review");
  assert.match(content(app), /评审人 2 \/ 2 支持 1 反对 1/);
  assert.match(content(app), /模型 1 反对 1/);
  assert.match(content(app), /产线会<i>闲置<\/i>/);
  assert.doesNotMatch(content(app), /38\.66/);
  await app.click("inv-reply", "o2|1");
  app.document.querySelector('#inv-form [name="text"]').value = "已有批文";
  await app.fire(app.$("inv-form"), "submit");
  assert.match(app.$("dialog").textContent, /至少一条证据/);
  app.document.querySelector("#inv-form [data-cite]").checked = true;
  await app.fire(app.$("inv-form"), "submit");
  assert.deepEqual(sentChange(app).data, { round: "r1", state: "submitted", to: "o2", point: 1, reply: "accept", points: [{ kind: "reason", text: "已有批文", evidence: ["e1"] }] });
  await app.click("inv-history", "");
  assert.doesNotMatch(app.$("dialog").textContent, /38\.66|object Object|undefined/);
});

test("投委会材料：逐字列出反对意见，并说明和上一版的差异", async () => {
  const option = noted("option", "a1", { name: "一次建成", risks: "产能闲置" });
  const memo = noted("memo", "b1", { title: "第二版", request: "批准投入", option: "a1", summary: "各方基本支持。", snapshot: { records: [], materials: [] } });
  const parts = { options: [["option", "a1", 1]], valuations: [], assumptions: [], prerequisites: [], gaps: [], dissent: [["opinion", "o2", 1]], replies: [], waiting: [],
    changes: { previous: "b0", fields: ["request"], records: [["option", "a1", 0, 1]], added: ["m1"], removed: ["x9"] } };
  const app = await reviewPage(op => op === "investment_get" ? { ...reviewProject({ memos: { b1: parts } }), records: [sampleRound, cited, objection, option, memo] } : null);
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "review");
  await app.click("inv-memo", "b1");
  const text = app.$("dialog").textContent;
  assert.match(text, /订单可能不来。\n产线会<i>闲置<\/i>。/);
  assert.match(text, /【建议】一次建成/);
  assert.match(text, /改写了：决策请求/);
  assert.match(text, /不再包含材料：存在你无权查看的材料/);
  assert.equal(app.$("dialog").querySelector("i"), null);
});

const pairing = { ...reviewing, investment: { ...reviewing.investment, outlook: true } };
const sides = [{ id: "s1", name: "甲<b>公司</b>", standing: "focus" }, { id: "s2", name: "乙公司" }];
async function pairedPage(records, more = {}, subjects = sides) {
  const base = reviewProject(more), own = sampleProject().project, project = { ...own, kind: "competition", ...more.project, data: { ...own.data, ...(subjects ? { subjects } : {}) } };
  const app = page(fixture(), op => op === "capabilities" ? pairing : op === "investment_list" ? { items: [project], next: null }
    : op === "investment_get" ? { ...base, project, records } : ["investment_write", "investment_project_save"].includes(op) ? { id: "p1", rev: 3, seq: 3, records: [], signals: [] } : null);
  await app.connect();
  await app.click("view", "research");
  await app.click("inv-open", "p1");
  return app;
}
const margin = (id, subject, more = {}) => noted("metric", id, { name: "毛利率", unit: "%", scope: "consolidated", span: "single", ...(subject ? { subject } : {}), ...more });
const reading = (id, metric, n, value, more = {}) => noted("observation", id, { metric, kind: "actual", confirmed: true, value,
  period: { type: "quarter", year: 2026, n, end: `2026-${["03-31", "06-30", "09-30", "12-31"][n - 1]}` }, ...more });

test("对象对照：只列已确认的数值，期间不同时注明，不排名", async () => {
  const outlook = noted("outlook", "u1", { title: "独立发展", subject: "s1", strength: "迁移成本高", upside: "占三成份额", downside: "投入全部损失" });
  const app = await pairedPage([margin("m1", "s1"), margin("m2", "s2", { name: "毛利率 " }), margin("m3"), outlook,
    reading("o1", "m1", 1, "40"), reading("o2", "m1", 3, "42"), reading("o3", "m1", 4, "99", { confirmed: false }), reading("o4", "m1", 4, "98", { kind: "forecast" }),
    reading("o5", "m1", 4, "97", { scope: "parent" }), reading("o6", "m2", 2, "38")]);
  await app.click("inv-tab", "metrics");
  const table = [...app.document.querySelectorAll(".inv-scroll table")].find(item => item.textContent.includes("对比项"));
  const rows = Object.fromEntries([...table.querySelectorAll("tbody tr")].map(row => [row.querySelector("th").textContent, [...row.querySelectorAll("td")].map(cell => cell.textContent)]));
  assert.deepEqual(rows["毛利率期间不同，不能直接比较"], ["42%2026 年第 3 季度", "38%2026 年第 2 季度"]);
  assert.deepEqual(rows["进展"], ["重点", "—"]);
  assert.deepEqual(rows["最突出的强项"], ["迁移成本高", "没有写"]);
  assert.equal(table.querySelector("b"), null);
  // A metric says whose it is wherever it is chosen.
  await app.click("inv-new", "observation|");
  assert.deepEqual([...app.document.querySelector('#inv-form [name="metric"]').options].map(item => item.textContent), ["毛利率（甲<b>公司</b>）", "毛利率 （乙公司）", "毛利率"]);
  await app.click("inv-subject-assign");
  app.document.querySelector('#inv-form [name="assign0"]').value = "s2";
  await app.fire(app.$("inv-form"), "submit");
  assert.deepEqual([sentChange(app).id, sentChange(app).data.subject], ["m3", "s2"]);
});

test("对象对照：优先取各方都有的最近一期，截止日不同时注明", async () => {
  const app = await pairedPage([margin("m1", "s1"), margin("m2", "s2"), reading("o1", "m1", 2, "40"), reading("o2", "m1", 3, "42"), reading("o3", "m2", 1, "36"),
    reading("o4", "m2", 2, "38", { period: { type: "quarter", year: 2026, n: 2, end: "2026-08-31" } })]);
  await app.click("inv-tab", "metrics");
  assert.match(content(app), /毛利率截止日不同，不能直接比较 ?40%2026 年第 2 季度 · 截至 2026-06-30 · 更新的一期：2026 年第 3 季度 ?38%2026 年第 2 季度 · 截至 2026-08-31/);
});

test("对象对照：按对象找共同的一期，未披露不盖住能比的数值，同名同口径的指标会提示", async () => {
  const year = { period: { type: "year", year: 2025, n: 1, end: "2025-12-31" } };
  const strong = noted("outlook", "u1", { title: "较早", subject: "s1", strength: "认证最全", upside: "甲", downside: "乙" }), later = { ...noted("outlook", "u2", { title: "较新", subject: "s1", upside: "丙", downside: "丁" }), seq: 9 };
  const app = await pairedPage([margin("m1", "s1"), margin("m2", "s1", { span: "cumulative" }), margin("m3", "s2"), strong, later,
    reading("o1", "m1", 1, "40"), reading("o2", "m1", 2, "41"), reading("o3", "m2", 1, "39", year), reading("o4", "m3", 1, "36"), reading("o5", "m3", 3, undefined, { missing: "undisclosed" })]);
  await app.click("inv-tab", "metrics");
  assert.match(content(app), /40%2026 年第 1 季度 · 单期 · 更新的一期：2026 年第 2 季度/);
  assert.match(content(app), /36%2026 年第 1 季度 · 单期 · 更新的一期：2026 年第 3 季度未披露/);
  assert.match(content(app), /认证最全 ?取自最近写了这一项的一份「较早」，共 2 份/);
  assert.doesNotMatch(content(app), /请核对/);
  const twins = await pairedPage([margin("m1", "s1"), margin("m2", "s1"), margin("m3", "s2"), reading("o1", "m1", 1, "40"), reading("o2", "m2", 1, "44"), reading("o3", "m3", 1, "36")]);
  await twins.click("inv-tab", "metrics");
  assert.match(content(twins), /两个同名同口径的指标，数值不同，请核对/);
});

test("对象对照：看不到的数值不显示", async () => {
  const app = await pairedPage([margin("m1", "s1"), margin("m2", "s2"), reading("o1", "m1", 1, "40"), reading("o2", "m2", 1, "38.66")], { locked: ["o2"] });
  await app.click("inv-tab", "metrics");
  assert.match(content(app), /依据的材料你无权查看/);
  assert.doesNotMatch(content(app), /38\.66/);
});

test("管理对象：改名保留编号，旧对象补上编号，清空名称即移除", async () => {
  const app = await pairedPage([margin("m1", "s1")], {}, [{ id: "s1", name: "甲", cik: "0000320193", class: "普通股" }, { name: "乙" }, { id: "s3", name: "丙" }]);
  await app.click("inv-tab", "metrics");
  await app.click("inv-subjects");
  const blocks = () => [...app.document.querySelectorAll("#inv-form [data-subject]")], put = (index, name, value) => { blocks()[index].querySelector(`[name="${name}"]`).value = value; };
  assert.equal(blocks().length, 4);
  put(0, "name", "甲集团");
  put(2, "name", "");
  put(3, "market", "港股");
  await app.fire(app.$("inv-form"), "submit");
  assert.match(app.$("feedback").textContent + app.$("dialog").textContent, /没有名称/);
  put(3, "name", "丁");
  await app.click("inv-subject-row");
  put(4, "name", "戊");
  await app.fire(app.$("inv-form"), "submit");
  const saved = app.calls.find(call => call.operation === "investment_project_save").body.data.subjects;
  assert.deepEqual(saved.map(item => item.name), ["甲集团", "乙", "丁", "戊"]);
  assert.deepEqual(saved[0], { id: "s1", name: "甲集团", class: "普通股" });
  assert.equal(new Set(saved.map(item => item.id)).size, 4);
  assert.ok(saved.every(item => /^[\w-]+$/.test(item.id)));
  // The other form keeps the number too.
  await app.click("inv-info");
  app.document.querySelector('#inv-form [name="subject"]').value = "甲股份";
  await app.fire(app.$("inv-form"), "submit");
  assert.equal(app.calls.filter(call => call.operation === "investment_project_save").at(-1).body.data.subjects[0].id, "s1");
});

test("成败设想：两面都能写，决策材料显示提交时的版本", async () => {
  const claim = noted("thesis", "t1", { statement: "需求持续", status: "pending", owner: "m1" });
  const later = { ...claim, rev: 2, seq: 40, data: { ...claim.data, statement: "需求翻倍" } };
  const outlook = noted("outlook", "u1", { title: "独立发展", upside: "占三成份额", downside: "投入全部损失", premises: ["t1"], subject: "s1" });
  const memo = { ...noted("memo", "b1", { title: "第一版", request: "批准投入", snapshot: { records: [["outlook", "u1", 1], ["thesis", "t1", 1]], materials: [], subjects: [["s1", "甲厂"]] } }), seq: 30 };
  const parts = { options: [], outlooks: [["outlook", "u1", 1]], valuations: [], assumptions: [], prerequisites: [], gaps: [], dissent: [], replies: [], waiting: [], changes: null };
  const app = await pairedPage([claim, outlook, memo, later], { memos: { b1: parts }, project: { kind: "enterprise" } });
  await app.click("inv-tab", "judgement");
  assert.match(content(app), /要同时成立：「需求翻倍」（待验证）/);
  await app.click("inv-new", "outlook|");
  const put = (name, value) => { app.document.querySelector(`#inv-form [name="${name}"]`).value = value; };
  put("title", "并入"); put("upside", "五年翻倍"); put("downside", "损失一半"); put("subject", "s2");
  app.document.querySelector('#inv-form [data-many="premises"]').checked = true;
  await app.fire(app.$("inv-form"), "submit");
  assert.deepEqual(sentChange(app).data, { title: "并入", subject: "s2", upside: "五年翻倍", premises: ["t1"], downside: "损失一半" });
  await app.click("inv-tab", "review");
  await app.click("inv-memo", "b1");
  assert.match(app.$("dialog").textContent, /成败设想独立发展（甲厂）\n做成了会怎样：占三成份额\n要同时成立：「需求持续」（待验证）\n最坏会怎样：投入全部损失/);
  await app.click("inv-tab", "judgement");
  await app.click("inv-history", "outlook:u1");
  assert.doesNotMatch(app.$("dialog").textContent, /undefined|object Object|\bt1\b/);
});

test("访谈来源：同一次访谈的几段只算一次，缺的来源显示为零", async () => {
  const from = (id, more) => noted("evidence", id, { ...cited.data, ...more }), base = reviewProject().materials[0];
  const app = await pairedPage([from("e1", { informant: "customer" }), from("e2", { informant: "customer" }), from("e3", { informant: "customer", subject: "客户乙" }), from("e4", { material: "m2" }),
    from("e5", { material: "gone", informant: "former" })], { materials: [base, { ...base, id: "m2", title: "访谈", category: "interview" }] });
  await app.click("inv-tab", "judgement");
  assert.match(content(app), /已买的客户 2 · 没买的客户 0 · 前员工 0 · 同行 0 · 专家 0 · 公司自己 0 · 未注明 1/);
});

test("新增指标时提示容易混淆的口径，旧服务不出现新内容", async () => {
  const app = await pairedPage([margin("m1", "s1")]);
  await app.click("inv-tab", "metrics");
  await app.click("inv-new", "metric|");
  const name = app.document.querySelector('#inv-form [name="name"]');
  name.value = "季度 gmv";
  await app.fire(name, "input");
  assert.match(app.$("inv-definition").textContent, /不是公司的收入/);
  await app.click("inv-starters");
  const choice = app.document.querySelector('#inv-form [name="starterSubject"]');
  assert.doesNotMatch(app.$("inv-picks").textContent, /毛利率/);
  choice.value = "s2";
  await app.fire(choice, "change");
  assert.match(app.$("inv-picks").textContent, /毛利率/);
  // This DOM doesn't derive the state of a box from its attribute.
  for (const box of app.document.querySelectorAll("#inv-picks [checked]")) box.checked = true;
  await app.fire(app.$("inv-form"), "submit");
  const { changes } = app.calls.filter(call => call.operation === "investment_write").at(-1).body;
  assert.ok(changes.length === 8 && changes.every(item => item.data.subject === "s2"));
  const older = await reviewPage();
  await older.click("inv-open", "p1");
  await older.click("inv-tab", "metrics");
  assert.doesNotMatch(content(older), /对象对照/);
  await older.click("inv-new", "metric|");
  assert.equal(older.document.querySelector('#inv-form [name="subject"]'), null);
  await older.click("inv-tab", "judgement");
  assert.doesNotMatch(content(older), /成败设想|访谈来源/);
  await older.click("inv-edit", "evidence:e1");
  const extra = older.document.querySelector('#inv-form [name="informant"]');
  assert.ok(!extra || extra.closest("[hidden]"));
});

test("评审：显示引用时的证据，注明后来的改动和开启后补充的模型意见", async () => {
  const tally = { people: 1, models: 0, stances: { support: [0, 0], conditional: [0, 0], oppose: [1, 0], undecided: [0, 0] }, evidence: 1, sources: 1, late: ["o3"] };
  const early = { ...cited, seq: 1 }, moved = { ...cited, rev: 2, seq: 90, data: { ...cited.data, position: { section: "body", paragraph: 4 } } };
  const against = { ...objection, seq: 20 };
  const model = { ...noted("opinion", "o3", { round: "r1", state: "submitted", role: "technology", stance: "support", model: "模拟模型", materials: ["m1"], points: [{ kind: "reason", text: "可行" }] }), seq: 21 };
  const app = await reviewPage(op => op === "investment_get" ? { ...reviewProject({ reviews: { r1: { state: "open", submitted: 1, total: 2, tally } } }), records: [sampleRound, early, against, model, moved] } : null);
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "review");
  assert.match(content(app), /公告 （引用后改过） （不在本轮材料内）/);
  assert.match(content(app), /开启后补充/);
  assert.match(content(app), /另有 1 份模型意见在开启后补充，没有计入/);
  assert.equal(app.$("main-list").querySelector('[data-action="inv-cited"]').dataset.value, "e1|1");
});

test("风险评审先列出四项，缺项时提醒一次", async () => {
  const round = { ...sampleRound, data: { ...sampleRound.data, reviewers: [{ member: "m1", role: "risk" }, { member: "m2", role: "finance" }] } };
  const app = await reviewPage(op => op === "investment_get" ? { ...reviewProject(), records: [round, cited] } : null);
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "review");
  await app.click("inv-opinion", "r1");
  const form = app.$("inv-form"), texts = form.querySelectorAll('[data-part="text"]');
  assert.equal(texts.length, 4);
  texts[0].value = "订单不来";
  form.querySelector('[name="stance"]').value = "oppose";
  await app.fire(form, "submit");
  assert.equal(app.calls.filter(call => call.operation === "investment_write").length, 0);
  assert.match(app.$("dialog").textContent, /风险评审通常还要写/);
  await app.fire(form, "submit");
  assert.deepEqual(sentChange(app).data.points, [{ kind: "failure", text: "订单不来" }]);
});

test("投委会材料：列出依据和取消的评审，确认后才存为文件", async () => {
  const memo = { ...noted("memo", "b1", { title: "第一版", request: "批准投入", summary: "摘要", snapshot: { records: [], materials: [] } }), seq: 30 };
  const stopped = { ...sampleRound, id: "r2", data: { ...sampleRound.data, question: "另一轮", cancelled: "范围变了" } };
  const parts = { options: [], valuations: [], assumptions: [], prerequisites: [], gaps: [], dissent: [["opinion", "o2", 1]], replies: [], waiting: [], cancelled: ["r2"], changes: null };
  const project = { ...reviewProject({ memos: { b1: parts }, reviews: { ...sealedState, r2: { state: "cancelled", submitted: 1, total: 2 } } }) };
  project.materials[0].digest = "0123456789abcdef";
  let hidden = [];
  const app = await reviewPage(op => op === "investment_get" ? { ...project, records: [sampleRound, stopped, { ...cited, seq: 1 }, { ...objection, seq: 20 }, memo] } : op === "investment_memo_export" ? { id: "p1", memo: "b1", hidden } : null);
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "review");
  await app.click("inv-memo", "b1");
  assert.match(app.$("dialog").textContent, /依据：《公告》/);
  assert.match(app.$("dialog").textContent, /另一轮：范围变了。取消前有 1 人提交过意见，内容没有公开/);
  assert.match(app.$("dialog").textContent, /引用的材料[\s\S]*版本 01234567/);
  await app.click("inv-memo-save", "b1");
  assert.equal(app.saved.length, 0);
  await app.fire(app.$("inv-form"), "submit");
  assert.deepEqual(app.calls.at(-1), { operation: "investment_memo_export", body: { id: "p1", memo: "b1" } });
  assert.match(await app.saved[0].text(), /订单可能不来/);
  hidden = ["o2"];
  await app.click("inv-memo", "b1");
  await app.click("inv-memo-save", "b1");
  await app.fire(app.$("inv-form"), "submit");
  const text = await app.saved[1].text();
  assert.match(text, /依据的材料不允许导出/);
  assert.doesNotMatch(text, /订单可能不来|引用的材料/);
});

test("能看到的内容变化后，旧版本全部重新读取", async () => {
  let reset = false;
  const app = await reviewPage((op, body) => op !== "investment_get" ? null : !reset ? { ...reviewProject(), records: [sampleRound, cited, objection] }
    : { ...reviewProject({ view: "v2", restricted: true, materials: [], reset: true }), records: [sampleRound] });
  await app.click("inv-open", "p1");
  reset = true;
  await app.click("inv-seen");
  await app.click("inv-tab", "review");
  await app.click("inv-opinion", "r1");
  app.document.querySelector('#inv-form [data-part="text"]').value = "意见";
  await app.fire(app.$("inv-form").querySelector('button[value="draft"]'), "click");
  await app.fire(app.$("inv-form"), "submit");
  assert.equal(app.calls.filter(call => call.operation === "investment_get").at(-1).body.view, "v1");
  await app.click("inv-history", "");
  assert.doesNotMatch(app.$("dialog").textContent, /订单可能不来|公告/);
  assert.match(content(app), /存在你无权查看的材料/);
});

test("材料可以只让部分参与人看到，旧版服务不发送这一项", async () => {
  const app = await reviewPage(op => op === "investment_material_save" ? {} : null);
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "judgement");
  await app.click("inv-permission", "m1");
  app.document.querySelector('#inv-form [name="limited"]').checked = true;
  app.document.querySelector('#inv-form [data-viewer="m2"]').checked = true;
  await app.fire(app.$("inv-form"), "submit");
  assert.deepEqual(app.calls.find(call => call.operation === "investment_material_save").body.viewers, ["m1", "m2"]);
  const old = researchPage(op => op === "investment_get" ? { ...sampleProject(), materials: reviewProject().materials } : op === "investment_material_save" ? {} : null);
  await old.connect();
  await old.click("view", "research");
  await old.click("inv-open", "p1");
  assert.equal(old.document.querySelector('[data-action="inv-tab"][data-value="review"]'), null);
  await old.click("inv-tab", "judgement");
  await old.click("inv-permission", "m1");
  await old.fire(old.$("inv-form"), "submit");
  assert.ok(!("viewers" in old.calls.find(call => call.operation === "investment_material_save").body));
  assert.ok(old.calls.filter(call => call.operation === "investment_get").every(call => !("view" in call.body)));
});

test("跨项目复盘按原因归类", async () => {
  const record = (cause, reason) => noted("decision", "d-" + reason, { kind: "outcome", reason, ...(cause ? { cause, lesson: "先看<b>订单</b>" } : {}) });
  const app = await reviewPage(op => op === "investment_lessons" ? { next: null, items: [{ id: "p1", name: "封装产线", kind: "enterprise", state: "active", timezone: "Asia/Shanghai",
    found: [{ record: record("external", "订单没来"), about: "等订单", corrections: [{ at: 1, author: "m1", reason: "其实是推迟了" }] }, { record: record("", "符合预想"), about: "" }] }] } : null);
  await app.click("inv-lessons");
  const text = app.$("dialog").textContent;
  assert.match(text, /外部变化　1[\s\S]*等订单[\s\S]*订单没来[\s\S]*后来更正：其实是推迟了[\s\S]*没有写明原因　1/);
  assert.equal(app.$("dialog").querySelector("b"), null);
});

const renewed = { ...reviewing, investment: { ...reviewing.investment, renewal: true } };
const resolved = (id, more = {}, seq = 5) => noted("decision", id, { kind: "resolution", conclusion: "rejected", reason: "客户<b>太少</b>", date: "2026-06-30", snapshot: { records: [], materials: [] }, ...more }, "m1", 1, seq);
async function renewalPage(records, more = {}, answer = () => null, capabilities = renewed) {
  const base = reviewProject(), project = { ...base, records: [...base.records, ...records], ...more };
  project.members = project.members.map(item => item.member === "m1" ? { ...item, duties: ["recorder"] } : item);
  const app = await reviewPage((op, body) => op === "investment_get" ? project : answer(op, body), capabilities);
  await app.click("inv-open", "p1");
  return app;
}
const fill = (app, name, value) => { app.document.querySelector(`#inv-form [name="${name}"]`).value = value; };

test("决议可以写明提出人和担责人，旧版服务不出现这些字段", async () => {
  const app = await renewalPage([resolved("d1", { proposer: "m1", owner: "m2" })]);
  await app.click("inv-tab", "reports");
  assert.match(content(app), /提出人 我 · 担责人 周明/);
  await app.click("inv-new", "decision|resolution");
  assert.equal(app.document.querySelector('#inv-form [name="owner"]').value, "");
  fill(app, "reason", "先等订单");
  fill(app, "owner", "m2");
  await app.fire(app.$("inv-form"), "submit");
  const { data } = sentChange(app);
  assert.deepEqual([data.owner, "proposer" in data, "stands" in data], ["m2", false, false]);
  const old = await renewalPage([resolved("d1")], {}, undefined, reviewing);
  await old.click("inv-tab", "reports");
  assert.equal(old.document.querySelector('[data-action="inv-renew"]'), null);
  await old.click("inv-new", "decision|outcome:d1");
  for (const name of ["owner", "stands", "process", "nextReview"]) assert.ok(old.document.querySelector(`#inv-form [name="${name}"]`)?.closest("[data-field]").hidden !== false, name);
  await old.click("inv-cancel");
  await old.click("inv-tab", "review");
  await old.click("inv-round");
  assert.doesNotMatch(old.$("dialog").textContent, /反方/);
});

test("指定反方：不写结论，不计入人数，决策材料里单独列出", async () => {
  const reviewers = [{ member: "m1", role: "challenger" }, { member: "m2", role: "finance" }], round = noted("round", "r1", { ...sampleRound.data, reviewers });
  const asked = await renewalPage([], { records: [...sampleProject().records, round] });
  await asked.click("inv-tab", "review");
  await asked.click("inv-opinion", "r1");
  assert.equal(asked.document.querySelector('#inv-form [name="stance"]'), null);
  assert.match(asked.$("dialog").textContent, /不代表你本人的结论/);
  asked.document.querySelector('[data-part="text"]').value = "客户可能不续约";
  await asked.fire(asked.$("inv-form"), "submit");
  assert.deepEqual(sentChange(asked).data, { round: "r1", state: "submitted", role: "challenger", points: [{ kind: "failure", text: "客户可能不续约" }] });

  const objected = noted("opinion", "o1", { round: "r1", state: "submitted", role: "challenger", points: [{ kind: "failure", text: "客户可能不续约" }] });
  const memo = noted("memo", "w1", { title: "第一版", request: "批准投入", snapshot: { records: [["opinion", "o1", 1]], materials: [] } });
  const tally = { people: 1, models: 0, stances: { support: [1, 0] }, evidence: 0, sources: 0, late: [], challenged: [1, 1] };
  const app = await renewalPage([], { records: [...sampleProject().records, round, objected, memo], reviews: { r1: { state: "open", submitted: 2, total: 2, tally } },
    memos: { w1: { dissent: [["opinion", "o1", 1]] } } });
  await app.click("inv-tab", "review");
  assert.match(content(app), /评审人 1 \/ 1 支持 1反方 1 \/ 1/);
  assert.doesNotMatch(content(app), /没有在截止前提交/);
  await app.click("inv-memo", "w1");
  assert.match(app.$("dialog").textContent, /没有收到反对意见[\s\S]*指定反方的意见[\s\S]*反方　我\n失败路径：客户可能不续约/);
  await app.click("close");
  await app.click("inv-round");
  app.document.querySelector('[data-reviewer="m1"]').value = "challenger";
  const before = app.calls.length;
  await app.fire(app.$("inv-form"), "submit");
  assert.equal(app.calls.length, before);
});

test("重新论证：先写自己的看法，再看上次的理由和变化", async () => {
  const thesis = (rev, statement, more = {}) => noted("thesis", "t9", { statement, status: "pending", owner: "m1", ...more }, "m1", rev, rev + 5);
  const same = rev => noted("thesis", "t8", { statement: "补贴不变", status: "pending", owner: rev === 1 ? "m1" : "m2", reason: "换人" }, "m1", rev, rev + 5);
  const metric = noted("metric", "gm", { name: "毛利率", unit: "%", scope: "consolidated", span: "single" });
  const figure = noted("observation", "o9", { metric: "gm", kind: "actual", value: "38", confirmed: true, period: { type: "quarter", year: 2026, n: 3, end: "2026-09-30" } });
  const app = await renewalPage([thesis(1, "有三家客户"), thesis(2, "有五家客户"), same(1), same(2), metric, figure,
    resolved("d1", { snapshot: { records: [["thesis", "t9", 1], ["thesis", "t8", 1]], materials: [] } })]);
  await app.click("inv-tab", "reports");
  await app.click("inv-renew", "d1");
  assert.doesNotMatch(app.$("dialog").textContent, /太少|五家/);
  await app.fire(app.$("inv-form"), "submit");
  assert.ok(app.document.querySelector('#inv-form [name="afresh"]'));
  fill(app, "afresh", "会，但先做一期");
  await app.fire(app.$("inv-form"), "submit");
  const text = app.$("dialog").textContent;
  assert.match(text, /如果今天第一次看：会，但先做一期[\s\S]*2026-06-30　否决\n当时的理由：客户<b>太少<\/b>[\s\S]*有三家客户 → 有五家客户/);
  assert.doesNotMatch(text, /补贴不变/);
  assert.match(text, /后来新增：[^\n]*数值 1/);
  fill(app, "conclusion", "conditional");
  fill(app, "reason", "客户多了");
  await app.fire(app.$("inv-form"), "submit");
  const { data } = sentChange(app);
  assert.deepEqual([data.kind, data.renews, data.afresh, data.conclusion], ["resolution", "d1", "会，但先做一期", "conditional"]);

  const later = await renewalPage([thesis(1, "有三家客户"), thesis(2, "有五家客户"), thesis(3, "有九家客户"),
    resolved("d1", { snapshot: { records: [["thesis", "t9", 1]], materials: [] } }),
    resolved("d2", { conclusion: "approved", renews: "d1", afresh: "会投入", snapshot: { records: [["thesis", "t9", 2]], materials: [] } }, 8)]);
  await later.click("inv-tab", "reports");
  await later.click("inv-renewed", "d2");
  assert.match(later.$("dialog").textContent, /有三家客户 → 有五家客户/);
  assert.doesNotMatch(later.$("dialog").textContent, /九家/);
});

test("回看：先显示当时的理由，再次回看仍指向原来的决议", async () => {
  const looked = noted("decision", "d2", { kind: "outcome", about: "d1", reason: "还是一家", stands: "yes", process: "sound", nextReview: "2026-12-01" });
  const corrected = noted("decision", "d3", { kind: "correction", about: "d1", reason: "其实有两家" });
  const app = await renewalPage([resolved("d1"), looked, corrected], { due: [{ key: "due:decision:d2:2026-12-01", date: "2026-12-01", type: "decision", id: "d2" }] });
  await app.click("inv-tab", "reports");
  assert.match(content(app), /当时的理由：仍然成立 当时的过程：到位 下次回看：2026-12-01/);
  await app.click("inv-tab", "overview");
  await app.click("inv-new", "decision|outcome:d1");
  assert.match(app.$("dialog").textContent, /2026-06-30　否决\n当时的理由：客户<b>太少<\/b>[\s\S]*后来更正：其实有两家/);
  fill(app, "reason", "来了三家");
  fill(app, "stands", "no");
  fill(app, "process", "flawed");
  await app.fire(app.$("inv-form"), "submit");
  const { data } = sentChange(app);
  assert.deepEqual([data.about, data.stands, data.process], ["d1", "no", "flawed"]);
});

test("跨项目复盘列出没有推进的项目，该回看的排在前面", async () => {
  const item = (id, name, passed, state = "active") => ({ id, name, kind: "enterprise", state, timezone: "Asia/Shanghai", found: [],
    passed: { corrections: [], memo: "", outcome: null, next: "", due: false, record: resolved("d1", { snapshot: undefined }), ...passed } });
  const app = await reviewPage(op => op === "investment_lessons" ? { next: null, items: [item("p1", "没定日期", {}), item("p2", "以后", { next: "2027-06-30" }),
    item("p3", "到期", { next: "2026-12-01", due: true, memo: "第一版", corrections: [{ at: 1, author: "m1", reason: "只有一家" }],
      outcome: noted("decision", "d2", { kind: "outcome", about: "d1", reason: "还是一家", stands: "yes" }) }, "archived")] } : null);
  await app.click("inv-lessons");
  const text = app.$("dialog").textContent;
  assert.match(text, /没有推进的项目　3[\s\S]*到期[\s\S]*已归档[\s\S]*该回看了[\s\S]*只有一家[\s\S]*第一版[\s\S]*还是一家\n当时的理由：仍然成立[\s\S]*先恢复才能记录[\s\S]*以后[\s\S]*没定日期/);
  assert.equal(app.$("dialog").querySelector("b"), null);
});

const funding = { ...renewed, investment: { ...renewed.investment, funding: true } };
const stage = (id, more = {}, rev = 1) => noted("tranche", id, { name: "第一期", amount: "30000000", currency: "CNY", status: "planned", ...more }, "m1", rev);

test("投入计划：分期、条件和合计，投出前条件没有满足要写理由", async () => {
  const condition = noted("condition", "k1", { text: "设备<b>验收</b>", kind: "manual", purpose: "prerequisite", owner: "m1" });
  const more = { funding: [{ currency: "CNY", planned: "30000000", reserved: "0", committed: "0", paid: "1200.5" }], conditions: { k1: { outcome: null, window: [], subjects: [], fulfilled: false } } };
  const app = await renewalPage([condition, stage("i1", { conditions: ["k1"], due: "2027-03-31" }), stage("i2", { name: "定金", amount: "1200.5", status: "paid", paidOn: "2026-12-01" })], more, undefined, funding);
  await app.click("inv-tab", "judgement");
  assert.match(content(app), /投入计划[\s\S]*CNY ?30,000,000 ?0 ?0 ?1,200\.5[\s\S]*定金[\s\S]*第一期 ?30,000,000 CNY ?计划中 ?还有 1 项条件没有满足[\s\S]*设备<b>验收<\/b>（未确认满足）[\s\S]*不会付款/);
  const shown = name => app.document.querySelector(`#inv-form [name="${name}"]`)?.closest("[data-field]").hidden === false;
  await app.click("inv-edit", "tranche:i1");
  assert.deepEqual(["paidOn", "override"].map(shown), [false, false]);
  // This document doesn't set the property from the attribute.
  app.document.querySelector('#inv-form [data-many="conditions"]').checked = true;
  fill(app, "status", "paid");
  await app.fire(app.$("inv-form"), "change");
  assert.deepEqual(["paidOn", "override"].map(shown), [true, true]);
  fill(app, "paidOn", "2026-12-20");
  fill(app, "override", "先付定金");
  fill(app, "amount", "31,000,000");
  fill(app, "currency", "usd");
  await app.fire(app.$("inv-form"), "submit");
  const { data } = sentChange(app);
  assert.deepEqual([data.amount, data.currency, data.status, data.paidOn, data.override, data.conditions, "correction" in data], ["31000000", "USD", "paid", "2026-12-20", "先付定金", ["k1"], false]);
  await app.click("inv-edit", "tranche:i2");
  assert.ok(shown("correction"));
  await app.click("inv-cancel");
  await app.click("inv-tab", "calendar");
  assert.match(content(app), /2027-03-31 ?投入计划 ?第一期/);

  const other = await renewalPage([noted("condition", "k2", { text: "客户少于三家", kind: "manual", purpose: "refute", owner: "m1" })], {}, undefined, funding);
  await other.click("inv-tab", "judgement");
  await other.click("inv-new", "tranche|");
  assert.equal(other.document.querySelector('[data-many="conditions"]'), null);
  assert.match(other.document.querySelector('[data-field="conditions"]').textContent, /还没有可选的[^]*前提条件/);

  const old = await renewalPage([]);
  await old.click("inv-tab", "judgement");
  assert.doesNotMatch(content(old), /投入计划/);
});

test("投入汇总分币种精确相加，只含自己参与的项目", async () => {
  const row = (currency, more) => ({ currency, planned: "0", reserved: "0", committed: "0", paid: "0", ...more });
  const pages = { "": { next: "p2", items: [{ id: "p1", name: "甲<b>", state: "active", funding: [row("CNY", { planned: "0.1", paid: "999999999999999.9999" }), row("USD", { reserved: "5" })] }] },
    p2: { next: null, items: [{ id: "p3", name: "乙", state: "archived", funding: [row("CNY", { planned: "0.2", paid: "0.0001" })] }] } };
  const app = await reviewPage((op, body) => op === "investment_funding" ? pages[body.after] : op === "investment_list" ? { items: body.state === "archived" ? [] : [{ ...sampleProject().project, kind: "enterprise" }], next: null } : null, funding);
  await app.click("inv-funding");
  const text = app.$("dialog").textContent.replace(/\s+/g, " ");
  assert.match(text, /只包含你参与的[\s\S]*合计[\s\S]*CNY ?0\.3 ?0 ?0 ?1,000,000,000,000,000[\s\S]*USD ?0 ?5 ?0 ?0[\s\S]*甲<b>[\s\S]*乙 ?已归档/);
  const old = await reviewPage();
  assert.equal(old.document.querySelector('[data-action="inv-funding"]'), null);
});

const analysed = { ...researcher, investment: { ...researcher.investment, analysis: true } };
const entry = (type, id, data, rev = 1, seq = 5) => ({ type, id, rev, at: 1797926400, author: "m1", seq, data });
const quarter = { type: "quarter", year: 2026, n: 3, end: "2026-09-30" };
const nothingKnown = { state: "unrecorded" };
const analysisRecords = [
  entry("metric", "gm", { name: "毛利率", unit: "%", scope: "consolidated", span: "single" }),
  entry("observation", "o1", { metric: "gm", kind: "actual", value: "38", confirmed: true, period: quarter,
    feed: { provider: "sec", entity: "Example", tag: "us-gaap/GrossProfit", form: "10-Q", accession: "0000320193-26-000001", filed: "2026-10-30", retrieved: 1 } }),
  entry("preview", "p1", { title: "第三季度<b>财报</b>", period: quarter, items: [{ metric: "gm", low: "39", high: "41", expected: "40", question: "降价影响？" }], snapshot: { records: [], materials: [] } }),
  entry("promise", "r1", { topic: "毛利率", statement: "第四季度回到 40%", status: "open", due: "2027-02-01" }),
  entry("calculation", "v1", { name: "估值", method: "dcf", terminal: "growth", unit: "亿元", inputs: [{ key: "flow-1", value: "10" }, { key: "rate", value: "10" }],
    result: { formula: 1, cases: [{ name: "基准", values: { flows: "9.090909", enterprise: "1234567.895" }, problems: ["missing:growth"] }] } }),
  entry("calculation", "v2", { name: "撤回的估值", method: "cashflow", unit: "亿元", inputs: [{ key: "flow-0", observation: "o1" }], result: { formula: 1, cases: [{ name: "基准", values: { npv: "777" }, problems: [] }] } }),
  entry("investigation", "i1", { question: "毛利率能回升吗？", state: "paused", reason: "已达到时间上限。", model: "模型", round: 1, elapsed: 130, cost: "0.02", limits: { rounds: 2, minutes: 20, cost: "0.5" },
    steps: [{ key: "s1", question: "看原文", kind: "filing", query: "https://data.sec.gov/submissions/CIK0000320193.json#10-K", round: 1, state: "done" }] }),
  entry("finding", "n1", { investigation: "i1", step: "s1", kind: "fact", text: "毛利率 38.66%", material: "m1", position: { section: "body", paragraph: 0 } }),
  entry("finding", "n2", { investigation: "i1", step: "s1", kind: "unknown", text: "降价幅度未披露" }),
  // Rests on the withdrawn material without quoting it.
  entry("finding", "n3", { investigation: "i1", step: "s1", kind: "inference", text: "推断 38.66 会回升", materials: ["m1"] })
];
const analysisProject = (more = {}) => ({ ...sampleProject(analysisRecords),
  materials: [{ id: "m1", owner: "m1", title: "年报", kind: "document", withdrawn: 1, readable: false, added: 1797926400, model: "none", export: false, published: "", origin: "" }],
  analysis: { plan: [{ metric: "gm", period: quarter, plan: { state: "value", value: "40", observation: "f1" }, approved: true, actual: { state: "value", value: "38", observation: "o1" }, difference: { change: "-2" }, variance: "" }],
    previews: { p1: [{ metric: "gm", actual: { state: "value", value: "38", observation: "o1" }, expected: { change: "-2" }, guidance: "below", previous: { state: "value", value: "41", revised: "41.5", change: "-3" }, yearAgo: nothingKnown, late: false }] },
    outdated: ["v1"], sealed: [["v2", 1]] }, ...more });
async function analysisPage(answer = () => null) {
  const app = page(fixture(), (op, body) => op === "capabilities" ? analysed : answer(op, body)
    ?? (op === "investment_list" ? { items: body.state === "archived" ? [] : [sampleProject().project], next: null } : op === "investment_get" ? analysisProject() : null));
  await app.connect();
  await app.click("view", "research");
  return app;
}
const content = app => app.$("main-list").textContent.replace(/\s+/g, " ");

test("研究分析：对照、计划、估值和调查按服务的结果显示，撤回的不显示", async () => {
  const app = await analysisPage();
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "metrics");
  const text = content(app);
  assert.match(text, /第三季度<b>财报<\/b>/);
  assert.match(text, /39 到 41% ?实际低于指引/);
  assert.match(text, /公司后来更新为 41\.5%/);
  assert.match(text, /−2 个百分点/);
  assert.match(text, /批准时 40%/);
  assert.match(text, /企业价值 ?1,234,567\.9 亿元/);
  assert.match(text, /缺少永续增长率，没有当作零/);
  assert.match(text, /SEC 10-Q，2026-10-30/);
  assert.doesNotMatch(text, /没有出处|777/);
  assert.match(text, /用到它的结果不再显示/);
  assert.equal(app.document.querySelector('[data-action="inv-edit"][data-value="preview:p1"]'), null);
  await app.click("inv-tab", "judgement");
  assert.match(content(app), /已达到时间上限/);
  assert.match(content(app), /SEC 最近一份 10-K/);
  assert.match(content(app), /降价幅度未披露/);
  assert.doesNotMatch(content(app), /38\.66/);
  await app.click("inv-history", "");
  assert.doesNotMatch(app.$("dialog").textContent, /38\.66|777|object Object|undefined/);
});

test("研究分析：旧版服务不显示新的内容", async () => {
  const app = researchPage();
  await app.connect();
  await app.click("view", "research");
  assert.equal(app.document.querySelector('[data-action="inv-batch"]'), null);
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "metrics");
  assert.doesNotMatch(content(app), /新建测算|预期对照/);
  await app.click("inv-tab", "judgement");
  assert.doesNotMatch(content(app), /调查/);
});

test("研究分析：估值只发送填写的内容，情景写错时指出是哪一行", async () => {
  const app = await analysisPage(op => op === "investment_write" ? { id: "p1", rev: 3, records: [], signals: [] } : null);
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "metrics");
  await app.click("inv-edit", "calculation:v1");
  const value = (name, text) => { app.document.querySelector(`#inv-form [name="${name}"]`).value = text; };
  assert.equal(app.document.querySelector('#inv-form [name="value-flow-1"]').value, "10");
  value("value-growth", "2");
  value("scenarios", "审慎：没有这一项=3");
  await app.fire(app.$("inv-form"), "submit");
  assert.match(app.$("dialog").textContent, /没有写成/);
  value("scenarios", "审慎：现金流系数=85，折 现 率=12");
  value("rows", "8, 10");
  value("columns", "80，100");
  await app.fire(app.$("inv-form"), "submit");
  const { data, base } = app.calls.find(call => call.operation === "investment_write").body.changes[0];
  assert.equal(base, 1);
  assert.deepEqual(data, { name: "估值", method: "dcf", terminal: "growth", unit: "亿元",
    inputs: [{ key: "flow-1", value: "10" }, { key: "rate", value: "10" }, { key: "growth", value: "2" }],
    scenarios: [{ name: "审慎", changes: [{ key: "scale", value: "85" }, { key: "rate", value: "12" }] }],
    sensitivity: { row: "rate", rows: ["8", "10"], column: "scale", columns: ["80", "100"] } });
  // Someone else saved another version. It is named, and the next attempt builds on it.
  let taken = true;
  const other = await analysisPage(op => op === "investment_write" ? taken ? (taken = false, { status: 409, body: { error: "revision_conflict", records: ["calculation:v1"] } }) : { id: "p1", rev: 4, records: [], signals: [] }
    : op === "investment_get" && !taken ? analysisProject({ records: [...analysisRecords, { ...analysisRecords.find(item => item.id === "v1"), rev: 2, seq: 6 }] }) : null);
  await other.click("inv-open", "p1");
  await other.click("inv-tab", "metrics");
  await other.click("inv-edit", "calculation:v1");
  await other.fire(other.$("inv-form"), "submit");
  assert.match(other.$("dialog").textContent, /保存了另一版/);
  await other.fire(other.$("inv-form"), "submit");
  assert.deepEqual(other.calls.filter(call => call.operation === "investment_write").map(call => call.body.changes[0].base), [1, 2]);
  await app.click("inv-recalculate", "v2");
  assert.equal(app.calls.filter(call => call.operation === "investment_write").at(-1).body.changes[0].data.result, undefined);
});

test("研究分析：财报预期、偏差说明和承诺的表单", async () => {
  const app = await analysisPage(op => op === "investment_write" ? { id: "p1", rev: 3, records: [], signals: [] } : null);
  await app.click("inv-open", "p1");
  await app.click("inv-tab", "metrics");
  await app.click("inv-preview");
  const box = name => app.document.querySelector(`#inv-form [name="${name}"]`), last = () => app.calls.filter(call => call.operation === "investment_write").at(-1).body.changes[0];
  box("title").value = "第四季度";
  box("metric-0").value = "gm";
  box("expected-0").value = "40";
  await app.click("inv-row");
  box("periodType").value = "quarter"; box("periodYear").value = "2026"; box("periodN").value = "4";
  await app.fire(app.$("inv-form"), "submit");
  assert.deepEqual(last().data, { title: "第四季度", items: [{ metric: "gm", expected: "40" }], period: { type: "quarter", year: 2026, n: 4, end: "2026-12-31" } });
  await app.click("inv-variance", "0");
  box("cause").value = "execution";
  box("reason").value = "产能爬坡慢";
  await app.fire(app.$("inv-form"), "submit");
  assert.deepEqual(last().data, { cause: "execution", owner: "m1", metric: "gm", period: quarter, reason: "产能爬坡慢" });
  // A figure from the SEC that is changed by hand is no longer the SEC's. A note changes nothing about that.
  await app.click("inv-edit", "observation:o1");
  box("note").value = "已核对";
  await app.fire(app.$("inv-form"), "submit");
  assert.equal(last().data.feed.form, "10-Q");
  await app.click("inv-edit", "observation:o1");
  box("value").value = "39"; box("correction").value = "录错";
  await app.fire(app.$("inv-form"), "submit");
  assert.equal(last().data.feed, undefined);
  await app.click("inv-new", "promise|");
  box("topic").value = "产能"; box("statement").value = "明年二月投产";
  await app.fire(app.$("inv-form"), "submit");
  assert.deepEqual(last().data, { status: "open", topic: "产能", statement: "明年二月投产" });
});

test("研究分析：批量建项目跳过已有的，中断后不重复建立", async () => {
  let failed = false;
  const app = await analysisPage((op, body) => {
    if (op === "investment_list") return { items: body.state === "archived" ? [] : [{ ...sampleProject().project, data: { name: "海成", timezone: "UTC", subjects: [{ name: "海成", code: "00001", market: "港股" }] } }], next: null };
    if (op === "investment_create") {
      if (body.data.name === "Alpha" && !failed) { failed = true; return { status: 503, body: { error: "busy" } }; }
      return { id: "new-" + body.data.name };
    }
    return op === "investment_write" ? { id: body.id, rev: 2, records: [], signals: [] } : null;
  });
  await app.click("inv-batch");
  const list = app.document.querySelector('#inv-form [name="companies"]');
  for (const name of ["metrics", "questions"]) app.document.querySelector(`#inv-form [name="${name}"]`).checked = true;
  list.value = "名称,代码,市场\n云川，688000，A股\nAlpha\tALP\t美股\n海成,00001,香港\nMeta, Inc.,META,美股\n云川，688000，A股";
  await app.fire(list, "input");
  assert.match(app.$("inv-preview").textContent, /将建立 2 个项目/);
  assert.match(app.$("inv-preview").textContent, /已有项目「海成」/);
  assert.match(app.$("inv-preview").textContent, /第 5 行的币种不是三个字母/);
  await app.fire(app.$("inv-form"), "submit");
  assert.match(app.$("dialog").textContent, /已建立 1 个/);
  await app.fire(app.$("inv-form"), "submit");
  await new Promise(resolve => setTimeout(resolve, 20));
  const created = app.calls.filter(call => call.operation === "investment_create").map(call => call.body);
  assert.deepEqual(created.map(body => body.data.name), ["云川", "Alpha", "Alpha"]);
  assert.equal(created[1].request, created[2].request);
  assert.deepEqual(created[0].data.subjects, [{ name: "云川", code: "688000", market: "A股", currency: "CNY" }]);
  const metrics = app.calls.filter(call => call.operation === "investment_write" && call.body.id === "new-Alpha")[0].body.changes;
  assert.equal(metrics.length, 8);
  assert.equal(metrics[0].data.unit, "亿美元");
});

test("研究分析：编辑项目信息时保留 SEC 公司编号，常用指标和契约一致", async () => {
  const app = await analysisPage(op => op === "investment_get" ? analysisProject({ project: { ...sampleProject().project,
    data: { name: "封装产线", timezone: "Asia/Shanghai", subjects: [{ name: "Example", cik: "0000320193" }] } } }) : op === "investment_project_save" ? { id: "p1", rev: 3 } : null);
  await app.click("inv-open", "p1");
  await app.click("inv-info");
  app.document.querySelector('#inv-form [name="external"]').checked = true;
  app.document.querySelector('#inv-form [name="secrets"]').value = "星云计划\n\n星云计划";
  await app.fire(app.$("inv-form"), "submit");
  const { data } = app.calls.find(call => call.operation === "investment_project_save").body;
  assert.deepEqual(data, { name: "封装产线", timezone: "Asia/Shanghai", subjects: [{ name: "Example", cik: "0000320193" }], external: true, secrets: ["星云计划"] });
  // Another company has another number.
  await app.click("inv-info");
  app.document.querySelector('#inv-form [name="subject"]').value = "Another";
  await app.fire(app.$("inv-form"), "submit");
  assert.deepEqual(app.calls.filter(call => call.operation === "investment_project_save").at(-1).body.data.subjects, [{ name: "Another" }]);
  const contract = JSON.parse(fs.readFileSync(path.join(__dirname, "../../contracts/schemas/investment/starters.json"), "utf8"));
  const source = /const starters = (\[[\s\S]*?\]);/.exec(research)[1];
  assert.deepEqual(JSON.parse(JSON.stringify(vm.runInNewContext(source))), contract.metrics);
  const hints = /const definitions = (\[[\s\S]*?\n  \]);/.exec(research)[1];
  assert.deepEqual(JSON.parse(JSON.stringify(vm.runInNewContext(hints))), contract.definitions);
});

const shownReader = async (item, options = {}, id = item.id) => {
  const saved = [];
  const app = page(fixture(), (op, body) => {
    if (options.answer?.(op, body)) return options.answer(op, body);
    if (op === "shelf") return { items: [shelfItem(item.kind, item.id)], next: null };
    if (op === "reader") return item;
    if (op === "reading_save") { saved.push(body); return { version: body.version + 1 }; }
  });
  await app.connect();
  await app.click("view", "shelf");
  await app.click(item?.kind === "job" ? "episode-reader" : "document", id);
  return { app, saved, text: index => app.$(`reader-p-${index}`).querySelector(".reader-text") };
};

test("阅读页显示标题、链接、表格、列表和代码，段落编号与原文一致", async () => {
  const body = [
    "# 大标题", "看[官网](https://fixture.invalid/a)、[本机笔记](另一篇.md)和[参考][ref]，**重点**，范围 3~5 和 7~8。",
    "| 名称 | 数值 |\n|---|---|\n| 甲 | 1 |", "- 一\n- 二", "```js\nconst a = 1;", "const b = '**不是粗体**';\n```",
    "[ref]: https://fixture.invalid/ref", "==划过的话==[^1]，公式 $a_1 * b_1 * c$，[[笔记|别名]]", "[^1]: 注释内容",
    "![外部图](https://fixture.invalid/x.png) <img src=x onerror=alert(1)> [坏链接](javascript:alert(1))", "最后一段"
  ].join("\n\n");
  const { app, saved, text } = await shownReader(readingItem("doc", "d", { body }));
  assert.equal(text(0).querySelector("h1").textContent, "大标题");
  const [site, reference] = text(1).querySelectorAll("a");
  assert.equal(site.getAttribute("href"), "https://fixture.invalid/a");
  assert.equal(site.getAttribute("rel"), "noopener noreferrer");
  assert.equal(site.getAttribute("target"), "_blank");
  assert.equal(reference.getAttribute("href"), "https://fixture.invalid/ref");
  assert.match(text(1).textContent, /本机笔记和参考，重点，范围 3~5 和 7~8。/);
  assert.equal(text(2).querySelectorAll("td").length, 2);
  assert.equal(text(3).querySelectorAll("li").length, 2);
  // A blank line splits the code block into two stored paragraphs. Both remain code.
  assert.match(text(4).querySelector("pre code").textContent, /^const a = 1;/);
  assert.match(text(5).querySelector("pre code").textContent, /'\*\*不是粗体\*\*';/);
  assert.equal(text(6).textContent, "");
  assert.ok(app.$("reader-p-6").classList.contains("reader-away"));
  assert.equal(text(7).querySelector("mark").textContent, "划过的话");
  assert.match(text(7).textContent, /公式 \$a_1 \* b_1 \* c\$，别名/);
  assert.equal(text(7).querySelector("sup button").dataset.value, "8");
  assert.equal(text(8).textContent.replace(/\s+/g, " "), "1 注释内容");
  // Nothing in a document may load a picture, run a script or leave through an unsafe address.
  assert.equal(app.$("reader-scroll").querySelectorAll("img, script").length, 0);
  assert.equal(text(9).querySelectorAll("a").length, 1);
  assert.match(text(9).textContent, /外部图[\s\S]*<img src=x onerror=alert\(1\)> 坏链接/);
  await app.click("reader-mark", "10");
  assert.deepEqual(saved.at(-1).marks, [{ section: "body", paragraph: 10, note: "" }]);
});

test("保存时发现资料已更新，查看最新版显示新的正文、图片和段落", async () => {
  let doc = readingItem("doc", "d", { body: "旧的第一段\n\n![](<attachments/a.png>)" }), picture = "b2xk";
  const { app, text } = await shownReader(null, { answer: (op, body) => op === "shelf" ? { items: [shelfItem("doc", "d")], next: null } :
    op === "reader" ? doc : op === "read" ? { id: "d", rev: doc.rev, attachments: [{ name: "a.png", data: picture }] } :
    op === "reading_save" ? body.rev === doc.rev ? { version: body.version + 1 } : { status: 409, body: { error: "conflict" } } : null }, "d");
  const settle = async () => { for (let wait = 0; wait < 50; wait++) await new Promise(resolve => setImmediate(resolve)); };
  await settle();
  const before = text(1).querySelector("img").getAttribute("src");
  doc = readingItem("doc", "d", { rev: "r2", body: "```\n新的第一段\n```\n\n![](<attachments/a.png>)\n\n新增一段" });
  picture = "bmV3";
  await app.click("reader-mark", "0");
  await app.click("reader-reload");
  await settle();
  assert.equal(text(0).querySelector("pre code").textContent.trim(), "新的第一段");
  assert.equal(text(2).textContent, "新增一段");
  assert.notEqual(text(1).querySelector("img").getAttribute("src"), before);
  assert.ok(!app.blobs.has(before));
});

test("Obsidian 写法的附件图片与普通写法一样显示", async () => {
  const { text } = await shownReader(readingItem("doc", "d", { body: "![](<attachments/a b.png>)\n\n![[a b.png|封面]]" }), {
    answer: op => op === "read" ? { id: "d", rev: "r1", attachments: [{ name: "a b.png", data: "YWJj" }] } : null });
  for (let wait = 0; wait < 50 && !text(0).querySelector("img"); wait++) await new Promise(resolve => setImmediate(resolve));
  assert.equal(text(0).querySelectorAll("img").length, 1);
  assert.equal(text(1).querySelector("img")?.getAttribute("alt"), "封面");
  assert.equal(text(1).querySelector("img").getAttribute("src"), text(0).querySelector("img").getAttribute("src"));
});

test("空行隔开的代码保留缩进，注释不显示，语言配对与 Mac 一致", async () => {
  const code = await shownReader(readingItem("doc", "d", { body: "```py\ndef a():\n\n    return 1\n```\n\n甲 <!-- 私下\n\n隐藏\n\n收尾 --> 乙\n\n`<!--` 写法\n\n丙 <!-- 没有结束" }));
  assert.match(code.text(1).querySelector("pre code").textContent, /^    return 1/);
  assert.deepEqual([2, 3, 4, 5, 6].map(index => code.text(index).textContent.trim()), ["甲", "", "乙", "<!-- 写法", "丙 <!-- 没有结束"]);
  assert.ok(code.app.$("reader-p-3").classList.contains("reader-away"));

  const away = app => [...app.$("reader-scroll").querySelectorAll(".reader-paragraph")].flatMap((block, index) => block.classList.contains("reader-away") ? [index] : []);
  // One list split by blank lines belongs to the one translation after it.
  const list = await shownReader(readingItem("doc", "d", { body: "## 原文\n\nIntro text.\n\n> 介绍。\n\n- First point\n\n- Second point\n\n> 第一点\n> 第二点" }));
  await list.app.click("reader-language", "zh");
  assert.deepEqual(away(list.app), [1, 3, 4]);
  // Footnotes are not untranslated paragraphs.
  const notes = Array.from({ length: 7 }, (_, index) => `[^${index}]: English source ${index}`).join("\n\n");
  const cited = await shownReader(readingItem("doc", "d", { body: `## 正文\n\nOne line.[^0]\n\n> 一行。\n\nTwo lines.\n\n> 两行。\n\n${notes}` }));
  assert.equal(cited.app.$("reader-language").hidden, false);
  await cited.app.click("reader-language", "zh");
  assert.deepEqual(away(cited.app), [1, 3]);
});

test("加入复盘和研究的仍是原文，不是显示后的文字", async () => {
  const { app } = await shownReader(readingItem("doc", "d", { body: "**重点**和[链接](https://fixture.invalid/a)" }));
  await app.click("reader-pick", "0");
  await app.click("close");
  await app.click("view", "review");
  assert.equal(app.$("main-list").querySelector(".review-quote").textContent, "**重点**和[链接](https://fixture.invalid/a)");
});

test("双语资料可切换中文、英文和双语，隐藏的段落仍保留批注和进度", async () => {
  const body = ["## 原文", "First paragraph.", "> 第一段。", "Second paragraph.", "> 第二段。"].join("\n\n");
  const { app } = await shownReader(readingItem("doc", "d", { body, paragraph: 3, marks: [{ section: "body", paragraph: 1, note: "我的批注" }] }));
  const hidden = () => [...app.$("reader-scroll").querySelectorAll(".reader-paragraph")]
    .flatMap((block, index) => block.classList.contains("reader-away") ? [index] : []);
  assert.equal(app.$("reader-language").hidden, false);
  assert.deepEqual(hidden(), []);
  await app.click("reader-language", "zh");
  // Paragraph 1 loses its text but keeps the note.
  assert.deepEqual(hidden(), [3]);
  assert.ok(app.$("reader-p-1").querySelector("p").classList.contains("reader-other"));
  assert.match(app.$("reader-p-1").textContent, /我的批注/);
  assert.equal(app.$("reader-progress").textContent, "第 4 段，共 5 段");
  await app.click("reader-language", "en");
  assert.deepEqual(hidden(), [2, 4]);
  await app.click("reader-language", "both");
  assert.deepEqual(hidden(), []);
  assert.equal(callsFor(app, "reading_save").length, 0);

  const plain = await shownReader(readingItem("doc", "d", { body: "只有中文。\n\n> 引用一句。\n\nOne English line.\n\n更多中文。" }));
  assert.equal(plain.app.$("reader-language").hidden, true);
});

test("版式即时生效并可恢复默认，超出范围的值取最近的可用值", async () => {
  const { app } = await shownReader(readingItem("doc", "d"));
  const style = name => app.document.documentElement.style.getPropertyValue("--reader-" + name);
  assert.equal(app.$("reader-layout").hidden, true);
  await app.click("reader-panel", "layout");
  assert.equal(app.$("reader-layout").hidden, false);
  assert.equal(style("size"), "19px");
  assert.match(style("body"), /PingFang SC/);
  assert.match(style("heading"), /PingFang SC/);
  const size = app.$("reader-layout").querySelector('[data-layout="size"]');
  size.value = "99";
  await app.fire(size, "input");
  assert.equal(style("size"), "32px");
  assert.match(app.$("reader-layout").querySelector('[data-layout-value="size"]').textContent, /32 点/);
  await app.click("reader-layout-reset");
  assert.equal(style("size"), "19px");
  // Escape closes the panel, then the reader.
  await app.fire(app.$("dialog"), "cancel");
  assert.equal(app.$("reader-layout").hidden, true);
  assert.equal(app.$("dialog").open, true);
  await app.fire(app.$("dialog"), "cancel");
  assert.equal(app.$("dialog").open, false);
});

test("个人状态默认收起，按钮显示已有状态", async () => {
  const caps = { ...stage15Caps("team"), reading: true, version: 1, paired: false, role: "member", workspace: "w", member: "m", continuity: { version: 1, personal: true } };
  const { app } = await shownReader(readingItem("doc", "d", { rev: 1 }), { answer: (op) => op === "capabilities" ? caps :
    op === "personal_get" ? { version: 2, fields: { starred: true } } : null });
  await app.settle();
  assert.equal(app.$("reader-personal").hidden, true);
  assert.equal(app.$("reader-personal-toggle").hidden, false);
  assert.equal(app.$("reader-personal-toggle").textContent, "个人状态 · 星标");
  await app.click("reader-panel", "personal");
  assert.equal(app.$("reader-personal").hidden, false);
  app.$("reader-personal-later").checked = true;
  await app.fire(app.$("reader-personal-later"), "input");
  assert.equal(app.$("reader-personal-toggle").textContent, "个人状态 · 未保存");
});

test("登录后打开今天，主导航只有四项，工作台页面归在我的", async () => {
  const app = page(fixture(), op => op === "shelf" ? { items: [], next: null } : op === "jobs" ? { items: [] } : null);
  await app.connect({ stay: true });
  const tabs = [...app.$("navigation").querySelectorAll("button")];
  assert.deepEqual(tabs.map(tab => tab.textContent), ["今天", "书架", "复盘", "我的"]);
  const current = id => app.$(id).querySelector('[aria-current="page"]')?.textContent;
  assert.equal(current("navigation"), "今天");
  assert.equal(app.$("workbench-navigation").hidden, true);
  await app.click("view", "profile");
  const links = [...app.$("main-list").querySelectorAll('[aria-labelledby="profile-workbench"] [data-action="view"]')];
  assert.deepEqual(links.map(link => link.dataset.value), ["inbox", "overview", "sources", "jobs", "results"]);
  await app.fire(links[3], "click");
  assert.equal(current("navigation"), "我的");
  assert.equal(current("workbench-navigation"), "任务中心");
  assert.equal(app.$("workbench-navigation").hidden, false);
});

test("受邀成员在网页兑换邀请，先保存令牌再进入", async () => {
  let credential = "invite-code", failure = null;
  const caps = { subscriptionSources: true, service: "team", role: "member" };
  const app = page(fixture(), op => {
    if (op === "join") return failure ?? { id: "m9", token: credential = "new-token" };
    if (op === "capabilities") return caps;
    if (op === "shelf") return { items: [], next: null };
  }, false, () => credential);
  const join = async () => {
    app.$("invitation").value = "invite-code";
    await app.fire(app.$("join"), "submit");
  };
  failure = { status: 403, body: { error: "invalid_invitation" } };
  await join();
  assert.match(app.$("feedback").textContent, /邀请码无效、已使用或已过期/);
  assert.equal(app.$("credentials").hidden, false);
  failure = null;
  await join();
  assert.equal(app.$("issued-token").textContent, "new-token");
  assert.equal(app.$("credentials").hidden, true);
  assert.equal(app.$("invitation").value, "");
  assert.equal(app.$("workspace").hidden, true);
  await app.fire(app.$("issued-copy"), "click");
  assert.deepEqual(app.copied, ["new-token"]);
  await app.fire(app.$("issued-enter"), "click");
  assert.equal(app.$("workspace").hidden, false);
  assert.equal(app.$("issued-token").textContent, "");
  assert.equal(callsFor(app, "join").length, 2);
});

test("加入时回复丢失，用预先选好的令牌核对，不浪费邀请码", async () => {
  let joined = "", offline = true;
  const app = page(fixture(), (op, body, options) => {
    const bearer = options.headers.Authorization.slice(7);
    if (op === "join") {
      if (joined) return { status: 403, body: { error: "invalid_invitation" } };
      joined = body.next;
      return { status: 502, body: {} };
    }
    if (op === "capabilities") {
      if (offline) return { status: 503, body: {} };
      return bearer === joined ? { service: "team", role: "member", member: "m9", subscriptionSources: true } :
        { status: 403, body: { error: "access_denied" } };
    }
  }, false, () => ANY_CREDENTIAL);
  const join = async code => { app.$("invitation").value = code; await app.fire(app.$("join"), "submit"); };
  await join("invite-code");
  assert.match(app.$("feedback").textContent, /用同一个邀请码再点一次/);
  assert.equal(app.$("issued").hidden, true);
  // Refused now, but nobody can say whether the chosen token works, so the page keeps it.
  await join("invite-code");
  assert.match(app.$("feedback").textContent, /用同一个邀请码再点一次/);
  offline = false;
  await join("invite-code");
  assert.equal(app.$("issued-token").textContent, joined);
  assert.equal(new Set(callsFor(app, "join").map(body => body.next)).size, 1);
  // Someone else's used invitation is still refused.
  const other = page(fixture(), op => ({ status: 403, body: { error: op === "join" ? "invalid_invitation" : "access_denied" } }),
    false, () => ANY_CREDENTIAL);
  other.$("invitation").value = "used-code";
  await other.fire(other.$("join"), "submit");
  assert.match(other.$("feedback").textContent, /邀请码无效、已使用或已过期/);
});

const guestCaps = { version: 1, role: "guest", service: "team", workspace: "w", member: "g".repeat(32), paired: false, subscriptionSources: false };
const visibleButtons = root => [...root.querySelectorAll("button")].filter(el => !el.hidden);

test("访客兑换邀请后保存令牌，进入后只有书架和我的，能读能批注，不能用其他功能", async () => {
  let credential = "invite-code";
  const item = readingItem("doc", "shared-doc", { body: "共享给访客的正文", owner: "owner", shared: true });
  const app = page(fixture(), (op, body) => {
    if (op === "join") return { id: "g", token: credential = "guest-token" };
    if (op === "capabilities") return guestCaps;
    if (op === "shelf") return { items: body.query ? [] : [item], next: null };
    if (op === "reader") return item;
    if (op === "versions") return { [item.id]: item.rev };
    if (op === "reading_save") return { version: body.version + 1 };
    return { status: 403, body: { error: "access_denied" } };
  }, false, () => credential);
  app.$("invitation").value = "invite-code";
  await app.fire(app.$("join"), "submit");
  assert.equal(app.$("issued-token").textContent, "guest-token");
  assert.equal(app.$("issued-guest").hidden, false);
  await app.fire(app.$("issued-enter"), "click");
  assert.equal(app.$("workspace").hidden, false);
  assert.deepEqual(visibleButtons(app.$("navigation")).map(el => el.textContent), ["书架", "我的"]);
  assert.equal(app.$("import-panel").hidden, true);
  await app.click("document", item.id);
  assert.match(app.$("dialog").textContent, /共享给访客的正文/);
  assert.equal(app.$("dialog").querySelector('[data-action="reader-pick"]'), null);
  assert.equal(app.$("reader-share-toggle").hidden, true);
  assert.equal(app.$("reader-personal-toggle").hidden, true);
  await app.click("reader-mark", "0");
  assert.equal(callsFor(app, "reading_save").at(-1).marks.length, 1);
  await app.click("close");
  await app.click("view", "profile");
  assert.equal(app.$("workspace").hidden, false);
  assert.doesNotMatch(app.$("main-list").textContent, /工作台|节目额度|注销|配对/);
  await app.click("access-copy-id");
  assert.deepEqual(app.copied, [guestCaps.member]);
  await app.tick(5000);
  assert.equal(app.$("workspace").hidden, false);
  const allowed = new Set(["join", "capabilities", "shelf", "reader", "versions", "reading_save"]);
  assert.deepEqual(app.calls.filter(call => !allowed.has(call.operation)), []);
});

test("访客阅读时共享被收回立即清空正文，访客账号到期则退出", async () => {
  const item = readingItem("doc", "shared-doc", { body: "将被收回的正文" });
  let granted = true, active = true;
  const app = page(fixture(), op => {
    if (!active) return { status: 403, body: { error: "access_denied" } };
    if (op === "capabilities") return guestCaps;
    if (op === "shelf") return { items: granted ? [item] : [], next: null };
    if (op === "reader") return item;
    if (op === "versions") return granted ? { [item.id]: item.rev } : {};
  });
  await app.connect({ stay: true });
  await app.click("document", item.id);
  assert.match(app.$("dialog").textContent, /将被收回的正文/);
  granted = false;
  await app.tick(5000);
  assert.doesNotMatch(app.document.body.textContent, /将被收回的正文/);
  assert.equal(app.$("workspace").hidden, false);
  await app.click("close");
  await app.click("view", "shelf");
  assert.match(app.$("main-list").textContent, /还没有共享给你的文章/);
  active = false;
  await app.tick(5000);
  assert.equal(app.$("workspace").hidden, true);
  assert.match(app.$("feedback").textContent, /已到期或被收回/);
});

test("恢复码要和原来的令牌一起用，成功后换成新令牌", async () => {
  let fresh = "";
  const app = page(fixture(), (op, body, options) => {
    const bearer = options.headers.Authorization.slice(7);
    if (op === "recover_join") {
      if (bearer !== "old-token" || body.invitation !== "recovery") return { status: 403, body: { error: "invalid_recovery" } };
      fresh = body.next;
      return { status: 502, body: {} }; // The reply is lost after the change was made.
    }
    if (op === "capabilities") return bearer === fresh ? { role: "member", service: "team", member: "m1", subscriptionSources: true } :
      { status: 403, body: { error: "access_denied" } };
  }, false, () => ANY_CREDENTIAL);
  const recover = async old => {
    app.$("recover-token").value = old;
    app.$("recover-code").value = "recovery";
    await app.fire(app.$("recover"), "submit");
  };
  // The new token is on screen before anything is sent.
  await recover("wrong");
  assert.equal(app.calls.length, 0);
  const shown = app.$("recover-chosen").textContent;
  assert.match(shown, /^[A-Za-z0-9_-]{43}$/);
  await recover("wrong");
  assert.match(app.$("feedback").textContent, /与原来的访问令牌不匹配/);
  assert.equal(app.$("recover-code").value, "recovery");
  await recover("old-token");
  assert.equal(fresh, shown);
  assert.equal(app.$("issued-token").textContent, fresh);
  assert.equal(app.$("recover-next").hidden, true);
  assert.equal(app.$("recover-token").value, "");
});

const ownerCaps = { version: 1, role: "owner", service: "team", workspace: "w", member: "owner", paired: false, subscriptionSources: true };
const personA = "a".repeat(32), personB = "b".repeat(32), guestC = "c".repeat(32);

test("所有者在网页邀请、撤回、移除和恢复成员，普通成员没有入口", async () => {
  const people = [{ id: "owner", role: "owner", active: 1, expires: 0, rev: 1 }, { id: personA, role: "member", active: 1, expires: 0, rev: 3 },
    { id: guestC, role: "guest", active: 1, expires: 1900000000, rev: 1 }];
  let invitations = [], role = "owner";
  const app = page(fixture(), (op, body) => {
    if (op === "capabilities") return { ...ownerCaps, role };
    if (op === "shelf") return { items: [], next: null };
    if (op === "devices") return { items: [], requests: [] };
    if (op === "members") return { items: people };
    if (op === "invitations") return { items: invitations };
    if (op === "invite") { invitations = [{ id: "i1", role: body.role, expires: 1900000000 }]; return { id: "i1", invitation: "one-time-code" }; }
    if (op === "withdraw") { invitations = []; return { withdrawn: true }; }
    if (op === "revoke") { Object.assign(people.find(item => item.id === body.id), { active: 0, rev: body.rev + 1 }); return { revoked: true }; }
    if (op === "recover_member") { invitations = [{ id: "i2", role: "member", expires: 1900000000, recovery_member: body.id }]; return { id: "i2", invitation: "recovery-code" }; }
    if (op === "guest_access") return { items: [{ id: "d", title: "给访客的文章", expires: 1900000000 }], other_count: 2 };
  });
  await app.connect();
  await app.click("view", "members");
  const text = () => app.$("main-list").textContent;
  assert.match(text(), /当前成员 · 3 人/);
  assert.equal(app.$("main-list").querySelector('[data-action="access-revoke"][data-value="owner"]'), null);
  const form = app.$("invite-form");
  form.querySelector('[name="role"]').value = "guest";
  await app.fire(form, "submit");
  assert.deepEqual(callsFor(app, "invite"), [{ role: "guest", seconds: 86400 }]);
  assert.equal(app.$("access-code").textContent, "one-time-code");
  // The code does not outlive the page it was shown on.
  await app.click("view", "profile");
  assert.doesNotMatch(app.document.body.textContent, /one-time-code/);
  await app.click("view", "members");
  assert.equal(app.$("access-code"), null);
  await app.click("access-withdraw", "i1");
  assert.equal(callsFor(app, "withdraw").length, 0);
  app.confirmWith(() => true);
  await app.click("access-withdraw", "i1");
  assert.deepEqual(callsFor(app, "withdraw"), [{ id: "i1" }]);
  await app.click("access-granted", guestC);
  assert.match(text(), /给访客的文章[\s\S]*另外共享了 2 篇/);
  await app.click("access-revoke", personA);
  assert.deepEqual(callsFor(app, "revoke"), [{ id: personA, rev: 3 }]);
  assert.match(text(), /已移除的成员/);
  await app.click("access-recover", personA);
  assert.deepEqual(callsFor(app, "recover_member"), [{ id: personA, rev: 4 }]);
  assert.equal(app.$("access-code").textContent, "recovery-code");
  // Once used, the code goes away with the next look at the list.
  invitations = [];
  await app.click("access-refresh");
  assert.equal(app.$("access-code"), null);
  await app.fire(app.$("disconnect"), "click");
  role = "member";
  await app.connect();
  assert.equal(app.$("workbench-navigation").querySelector('[data-value="members"]').hidden, true);
});

test("成员操作遇到冲突时读取最新名单，邀请回复丢失时能看到并撤回", async () => {
  let failure = { status: 409, body: { error: "revision_conflict" } }, invitations = [];
  const app = page(fixture(), op => {
    if (op === "capabilities") return ownerCaps;
    if (op === "shelf") return { items: [], next: null };
    if (op === "members") return { items: [{ id: personA, role: "member", active: 1, expires: 0, rev: 1 }] };
    if (op === "invitations") return { items: invitations };
    if (op === "revoke") return failure;
    if (op === "invite") { invitations = [{ id: "lost", role: "member", expires: 1900000000 }]; return { status: 502, body: {} }; }
  });
  app.confirmWith(() => true);
  await app.connect();
  await app.click("view", "members");
  await app.click("access-revoke", personA);
  assert.match(app.$("feedback").textContent, /记录已变化[\s\S]*名单已刷新/);
  assert.equal(callsFor(app, "members").length, 2);
  await app.fire(app.$("invite-form"), "submit");
  assert.equal(app.$("access-code"), null);
  assert.ok(app.$("main-list").querySelector('[data-action="access-withdraw"][data-value="lost"]'));
});

function sharingPage(caps, extra = {}) {
  const item = readingItem("doc", "mine", { body: "第一段\n\n第二段", owner: caps.member, rev: 4, version: 2, paragraph: 1 });
  let found = { scope: "private", members: [] };
  const app = page({ ...fixture(), service: caps.service }, (op, body) => {
    const own = extra[op]?.(body, item);
    if (own) return own;
    if (op === "capabilities") return caps;
    if (op === "shelf") return { items: [item], next: null };
    if (op === "reader") return item;
    if (op === "versions") return { mine: item.rev };
    if (op === "members") return { items: [{ id: "owner", role: "owner", active: 1, expires: 0 }, { id: personA, role: "member", active: 1, expires: 0 },
      { id: personB, role: "member", active: 0, expires: 0 }, { id: guestC, role: "guest", active: 1, expires: 1900000000 }] };
    if (op === "sharing") return { id: item.id, rev: item.rev, ...found };
    if (op === "share") {
      assert.equal(body.rev, item.rev);
      found = { scope: body.scope, members: (body.members ?? []).map(id => ({ id, expires: 1900000000 })) };
      return { id: item.id, scope: body.scope, rev: ++item.rev };
    }
    if (op === "reading_save") { assert.equal(body.rev, item.rev); return { version: ++item.version }; }
  });
  const open = async () => {
    await app.connect();
    await app.click("view", "shelf");
    await app.click("document", "mine");
    await app.click("reader-panel", "share");
  };
  const choose = scope => {
    for (const box of app.$("reader-share-form").querySelectorAll('[name="scope"]')) box.checked = box.value === scope;
  };
  return { app, item, open, choose, elsewhere: state => { found = state; }, submit: () => app.fire(app.$("reader-share-form"), "submit") };
}

test("所有者在阅读页共享给指定的人、整个团队，再收回，之后仍能保存进度", async () => {
  const { app, item, open, choose, submit } = sharingPage(ownerCaps);
  await open();
  assert.match(app.$("share-state").textContent, /只有你自己/);
  const boxes = [...app.$("reader-share-form").querySelectorAll('[name="person"]')];
  assert.deepEqual(boxes.map(box => box.value), [personA, guestC]);
  choose("member");
  await submit();
  assert.match(app.$("dialog").textContent, /请先选择或填写/);
  for (const box of boxes) box.checked = true;
  let asked = "";
  app.confirmWith(message => { asked = message; return false; });
  await submit();
  assert.match(asked, /共享给 2 人，1 天后失效/);
  assert.equal(callsFor(app, "share").length, 0);
  app.confirmWith(() => true);
  await submit();
  assert.deepEqual(callsFor(app, "share").at(-1), { id: "mine", rev: 4, scope: "member", members: [personA, guestC], seconds: 86400 });
  assert.match(app.$("share-state").textContent, /共享给 2 人/);
  assert.match(app.$("reader-progress").textContent, /第 2 段/);
  await app.click("reader-mark", "0");
  assert.equal(callsFor(app, "reading_save").at(-1).rev, 5);
  choose("team");
  await submit();
  assert.deepEqual(callsFor(app, "share").at(-1), { id: "mine", rev: 5, scope: "team" });
  assert.match(app.$("share-state").textContent, /整个团队/);
  choose("private");
  await submit();
  assert.deepEqual(callsFor(app, "share").at(-1), { id: "mine", rev: 6, scope: "private" });
  assert.equal(item.rev, 7);
  assert.match(app.$("share-state").textContent, /只有你自己/);
});

test("共享后重新读取失败，或在别处更改过，都不显示旧的共享状态", async () => {
  let fail = false;
  const { app, open, choose, submit, elsewhere } = sharingPage(ownerCaps, { reader: () => fail ? { status: 503, body: {} } : null });
  app.confirmWith(() => true);
  await open();
  choose("team");
  fail = true;
  await submit();
  assert.match(app.$("main-list").textContent, /共享中/);
  fail = false;
  await app.click("reader-reload");
  await app.settle();
  assert.match(app.$("share-state").textContent, /整个团队/);
  choose("private");
  await submit();
  assert.match(app.$("share-state").textContent, /只有你自己/);
  assert.doesNotMatch(app.$("main-list").textContent, /共享中/);
  elsewhere({ scope: "team", members: [] });
  choose("private");
  await submit();
  assert.match(app.$("dialog").textContent, /已在别处更改/);
  assert.match(app.$("share-state").textContent, /整个团队/);
});

test("收件人申请注销后，更改共享时不再带上，并说明原因", async () => {
  const { app, open, choose, submit, elsewhere } = sharingPage({ ...ownerCaps, service: "cloud", role: "member", member: personA });
  app.confirmWith(() => true);
  elsewhere({ scope: "member", members: [{ id: personB, expires: 1900000000, suspended: true }, { id: "owner", expires: 1900000000 }] });
  await open();
  assert.match(app.$("share-state").textContent, /共享给 2 人[\s\S]*1 人申请了注销/);
  choose("member");
  await submit();
  assert.deepEqual(callsFor(app, "share").at(-1).members, ["owner"]);
});

test("Cloud 普通成员按编号共享，没有团队选项，也不读取成员名单", async () => {
  const { app, open, choose, submit } = sharingPage({ ...ownerCaps, service: "cloud", role: "member", member: personA },
    { share: body => body.members.includes("nobody") ? { status: 400, body: { error: "invalid_request" } } : null });
  app.confirmWith(() => true);
  await open();
  assert.deepEqual([...app.$("reader-share-form").querySelectorAll('[name="scope"]')].map(box => box.value), ["private", "member"]);
  const field = () => app.$("reader-share-form").querySelector('[name="people"]');
  choose("member");
  field().value = `${personA}\n${personB}`;
  await submit();
  assert.match(app.$("dialog").textContent, /不需要共享给自己/);
  field().value = "nobody";
  await submit();
  assert.match(app.$("dialog").textContent, /编号不存在或已经失效/);
  assert.equal(app.$("workspace").hidden, false);
  field().value = `${personB}\n owner，${personB}`;
  await submit();
  assert.deepEqual(callsFor(app, "share").at(-1).members, [personB, "owner"]);
  assert.equal(callsFor(app, "members").length, 0);
});

test("有没保存的批注时不更改共享，别人的文章没有共享入口", async () => {
  const { app, item, open, choose, submit } = sharingPage(ownerCaps);
  app.confirmWith(() => true);
  await open();
  await app.click("reader-note", "0");
  app.$("reader-note").value = "没写完";
  await app.fire(app.$("reader-note"), "input");
  choose("team");
  await submit();
  assert.match(app.$("dialog").textContent, /没保存的批注/);
  assert.equal(callsFor(app, "share").length, 0);
  assert.equal(app.$("reader-note").value, "没写完");
  await app.click("reader-cancel-note", "0");
  await app.click("close");
  item.owner = personA;
  await app.click("document", "mine");
  assert.equal(app.$("reader-share-toggle").hidden, true);
});

const cloudMember = { ...ownerCaps, service: "cloud", role: "member", member: personA, accountSelfService: true, deletionState: "active", deletionDueAt: 0 };

test("Cloud 成员在网页申请注销要再次输入令牌，之后能看到状态并撤回", async () => {
  const caps = { ...cloudMember };
  const app = page({ ...fixture(), service: "cloud" }, (op, body) => {
    if (op === "capabilities") return caps;
    if (op === "shelf") return { items: [], next: null };
    if (op === "devices") return { items: [], requests: [] };
    if (op === "account_delete_request") {
      assert.deepEqual(body, { primaryToken: "fixture-only", confirm: true });
      Object.assign(caps, { deletionState: "pending", deletionDueAt: 1900000000 });
      return { deletionState: "pending", deletionDueAt: 1900000000 };
    }
    if (op === "account_delete_cancel") {
      Object.assign(caps, { deletionState: "active", deletionDueAt: 0 });
      return { deletionState: "active", deletionDueAt: 0 };
    }
  });
  await app.connect();
  await app.click("view", "profile");
  await app.click("account-delete");
  const submit = async value => {
    app.$("account-delete-token").value = value;
    await app.fire(app.$("account-delete-form"), "submit");
  };
  await submit("wrong");
  assert.match(app.$("dialog").textContent, /令牌不正确/);
  assert.equal(callsFor(app, "account_delete_request").length, 0);
  await submit("fixture-only");
  assert.equal(app.$("workspace").hidden, true);
  assert.equal(app.$("dialog").open, false);
  assert.equal(app.$("suspended").hidden, false);
  assert.match(app.$("suspended").textContent, /正在等待注销/);
  assert.equal(app.$("disconnect").hidden, false);
  // The same state after signing in again.
  const before = app.calls.length;
  await app.fire(app.$("disconnect"), "click");
  assert.equal(app.$("suspended").hidden, true);
  assert.equal(app.$("credentials").hidden, false);
  await app.connect({ stay: true });
  assert.equal(app.$("suspended").hidden, false);
  assert.deepEqual(app.calls.slice(before).map(call => call.operation), ["capabilities"]);
  await app.fire(app.$("suspended-cancel"), "click");
  await app.settle();
  assert.equal(app.$("workspace").hidden, false);
  assert.equal(app.$("suspended").hidden, true);
  Object.assign(caps, { deletionState: "frozen", deletionDueAt: 1000 });
  await app.tick(5000);
  await app.connect({ stay: true });
  assert.match(app.$("suspended").textContent, /账号已冻结/);
  assert.equal(app.$("suspended-cancel").hidden, true);
});

test("导出先核对压缩包，损坏的不保存。Team 没有这个入口", async () => {
  // Written by Python's zipfile, like the service does: documents/0001.md with the text "# a".
  const good = "UEsDBBQAAAAAAAAAIQDHVHtqAwAAAAMAAAARAAAAZG9jdW1lbnRzLzAwMDEubWQjIGFQSwECFAMUAAAAAAAAACEAx1R7agMAAAADAAAAEQAAAAAAAAAAAAAAgAEAAAAAZG9jdW1lbnRzLzAwMDEubWRQSwUGAAAAAAEAAQA/AAAAMgAAAAAA";
  let reply = { zipBase64: good, documents: 1, programs: 0 };
  const caps = { ...cloudMember };
  const app = page({ ...fixture(), service: "cloud" }, op => op === "capabilities" ? caps : op === "account_export" ? reply :
    op === "shelf" ? { items: [], next: null } : op === "devices" ? { items: [], requests: [] } : null);
  await app.connect();
  await app.click("view", "profile");
  await app.click("account-export");
  assert.equal(app.saved.length, 1);
  assert.equal(Buffer.from(await app.saved[0].arrayBuffer()).toString("base64"), good);
  const flipped = Buffer.from(good, "base64");
  flipped[48] ^= 1;
  for (reply of [{ zipBase64: flipped.toString("base64"), documents: 1, programs: 0 }, { zipBase64: good, documents: 2, programs: 0 },
                 { zipBase64: good.slice(0, 40), documents: 1, programs: 0 }, { zipBase64: good, documents: 0, programs: 1 }]) {
    await app.click("account-export");
    assert.match(app.$("feedback").textContent, /导出文件不完整/);
  }
  assert.equal(app.saved.length, 1);
  await app.fire(app.$("disconnect"), "click");
  caps.accountSelfService = false;
  await app.connect();
  await app.click("view", "profile");
  assert.equal(app.document.querySelector('[data-action="account-delete"]'), null);
});

test("Web 和 Mac 使用同一份 Markdown 解析代码", () => {
  const mac = fs.readFileSync(path.join(__dirname, "../apple/macOS/Sources/SparkMac/ReaderAssets/markdown.js"), "utf8");
  assert.ok(fs.readFileSync(path.join(__dirname, "markdown.js"), "utf8").endsWith("*/\n" + mac));
});

test("研究项目：界面不用证券投资的说法", () => {
  const fs = require("node:fs"), path = require("node:path");
  // The holdings file keeps its name, shares are still understood when a pasted list names them, and so is the old name of a topic.
  const words = /证券|投资|持仓|买入|卖出|加仓|减仓|仓位|估值|投委会|尽调|投后|股权|每股|股数|行情|盈亏|内部收益率/;
  for (const name of ["investment.js", "investment-analysis.js", "investment-reviews.js"]) {
    const lines = fs.readFileSync(path.join(__dirname, name), "utf8").split("\n").filter(line => words.test(line) && !line.includes("topicName = "));
    assert.deepEqual(lines, [], name);
  }
});

const markedBody = ["  第一段，先列出两项**安排**。", "- 甲事项\n- 乙事项", "Cafe\u0301 今天开门。", "最后一段，值得留意。"].join("\n\n");
const phoneMark = { section: "body", state: "current", paragraph: 0, start: 9, end: 17, quote: "两项**安排**", note: "手机上写的", updatedAt: 1766540000 };

// A service that keeps exact marks, with the phone as the other device.
function markedReader({ exactMarks = true, marks = { m1: phoneMark }, body = markedBody } = {}) {
  const item = readingItem("doc", "marked-doc", { rev: 4, version: 1, body });
  const state = { item, version: 2, marks: structuredClone(marks), error: null, lose: false, denied: false, receipts: new Map() };
  const app = page(fixture(), (op, sent) => {
    if (op === "capabilities") return { version: 1, subscriptionSources: true, service: "team", role: "member", workspace: "w",
      member: "me", paired: false, continuity: { version: 1, personal: true, exactMarks } };
    if (op === "shelf") return { items: [item], next: null };
    if (op === "reader") return item;
    if (op === "versions") return { [item.id]: item.rev };
    if (op === "reading_save") return { version: ++item.version };
    if (op === "personal_get") return { version: state.version, rev: item.rev, fields: Object.keys(state.marks).length ? { marksByID: state.marks } : {} };
    if (op !== "personal_patch") return;
    if (state.denied) return { status: 404, body: { error: "not_found" } };
    if (state.error) return { status: state.error, body: { error: state.reason ?? "fixture_error" } };
    if (!state.receipts.has(sent.request)) {
      if (sent.baseVersion !== state.version || sent.sourceRev !== item.rev) return { status: 409, body: { error: "revision_conflict" } };
      for (const path of sent.remove ?? []) delete state.marks[path.replace("marksByID.", "")];
      for (const [id, mark] of Object.entries(sent.set?.marksByID ?? {})) {
        if (!mark.quote && !state.marks[id]) return { status: 409, body: { error: "revision_conflict" } };
        state.marks[id] = { state: "current", ...state.marks[id], ...mark, updatedAt: 1766540001 };
      }
      state.receipts.set(sent.request, { version: ++state.version, confirmedAt: 1 });
    }
    if (state.lose) throw new TypeError("connection lost");
    return state.receipts.get(sent.request);
  });
  const open = async () => { await app.connect(); await app.click("view", "shelf"); await app.click("document", item.id); };
  // Selects the first piece of text that contains the words.
  const select = async (words, from = 0, to = from) => {
    const find = (index, end) => {
      const nodes = [], visit = node => { if (node.nodeType === 3) nodes.push(node); else [...node.childNodes].forEach(visit); };
      visit(app.$(`reader-p-${index}`).querySelector(".reader-text"));
      const word = Array.isArray(words) ? words[end ? 1 : 0] : words, node = nodes.find(each => each.data.includes(word));
      return [node, node.data.indexOf(word) + (end ? word.length : 0)];
    };
    const [[startContainer, startOffset], [endContainer, endOffset]] = [find(from, false), find(to, true)];
    app.document.getSelection = () => ({ isCollapsed: false, rangeCount: 1, removeAllRanges() { app.document.getSelection = () => null; },
      getRangeAt: () => ({ startContainer, startOffset, endContainer, endOffset }) });
    await app.fire(app.document, "selectionchange");
    await app.flushTimers();
    assert.equal(app.$("exact-bar").hidden, false);
  };
  const write = async text => { app.$("exact-note").value = text; await app.fire(app.$("exact-note"), "input"); };
  const painted = id => app.document.querySelectorAll(`#reader-scroll [data-exact="${id}"]`).map(piece => piece.textContent).join("");
  const patches = () => callsFor(app, "personal_patch");
  return { app, state, open, select, write, painted, patches, save: () => app.fire(app.$("exact-form"), "submit") };
}

test("精确划线：显示手机的划线和笔记，列表能定位", async () => {
  const { app, open, painted } = markedReader();
  await open();
  assert.equal(painted("m1"), "两项安排");
  // The column holds the words. The text shows the colour only.
  assert.equal(app.$("reader-side").contains(app.$("reader-marks")), true);
  assert.match(app.$("reader-marks").textContent, /笔记 1\s*两项安排批注手机上写的\s*改笔记/);
  assert.equal(app.$("reader-p-0").querySelector("[data-exact-notes]").textContent, "");
  assert.equal(app.$("reader-marks-toggle").hidden, true);
  // Without the column they stand after the text, and beside the paragraph.
  await app.fire(app.$("reader-side-toggle"), "click");
  assert.equal(app.$("reader-side").hidden, true);
  assert.equal(app.$("reader-notes").contains(app.$("reader-marks")), true);
  assert.match(app.$("reader-p-0").querySelector("[data-exact-notes]").textContent, /两项安排批注手机上写的/);
  assert.equal(painted("m1"), "两项安排");
  assert.equal(app.$("reader-marks-toggle").textContent, "划线 1");
  await app.fire(app.$("reader-side-toggle"), "click");
  assert.equal(app.$("reader-side").contains(app.$("reader-marks")), true);
  await app.click("exact-go", "m1");
  assert.equal(painted("m1"), "两项安排");
});

test("精确划线：选中的文字换算成 Markdown 原文的位置，跨段每段一条", async () => {
  const { app, state, open, select, painted } = markedReader({ marks: {} });
  await open();
  const added = async work => {
    const before = new Set(Object.keys(state.marks));
    await work();
    await app.click("exact-mark");
    return Object.entries(state.marks).filter(([id]) => !before.has(id));
  };
  const places = marks => marks.map(([, { paragraph, start, end, quote, note }]) => ({ paragraph, start, end, quote, note }));
  let marks = await added(() => select(["两项", "安排"]));
  assert.deepEqual(places(marks), [{ paragraph: 0, start: 9, end: 17, quote: "两项**安排**", note: "" }]);
  assert.equal(painted(marks[0][0]), "两项安排");
  // The spaces before a paragraph count, and a decomposed letter counts once.
  marks = await added(() => select("今天", 2));
  assert.deepEqual(places(marks), [{ paragraph: 2, start: 5, end: 7, quote: "今天", note: "" }]);
  marks = await added(() => select(["乙事项", "最后一段"], 1, 3));
  assert.deepEqual(places(marks), [
    { paragraph: 1, start: 8, end: 11, quote: "乙事项", note: "" },
    { paragraph: 2, start: 0, end: 10, quote: "Café 今天开门。", note: "" },
    { paragraph: 3, start: 0, end: 4, quote: "最后一段", note: "" }
  ]);
  assert.equal(app.$("reader-marks-toggle").textContent, "划线 5");
});

test("精确划线：写笔记、改笔记和删除都写回服务，与个人状态共用版本", async () => {
  const { app, state, open, select, write, save, patches, painted } = markedReader();
  await open();
  await select("值得", 3);
  await app.click("exact-write");
  await write("  网页写的  ");
  await save();
  const [id] = Object.keys(state.marks).filter(key => key !== "m1");
  assert.equal(state.marks[id].note, "网页写的");
  assert.deepEqual(patches().at(-1).set, { marksByID: { [id]: { note: "网页写的" } } });
  app.$("reader-personal-starred").checked = true;
  await app.fire(app.$("reader-personal-form"), "submit");
  assert.equal(patches().at(-1).baseVersion, 4);
  let asked = 0;
  app.confirmWith(() => { asked++; return true; });
  await app.click("exact-edit", "m1");
  await app.click("exact-remove", "m1");
  assert.equal(asked, 1);
  assert.deepEqual(patches().at(-1).remove, ["marksByID.m1"]);
  assert.equal(patches().at(-1).baseVersion, 5);
  assert.equal(painted("m1"), "");
  assert.deepEqual(Object.keys(state.marks), [id]);
});

test("精确划线：两边都改过的笔记两份都留，别处改过的不删除，别处删除的可以恢复", async () => {
  const { app, state, open, write, save } = markedReader();
  await open();
  const elsewhere = change => { change(state.marks); state.version++; };
  await app.click("exact-edit", "m1");
  await write("网页改的");
  elsewhere(marks => { marks.m1.note = "手机又改了"; });
  await save();
  assert.deepEqual(Object.values(state.marks).map(mark => [mark.start, mark.note]), [[9, "手机又改了"], [9, "网页改的"]]);
  assert.match(app.$("exact-status").textContent, /两份都留着/);
  app.confirmWith(() => true);
  await app.click("exact-edit", "m1");
  elsewhere(marks => { marks.m1.note = "手机第三次改"; });
  await app.click("exact-remove", "m1");
  assert.equal(state.marks.m1.note, "手机第三次改");
  assert.match(app.$("exact-status").textContent, /没有删除/);
  await app.click("exact-edit", "m1");
  await write("还想写");
  elsewhere(marks => { delete marks.m1; });
  await save();
  assert.deepEqual([state.marks.m1.quote, state.marks.m1.note], ["两项**安排**", "还想写"]);
});

test("精确划线：没有保存的内容留着，关闭后再打开会补发，丢了回执不会重复", async () => {
  const { app, state, open, select, painted, patches } = markedReader({ marks: {} });
  await open();
  state.error = 503;
  await select("值得", 3);
  await app.click("exact-mark");
  assert.match(app.$("reader-marks-toggle").textContent, /划线 1 · 未保存/);
  assert.deepEqual(state.marks, {});
  await app.click("close");
  assert.equal(app.$("dialog").open, false);
  state.error = null;
  state.lose = true;
  await app.click("document", state.item.id);
  assert.equal(Object.keys(state.marks).length, 1);
  assert.match(app.$("reader-marks-toggle").textContent, /未保存/);
  state.lose = false;
  await app.click("exact-retry");
  assert.equal(app.$("reader-marks-toggle").textContent, "划线 1");
  assert.equal(Object.keys(state.marks).length, 1);
  assert.equal(patches().at(-1).request, patches().at(-2).request);
  assert.equal(painted(Object.keys(state.marks)[0]), "值得");
});

test("精确划线：原文改过的位置由本人确认，找不到的列为待核对，仍可改笔记", async () => {
  const { app, state, open, write, save, painted, patches } = markedReader({ marks: {
    m1: { ...phoneMark, state: "moved" }, gone: { section: "body", state: "changed", quote: "删掉的话", note: "旧笔记", updatedAt: 1 }
  } });
  await open();
  assert.equal(app.$("reader-marks-toggle").textContent, "划线 2 · 待核对 2");
  assert.equal(painted("m1"), "两项安排");
  await app.click("exact-confirm", "m1");
  assert.deepEqual(patches().at(-1).set.marksByID.m1, { section: "body", paragraph: 0, start: 9, end: 17, quote: "两项**安排**", note: "手机上写的" });
  assert.equal(app.$("reader-marks-toggle").textContent, "划线 2 · 待核对 1");
  await app.click("exact-edit", "gone");
  await write("改过的旧笔记");
  await save();
  assert.deepEqual(patches().at(-1).set, { marksByID: { gone: { note: "改过的旧笔记" } } });
  assert.match(app.$("reader-marks").textContent, /待核对：原文已经改动/);
});

test("精确划线：正文在别处更新后不用旧位置，没保存的文字可以复制", async () => {
  const { app, state, open, select, painted } = markedReader();
  await open();
  state.item.rev = 5;
  state.item.body = "新的正文。";
  await select("值得", 3);
  await app.click("exact-mark");
  assert.equal(painted("m1"), "");
  assert.match(app.$("exact-status").textContent, /重新打开/);
  assert.equal(app.$("reader-marks").querySelector("[data-exact-kept]").value, "值得");
  await app.click("reader-reload");
  assert.match(app.$("reader-scroll").textContent, /新的正文/);
  assert.equal(app.$("reader-marks").querySelector("[data-exact-kept]").value, "值得");
});

test("精确划线：失去权限时一起清除，旧服务不显示", async () => {
  const { app, state, open, select } = markedReader();
  await open();
  state.denied = true;
  await select("值得", 3);
  await app.click("exact-mark");
  assert.doesNotMatch(app.$("dialog").textContent, /值得|两项|手机上写的/);
  const old = markedReader({ exactMarks: false });
  await old.open();
  assert.equal(old.app.$("reader-marks-toggle").hidden, true);
  assert.equal(old.painted("m1"), "");
});

test("精确划线：另一台设备的改动在回到页面时出现，正在写的笔记不受影响", async () => {
  const { app, state, open, write, painted } = markedReader();
  await open();
  state.marks.m2 = { ...phoneMark, paragraph: 3, start: 5, end: 9, quote: "值得留意", note: "" };
  state.version++;
  await app.fire(app.document, "visibilitychange");
  assert.equal(painted("m2"), "值得留意");
  await app.click("exact-edit", "m1");
  await write("写到一半");
  delete state.marks.m2;
  state.version++;
  await app.fire(app.document, "visibilitychange");
  assert.equal(app.$("exact-note").value, "写到一半");
  assert.equal(painted("m2"), "值得留意");
});

test("精确划线：没发出的笔记接着改，仍是同一条", async () => {
  const { app, state, open, write, save } = markedReader();
  await open();
  state.error = 503;
  for (const words of ["第一稿", "第二稿"]) {
    await app.click("exact-edit", "m1");
    await write(words);
    await save();
  }
  state.error = null;
  await app.click("exact-retry");
  assert.deepEqual(Object.entries(state.marks).map(([id, mark]) => [id, mark.note]), [["m1", "第二稿"]]);
  assert.doesNotMatch(app.$("exact-status").textContent, /另一台设备/);
});

test("精确划线：存储空间满时说明原因，写的字留着", async () => {
  const { app, state, open, write, save } = markedReader();
  await open();
  state.error = 413;
  state.reason = "storage_limit";
  await app.click("exact-edit", "m1");
  await write("写不下了");
  await save();
  assert.match(app.$("exact-status").textContent, /存储空间已满/);
  assert.match(app.$("reader-marks").querySelector("[data-exact-kept]").value, /写不下了/);
});

test("精确划线：打开末尾有空行的笔记不算改动", async () => {
  const { app, open, save, patches } = markedReader({ marks: { m1: { ...phoneMark, note: "手机上写的\n" } } });
  await open();
  await app.click("exact-edit", "m1");
  assert.equal(app.$("reader-marks-toggle").textContent, "划线 1");
  await save();
  assert.equal(patches().length, 0);
});

test("精确划线：选区停在下一段开头时，不划下一段", async () => {
  const { app, state, open, select } = markedReader({ marks: {} });
  await open();
  await select("值得", 3);
  const box = app.$("reader-p-2").querySelector(".reader-text");
  const range = { startContainer: box, startOffset: 0, endContainer: app.$("reader-p-3"), endOffset: 0 };
  app.document.getSelection = () => ({ isCollapsed: false, rangeCount: 1, removeAllRanges() {}, getRangeAt: () => range });
  await app.fire(app.document, "selectionchange");
  await app.flushTimers();
  await app.click("exact-mark");
  assert.deepEqual(Object.values(state.marks).map(mark => mark.paragraph), [2]);
});

test("精确划线：一段里划了很多条以后，还能继续划", () => {
  const part = { addEventListener() {} }, context = vm.createContext({ document: part });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "exact-marks.js"), "utf8"), context);
  const line = "这里有**重点**和[链接](https://example.com/a/long/address)。", shown = "这里有重点和链接。".length;
  const map = context.createExactMarks({ $: () => part, button: () => "" })
    .sourceMap(line.repeat(120), text => text.replace(/\*\*|\]\([^)]*\)|\[/g, ""));
  const missed = Array.from({ length: 120 }, (_, i) => i).filter(i => !map.toSource(i * shown + 1, i * shown + 6));
  assert.deepEqual(missed, []);
});

test("Cloud 所有者看到用量和昵称，能更改上限、判定昵称归属，Team 没有这些操作", async () => {
  const people = [{ id: "owner", role: "owner", active: 1, expires: 0, stored: 0, storageLimit: null, names: [] },
    { id: personA, role: "member", active: 1, expires: 0, rev: 1, stored: 1.5 * 1024 ** 3, storageLimit: 2 * 1024 ** 3, names: ["<b>小云"], storageOwn: true },
    { id: guestC, role: "guest", active: 1, expires: 1900000000, rev: 1, stored: 0, storageLimit: 2 * 1024 ** 3, names: [] }];
  const open = cloud => page({ ...fixture(), service: cloud ? "cloud" : "team" }, op => {
    if (op === "capabilities") return { ...ownerCaps, service: cloud ? "cloud" : "team" };
    if (op === "shelf") return { items: [], next: null };
    if (op === "devices") return { items: [], requests: [] };
    if (op === "members") return cloud ? { items: people, storageLimit: 2 * 1024 ** 3 } : { items: people.map(({ id, role, active, expires }) => ({ id, role, active, expires })) };
    if (op === "invitations") return { items: [] };
    if (op === "storage_limit" || op === "nickname_assign") return { id: "" };
  });
  const app = open(true);
  await app.connect();
  await app.click("view", "members");
  const list = app.$("main-list");
  assert.match(list.textContent, /每位成员最多存 2 GB[\s\S]*广场昵称 <b>小云 · 已存 1.5 GB，上限 2 GB/);
  assert.equal(list.querySelector("b"), null);
  assert.equal(list.querySelector(`[data-action="access-limit"][data-value="${guestC}"]`), null);
  const save = async value => {
    app.$("limit-form").querySelector('[name="size"]').value = value;
    await app.fire(app.$("limit-form"), "submit");
  };
  await app.click("access-limit", personA);
  assert.equal(app.$("limit-form").querySelector('[name="size"]').getAttribute("value"), "2");
  await save("-1");
  assert.equal(callsFor(app, "storage_limit").length, 0);
  await save("0.5");
  assert.equal(app.$("dialog").open, false);
  await app.click("access-limit", personA);
  await save("");
  await app.click("access-limit", "");
  await save("3");
  assert.deepEqual(callsFor(app, "storage_limit"), [{ id: personA, bytes: 1024 ** 3 / 2 }, { id: personA, bytes: null }, { bytes: 3 * 1024 ** 3 }]);
  await app.click("access-name", personA);
  app.$("name-form").querySelector('[name="nickname"]').value = " 小明 ";
  await app.fire(app.$("name-form"), "submit");
  assert.deepEqual(callsFor(app, "nickname_assign"), [{ name: "小明", id: personA, confirm: true }]);
  await app.click("access-name", "owner");
  assert.match(app.$("dialog").textContent, /收归自己/);
  const team = open(false);
  await team.connect();
  await team.click("view", "members");
  assert.match(team.$("main-list").textContent, /当前成员 · 3 人/);
  assert.doesNotMatch(team.$("main-list").textContent, /存储上限|昵称归属|已存/);
});

test("Cloud 成员能查看已用空间，空间已满和昵称被占用时说明原因", async () => {
  const app = page({ ...fixture(), service: "cloud" }, op => {
    if (op === "capabilities") return { ...cloudMember, memberStorage: true };
    if (op === "shelf") return { items: [], next: null };
    if (op === "devices") return { items: [], requests: [] };
    if (op === "storage") return { used: 5 * 1024 ** 2, limit: 2 * 1024 ** 3 };
  });
  await app.connect();
  await app.click("view", "profile");
  await app.click("account-storage");
  assert.match(app.$("feedback").textContent, /已用 5 MB，上限 2 GB/);

  const state = publicFixture();
  await state.app.connect();
  await state.app.click("view", "shelf");
  await state.app.click("view", "square");
  const publishAs = async (name, error, status) => {
    state.fail = op => op === "publication_publish" ? { status, body: { error } } : null;
    await state.app.click("compose-new");
    const form = state.app.$("compose-form");
    for (const [key, value] of Object.entries({ title: "t", nickname: name, text: "x" })) form.querySelector(`[name="${key}"]`).value = value;
    form.querySelector("[name=rights]").checked = true;
    await state.app.fire(form, "submit");
    await state.app.click("compose-publish");
    return state.app.$("dialog").textContent;
  };
  assert.match(await publishAs("小云", "nickname_taken", 400), /已经有人用了，没有发布/);
  // The draft can still be edited.
  assert.ok(state.app.$("dialog").querySelector('[data-action="compose-edit"]'));
  state.app.confirmWith(() => true);
  assert.match(await publishAs("小明", "storage_limit", 413), /存储空间已满，没有保存/);
  // A lost reply locks the draft until the service says that nothing was published.
  await publishAs("小明", "internal", 500);
  assert.equal(state.app.$("dialog").querySelector('[data-action="compose-edit"]'), null);
  state.fail = op => op === "publication_publish" ? { status: 400, body: { error: "nickname_taken" } } : null;
  await state.app.click("compose-publish");
  assert.match(state.app.$("dialog").textContent, /已经有人用了/);
  assert.ok(state.app.$("dialog").querySelector('[data-action="compose-edit"]'));
});

test("广场只对所有者显示发布者编号", async () => {
  const state = publicFixture({ role: "owner", publicManage: true }), { app } = state;
  const post = { kind: "clip", title: "t", text: "x", nickname: "n", created: 1, withdrawn: 0 };
  state.posts.push({ ...post, id: "p1", seq: 1, author: personA }, { ...post, id: "p2", seq: 2, author: "me" }, { ...post, id: "p3", seq: 3 });
  await app.connect();
  await app.click("view", "shelf");
  await app.click("view", "square");
  const cards = Array.from(app.document.querySelectorAll(".public-card"), card => card.textContent);
  assert.match(cards[0], new RegExp(`发布者 ${personA}`));
  assert.match(cards[1], /由你发布/);
  assert.doesNotMatch(cards[2], /发布者/);
});

test("成员选择自己的模型，写小结前说明由谁收费，并带上看到的模型", async () => {
  const free = { paidModel: false, modelCost: 0, audioUploadBytes: 0, result: "private" };
  let model = "";
  const job = { id: "job1", state: "done", stage: "summarize", revision: 1, canSummarize: true, transcript: "正文", summary: null,
    execution: { location: "cloud", waitReason: "", actions: ["status", "reader"] } };
  const app = page({ ...fixture(), service: "cloud" }, (op, body) => {
    if (op === "capabilities") return { ...cloudMember, memberModels: true, episode: true, taskExecution: true, remaining: 5, quota: 10,
      episodeTerms: model ? { ...free, paidModel: true, payer: "member", provider: "openrouter", model } : free };
    if (op === "shelf") return { items: [], next: null };
    if (op === "devices") return { items: [], requests: [] };
    if (op === "model_settings") return { provider: "", model: "", base: "", automatic: false, saved: false };
    if (op === "model_save") { model = body.model; return { ...body, key: undefined, saved: true }; }
    if (op === "model_test") return { ok: false, reason: "model_credit" };
    if (op === "jobs") return { items: [job] };
    if (op === "status") return job;
    if (op === "retry") return { ...job, state: "queued", canSummarize: false };
  });
  await app.connect();
  await app.click("view", "profile");
  assert.match(app.$("main-list").textContent, /还没有选模型/);
  await app.click("model-edit");
  const form = app.$("model-form"), field = name => form.querySelector(`[name="${name}"]`);
  field("model").value = "some/model";
  await app.fire(form, "submit");
  assert.equal(callsFor(app, "model_save").length, 0);
  field("key").value = "sk-secret-1";
  await app.fire(form, "submit");
  assert.deepEqual(callsFor(app, "model_save"), [{ provider: "openrouter", model: "some/model", base: "", automatic: false, key: "sk-secret-1" }]);
  assert.match(app.$("main-list").textContent, /现在使用 some\/model/);
  assert.doesNotMatch(app.$("main-list").textContent + app.$("dialog").textContent, /sk-secret/);
  await app.click("model-test");
  assert.match(app.$("feedback").textContent, /余额不足/);
  await app.click("view", "jobs");
  await app.click("job", "job1");
  job.mostCalls = 44;
  await app.click("prepare-retry", "job1");
  assert.match(app.$("dialog").textContent, /由 some\/model 翻译和写小结，费用由模型服务商向你收取/);
  assert.match(app.$("dialog").textContent, /最多发 44 次模型请求/);
  await app.click("retry", "job1");
  assert.deepEqual(callsFor(app, "retry"), [{ id: "job1", model: "some/model" }]);
});

test("添加代取字幕的电脑时密钥只显示一次，离开或撤销后不再显示", async () => {
  let items = [];
  const app = page({ ...fixture(), service: "cloud" }, op => {
    if (op === "capabilities") return { ...cloudMember, memberModels: true };
    if (op === "shelf") return { items: [], next: null };
    if (op === "devices") return { items: [], requests: [] };
    if (op === "relays") return { items, waiting: items.length, everybody: false };
    if (op === "relay_add") { items = [{ id: "r1", label: "<b>书房", created: 1, seen: 0 }]; return { id: "r1", key: "relay-secret" }; }
    if (op === "relay_remove") { items = []; return { items, waiting: 0, everybody: false }; }
  });
  await app.connect();
  await app.click("view", "profile");
  await app.click("relay-add");
  app.$("relay-form").querySelector('[name="label"]').value = " <b>书房 ";
  await app.fire(app.$("relay-form"), "submit");
  assert.deepEqual(callsFor(app, "relay_add"), [{ label: "<b>书房" }]);
  assert.equal(app.$("relay-key").textContent, "relay-secret");
  assert.match(app.$("main-list").textContent, /<b>书房\s+还没有连上[\s\S]*有 1 期节目在等代取/);
  await app.click("relay-copy");
  assert.deepEqual(app.copied, ["relay-secret"]);
  await app.click("view", "jobs");
  await app.click("view", "profile");
  assert.doesNotMatch(app.$("main-list").textContent, /relay-secret/);
  app.confirmWith(() => true);
  await app.click("relay-remove", "r1");
  assert.deepEqual(callsFor(app, "relay_remove"), [{ id: "r1" }]);
  assert.match(app.$("main-list").textContent, /还没有添加/);
});

const shelfCaps = { version: 1, service: "team", workspace: "w", member: "me", role: "member", paired: false, subscriptionSources: true, reading: true,
  continuity: { version: 1, personal: true, recent: true }, library: { version: 1, labels: true, filters: true, lists: true, brief: true } };
const labelled = (id, extra = {}) => ({ kind: "doc", id, title: `标题 ${id}`, rev: 3, updated: 1760000000, owner: "me", shared: false,
  category: "论文", source: "arXiv", summary: `摘要 ${id}`, read: false, starred: false, later: false, notes: 0, ...extra });
const shelfFacets = { total: 5, mine: 4, categories: [{ name: "论文", count: 3 }, { name: "", count: 2 }], sources: [{ name: "arXiv", count: 3 }],
  lists: { starred: 1, later: 0, unread: 4, notes: 1 } };
function storage() {
  const values = new Map();
  return { getItem: key => values.get(key) ?? null, setItem: (key, value) => values.set(key, String(value)), removeItem: key => values.delete(key), values };
}

test("书架显示摘要、分类和来源，侧栏的收藏按服务的筛选打开", async () => {
  const app = page(fixture(), op => ({ capabilities: shelfCaps, shelf_facets: shelfFacets,
    shelf: { items: [labelled("a", { notes: 2, read: true }), labelled("b", { title: "<b>乙</b>" })], next: null },
    brief: { today: 1, total: 0, unread: 0, items: [], edition: null }, continuity_list: { items: [] } })[op]);
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0 });
  assert.match(app.$("main-list").textContent, /摘要 a[\s\S]*arXiv[\s\S]*2 条笔记[\s\S]*读过/);
  assert.equal(app.$("main-list").querySelector("h3 b"), null);
  await app.click("shelf-category", "论文");
  await app.fire(app.$("main-list").querySelector('[data-action="shelf-unread"]'), "click");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0, category: "论文", list: "unread" });
  await app.click("shelf-list", "starred");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0, list: "starred" });
  assert.equal(app.$("workspace-title").textContent, "星标");
  assert.equal(app.$("navigation").querySelector('[aria-current="page"]'), null);
  await app.click("shelf-source", "arXiv");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0, source: "arXiv" });
  await app.click("view", "shelf");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0 });
  assert.equal(app.$("workspace-title").textContent, "书架");
});

test("列表里点星标立即保存，别的设备先改过时重试一次，失败不改显示", async () => {
  let version = 4, conflicts = 1, refuse = false;
  const app = page(fixture(), (op, body) => {
    if (op === "personal_get") return { version, fields: {} };
    if (op === "personal_patch") {
      if (refuse) return { status: 503, body: { error: "busy" } };
      if (conflicts-- > 0) { version = 5; return { status: 409, body: { error: "revision_conflict" } }; }
      return { version: body.baseVersion + 1 };
    }
    return { capabilities: shelfCaps, shelf_facets: shelfFacets, shelf: { items: [labelled("a")], next: null },
      brief: { today: 1, total: 0, unread: 0, items: [], edition: null }, continuity_list: { items: [] } }[op];
  });
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  const flag = name => [...app.$("main-list").querySelectorAll('[data-action="shelf-flag"]')].find(el => JSON.parse(el.dataset.value)[2] === name);
  await app.fire(flag("starred"), "click");
  await app.settle();
  const sent = callsFor(app, "personal_patch");
  assert.deepEqual(sent.map(({ request, ...body }) => body), [4, 5].map(baseVersion =>
    ({ target: { kind: "doc", id: "a" }, sourceRev: 3, baseVersion, set: { starred: true }, remove: [] })));
  assert.equal(flag("starred").getAttribute("aria-pressed"), "true");
  refuse = true;
  await app.fire(flag("later"), "click");
  await app.settle();
  assert.equal(flag("later").getAttribute("aria-pressed"), "false");
  assert.match(app.$("feedback").textContent, /服务暂不可用/);
});

const homeCaps = { ...shelfCaps, library: { ...shelfCaps.library, home: true } };
const homeFacets = { total: 6, mine: 5, categories: [{ name: "论文", count: 3, unread: 2 }, { name: "报告", count: 1, unread: 1 }, { name: "", count: 2, unread: 2 }],
  sources: [{ name: "arXiv", count: 3 }], lists: { starred: 1, later: 0, unread: 5, notes: 1 } };
const noon = new Date().setHours(12, 0, 0, 0) / 1000;
function firstPages(reply = () => undefined, narrow = false, kept) {
  const batches = [["p1", "p2", "p3"], ["p4"], []];
  const app = page(fixture(), (op, body) => reply(op, body) ?? ({ capabilities: homeCaps, shelf_facets: homeFacets, continuity_list: { items: [] },
    shelf: { items: [["left", noon], ["p1", noon - 1], ["new", noon - 2], ["mine", noon - 3, "报告"], ["old", noon - 86400], ["p4", noon - 86401]].map(([id, updated, category = "论文"]) =>
      labelled(id, { updated, category })), next: null },
    home: { picks: batches[Math.min(2, body.passed?.length ? body.passed.length === 3 ? 1 : 2 : 0)].map(id => labelled(id, { reason: "常读这个来源" })),
      recent: [labelled("seen")], resume: { ...labelled("left"), progress: 0.4 } },
    brief: { today: 1, total: 3, unread: 2, items: [labelled("lead")], edition: null } })[op], narrow, undefined, undefined, undefined, kept);
  const text = place => app.$(place).textContent;
  return { app, text };
}

test("今天先继续阅读，再按天列出最新，推荐和分类在右栏，换下来的回到列表", async () => {
  const { app, text } = firstPages();
  await app.connect({ stay: true });
  await app.settle();
  assert.match(text("main-list"), /\d+ 月 \d+ 日，4 篇未读[\s\S]*今日简报[\s\S]*继续阅读\s*标题 left[\s\S]*最新\s*标题 new[\s\S]*昨天\s*标题 old/);
  assert.equal(app.$("main-list").querySelector("progress").getAttribute("value"), "0.4");
  // Neither what stands elsewhere on the page nor the person's own reports.
  assert.doesNotMatch(text("main-list"), /标题 (p1|mine)/);
  assert.match(text("page-side"), /推荐\s*换一批\s*标题 p1[\s\S]*标题 p3[\s\S]*分类[\s\S]*论文\s*2 篇未读/);
  await app.click("shelf-others");
  assert.deepEqual(callsFor(app, "home").at(-1).passed.map(item => item.id), ["p1", "p2", "p3"]);
  assert.match(text("main-list"), /标题 p1/);
  assert.doesNotMatch(text("main-list"), /标题 p4/);
  // After the last ones it begins anew.
  await app.click("shelf-others");
  assert.deepEqual(callsFor(app, "home").slice(-2).map(call => call.passed.length), [4, 0]);
  assert.match(text("page-side"), /标题 p1/);
  await app.click("shelf-go", "论文");
  assert.deepEqual([callsFor(app, "shelf").at(-1).category, app.$("workspace-title").textContent], ["论文", "书架"]);
});

test("窗口窄时推荐在正文里，右栏的内容接在后面；收起右栏和侧栏会记住", async () => {
  const narrow = firstPages(undefined, true);
  await narrow.app.connect({ stay: true });
  await narrow.app.settle();
  assert.match(narrow.text("main-list"), /继续阅读[\s\S]*推荐[\s\S]*摘要 p1[\s\S]*最新/);
  assert.match(narrow.text("page-side"), /^\s*分类/);
  assert.equal(narrow.app.$("column-toggle").hidden, true);
  const kept = { session: storage(), local: storage() };
  const { app, text } = firstPages(undefined, false, kept);
  await app.connect({ stay: true });
  await app.settle();
  await app.click("column");
  assert.equal(app.$("page-side").hidden, true);
  assert.match(text("main-list"), /推荐[\s\S]*摘要 p1/);
  await app.click("nav");
  assert.equal(app.document.body.classList.contains("alone"), true);
  assert.deepEqual(["nav", "side"].map(name => kept.local.values.get(`spark.${name}`)), ["off", "off"]);
  await app.click("column");
  assert.equal(app.$("page-side").hidden, false);
  await app.fire(app.$("disconnect"), "click");
  assert.deepEqual([app.$("column-toggle").hidden, app.$("page-side").textContent], [true, ""]);
});

test("书架写明篇数和未读，可以换顺序，侧栏的每一项是单独的一页", async () => {
  const { app, text } = firstPages();
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  await app.settle();
  const status = () => app.document.querySelector(".page-status span").textContent;
  assert.equal(status(), "6 篇，5 篇未读");
  assert.match(text("page-side"), /最近打开\s*标题 seen[\s\S]*推荐/);
  await app.click("shelf-category", "论文");
  assert.equal(status(), "3 篇，2 篇未读");
  const change = async (name, value) => {
    const select = app.document.querySelector(`[data-shelf-filter="${name}"]`);
    select.value = value;
    await app.fire(select, "change");
    await app.settle();
  };
  await change("sort", "title");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0, category: "论文", sort: "title" });
  await app.click("shelf-shared");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0, owned: "others" });
  assert.deepEqual([app.$("workspace-title").textContent, status()], ["与我共享", "1 篇"]);
  assert.equal(app.document.querySelector(".shelf-tabs"), null);
  // Narrowed by a category it stays the same page.
  await change("category", "论文");
  assert.equal(app.$("workspace-title").textContent, "与我共享");
  await app.click("shelf-clear");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0, owned: "others" });
  await app.click("shelf-list", "starred");
  await change("category", "论文");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0, category: "论文", list: "starred" });
  assert.equal(app.$("workspace-title").textContent, "星标");
  await app.click("shelf-clear");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "", after: "", today: 0, list: "starred" });
  await app.click("shelf-list", "recent");
  assert.equal(app.document.querySelector('[data-shelf-filter="sort"]'), null);
  assert.equal(app.$("workspace-title").textContent, "最近阅读");
});

test("在任何页面都能搜索；今日简报是单独一页；服务没有回答推荐时列表照常", async () => {
  let broken = true;
  const { app, text } = firstPages(op => op === "home" || op === "brief" && broken ? { status: 503, body: { error: "busy" } } : undefined);
  await app.connect({ stay: true });
  await app.settle();
  assert.match(text("main-list"), /最新\s*标题 left/);
  await app.click("view", "brief");
  await app.settle();
  assert.match(text("main-list"), /服务暂不可用[\s\S]*重试/);
  broken = false;
  await app.click("shelf-brief");
  assert.deepEqual(Object.keys(callsFor(app, "brief")[0]), ["today"]);
  assert.match(text("main-list"), /今天更新了 3 篇[\s\S]*2 篇没读[\s\S]*标题 lead/);
  assert.equal(app.$("navigation").querySelector('[aria-current="page"]').dataset.value, "today");
  await app.click("view", "jobs");
  app.$("shelf-query").value = "电力";
  await app.fire(app.$("shelf-form"), "submit");
  assert.equal(app.$("workspace-title").textContent, "书架");
  assert.deepEqual(callsFor(app, "shelf").at(-1), { query: "电力", after: "", today: 0 });
  assert.match(app.document.querySelector(".page-status").textContent, /「电力」，6 篇/);
});

test("书架空着时给三个入口，写随手记可以直接开始", async () => {
  const { app, text } = firstPages(op => ({ shelf: { items: [], next: null }, home: { picks: [], recent: [], resume: null },
    shelf_facets: { total: 0, mine: 0, categories: [], sources: [], lists: { starred: 0, later: 0, unread: 0, notes: 0 } },
    capabilities: { ...homeCaps, documentImport: true } })[op]);
  await app.connect({ stay: true });
  await app.settle();
  assert.match(text("main-list"), /暂无资料[\s\S]*开始\s*添加订阅\s*粘贴链接\s*新建随手记/);
  await app.fire(app.$("main-list").querySelector('[data-action="clip"][data-value="note"]'), "click");
  assert.ok(app.$("note-form"));
});

test("旧服务没有筛选能力时，不请求也不显示分类、收藏和简报", async () => {
  const { library, ...caps } = shelfCaps;
  const app = page(fixture(), op => ({ capabilities: caps, shelf: { items: [shelfItem("doc", "a")], next: null }, continuity_list: { items: [] } })[op]);
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  assert.equal(app.calls.some(call => ["shelf_facets", "brief"].includes(call.operation)), false);
  assert.equal(app.document.querySelector('[data-action="shelf-category"], [data-action="shelf-list"], [data-action="shelf-flag"]'), null);
});

test("刷新后保持登录和所在页面，断开或失去权限后清除令牌，主题一直记住", async () => {
  const kept = { session: storage(), local: storage() };
  let denied = false, offline = false;
  const respond = op => {
    if (offline) return { status: 503, body: { error: "busy" } };
    if (denied) return { status: 403, body: { error: "access_denied" } };
    return ({ capabilities: shelfCaps, shelf_facets: shelfFacets, shelf: { items: [], next: null }, continuity_list: { items: [] },
      brief: { today: 1, total: 0, unread: 0, items: [], edition: null } })[op];
  };
  const open = () => page(fixture(), respond, false, undefined, Date, "http://127.0.0.1:18761", kept);
  const first = open();
  await first.connect({ stay: true });
  await first.click("view", "shelf");
  await first.change("theme", "pine");
  await first.fire(first.window, "pagehide");
  assert.equal(first.$("workspace").hidden, true);
  offline = true;
  const broken = open();
  await broken.fire(broken.window, "pageshow");
  assert.equal(broken.$("connection").hidden, false);
  offline = false;
  const second = open();
  await second.fire(second.window, "pageshow");
  assert.equal(second.$("workspace").hidden, false);
  assert.equal(second.$("workspace-title").textContent, "书架");
  assert.equal(second.document.documentElement.dataset.theme, "pine");
  await second.fire(second.$("disconnect"), "click");
  assert.equal(kept.session.values.size, 0);
  const third = open();
  await third.fire(third.window, "pageshow");
  assert.equal(third.$("connection").hidden, false);
  await third.connect({ stay: true });
  denied = true;
  await third.tick(5000);
  assert.equal(kept.session.values.size, 0);
});

// The browser goes back later and then reports it, as real ones do.
function browserHistory() {
  const history = {
    entries: [null], at: 0, app: null,
    get state() { return this.entries[this.at]; },
    pushState(state) { this.entries.splice(++this.at, Infinity, state); },
    replaceState(state) { this.entries[this.at] = state; },
    back() {
      setImmediate(() => {
        if (!this.at) return;
        this.at--;
        this.app.window.dispatchEvent(Object.assign(new this.app.window.Event("popstate"), { state: this.state }));
      });
    }
  };
  return history;
}
function pageReader() {
  const item = readingItem("doc", "a", { rev: 3, version: 1, body: "# 开头\n\n第一段\n\n## 第二节\n\n第二段\n\n## 第三节\n\n第三段" });
  const state = { fields: {}, version: 0, refuse: false };
  const kept = { session: storage(), local: storage(), history: browserHistory() };
  const app = page(fixture(), (op, body) => {
    if (op === "reader") return item;
    if (op === "reading_save") return { version: ++item.version };
    if (op === "personal_get") return { version: state.version, fields: state.fields };
    if (op === "personal_patch") {
      if (state.refuse) return { status: 503, body: { error: "busy" } };
      state.fields = { ...state.fields, ...body.set };
      for (const key of body.remove) delete state.fields[key];
      return { version: ++state.version, confirmedAt: 100 };
    }
    return { capabilities: shelfCaps, shelf_facets: shelfFacets, versions: { a: 3 }, shelf: { items: [labelled("a")], next: null },
      brief: { today: 1, total: 0, unread: 0, items: [], edition: null }, continuity_list: { items: [] } }[op];
  }, false, undefined, Date, "http://127.0.0.1:18761", kept);
  kept.history.app = app;
  const open = async () => {
    await app.connect({ stay: true });
    await app.click("view", "shelf");
    await app.click("document", "a");
    await app.settle();
  };
  const escape = async () => {
    app.document.dispatchEvent(Object.assign(new app.window.Event("keydown", { bubbles: true, cancelable: true }), { key: "Escape" }));
    await app.settle();
    await app.settle();
  };
  return { app, state, kept, open, escape };
}

test("文章整页打开，目录列出标题，Esc 依次退出专注、面板和文章", async () => {
  const { app, open, escape } = pageReader();
  await open();
  const dialog = app.$("dialog");
  assert.equal(dialog.classList.contains("as-page"), true);
  assert.equal(app.$("workspace").inert, true);
  // Beside the text in a wide window, and behind a button when the column is closed.
  assert.equal(app.$("reader-side").contains(app.$("reader-outline")), true);
  assert.match(app.$("reader-outline").textContent, /目录\s*开头\s*第二节\s*第三节/);
  assert.equal(app.$("reader-outline-toggle").hidden, true);
  await app.fire(app.$("reader-side-toggle"), "click");
  assert.equal(app.$("reader-outline").hidden, true);
  await app.fire(app.$("reader-outline-toggle"), "click");
  assert.match(app.$("reader-outline").textContent, /目录\s*开头\s*第二节\s*第三节/);
  await app.fire(app.$("reader-focus"), "click");
  assert.equal(app.document.body.classList.contains("focused"), true);
  await escape();
  assert.equal(app.document.body.classList.contains("focused"), false);
  assert.equal(app.$("reader-outline").hidden, true);
  await app.fire(app.$("reader-outline-toggle"), "click");
  assert.equal(app.$("reader-outline").hidden, false);
  await escape();
  assert.equal(app.$("reader-outline").hidden, true);
  assert.equal(dialog.open, true);
  await escape();
  assert.equal(dialog.open, false);
  assert.equal(app.$("workspace").inert, false);
});

test("阅读时点一下就保存星标，失败时打开个人状态并保留修改", async () => {
  const { app, state, open } = pageReader();
  await open();
  const flag = name => app.$("dialog").querySelector(`[data-action="reader-flag"][data-value="${name}"]`);
  await app.fire(flag("starred"), "click");
  await app.settle();
  assert.deepEqual(state.fields, { starred: true });
  assert.equal(flag("starred").getAttribute("aria-pressed"), "true");
  state.refuse = true;
  await app.fire(flag("read"), "click");
  await app.settle();
  assert.deepEqual(state.fields, { starred: true });
  assert.equal(app.$("reader-personal").hidden, false);
  assert.equal(app.$("reader-personal-read").checked, true);
  assert.equal(warnsOnLeave(app), true);
});

test("浏览器后退先离开文章，再回到上一页；阅读时点侧栏直接到那一页", async () => {
  const { app, kept, open } = pageReader();
  await open();
  const back = async () => { kept.history.back(); for (let i = 0; i < 4; i++) await app.settle(); };
  await back();
  assert.equal(app.$("dialog").open, false);
  assert.equal(app.$("workspace-title").textContent, "书架");
  await back();
  assert.equal(app.$("workspace-title").textContent, "今天");
  await app.click("view", "shelf");
  await app.click("document", "a");
  await app.settle();
  await app.fire(app.$("collections").querySelector('[data-value="starred"]'), "click");
  for (let i = 0; i < 4; i++) await app.settle();
  assert.equal(app.$("dialog").open, false);
  assert.equal(app.$("workspace-title").textContent, "星标");
  assert.equal(kept.history.state.open, undefined);
});

test("取消输入法候选的 Esc 不离开文章，刚点星标就离开也会存好再走", async () => {
  const { app, state, open } = pageReader();
  await open();
  app.document.dispatchEvent(Object.assign(new app.window.Event("keydown", { bubbles: true, cancelable: true }), { key: "Escape", isComposing: true }));
  await app.settle();
  assert.equal(app.$("dialog").open, true);
  app.$("dialog").querySelector('[data-action="reader-flag"][data-value="later"]').click();
  await Promise.resolve();
  app.$("collections").querySelector('[data-value="starred"]').click();
  for (let i = 0; i < 6; i++) await app.settle();
  assert.equal(app.$("dialog").open, false);
  assert.equal(app.$("workspace-title").textContent, "星标");
  assert.deepEqual(state.fields, { later: true });
  assert.equal(callsFor(app, "personal_patch").length, 1);
});

test("在文章里刷新后，浏览器后退仍能回到原来的页面；操作进行中后退会等它结束", async () => {
  let release;
  const history = browserHistory();
  history.replaceState({ view: "today" });
  history.pushState({ view: "today", open: true });
  const app = page(fixture(), op => {
    if (op === "jobs") return new Promise(resolve => { release = () => resolve({ items: [], next: null }); });
    return { capabilities: shelfCaps, shelf_facets: shelfFacets, shelf: { items: [labelled("a")], next: null },
      brief: { today: 1, total: 0, unread: 0, items: [], edition: null }, continuity_list: { items: [] } }[op];
  }, false, undefined, Date, "http://127.0.0.1:18761", { session: storage(), local: storage(), history });
  history.app = app;
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  history.back();
  for (let i = 0; i < 4; i++) await app.settle();
  assert.equal(app.$("workspace-title").textContent, "今天");
  await app.click("view", "jobs");
  history.back();
  for (let i = 0; i < 4; i++) await app.settle();
  release();
  for (let i = 0; i < 4; i++) await app.settle();
  assert.equal(app.$("workspace-title").textContent, "今天");
});

test("访客筛选为空时，不说还没有共享", async () => {
  const app = page(fixture(), (op, body) => ({ capabilities: { ...shelfCaps, role: "guest" }, shelf_facets: shelfFacets,
    shelf: { items: body.category === "论文" ? [] : [labelled("a")], next: null } })[op]);
  await app.connect({ stay: true });
  await app.click("shelf-category", "论文");
  assert.match(app.$("main-list").textContent, /没有符合条件的资料/);
  assert.doesNotMatch(app.$("main-list").textContent, /还没有共享给你/);
});

// A small service that keeps articles the way the real one does.
function keeper({ feed = [], kept } = {}) {
  const docs = new Map([["a", { title: "旧标题", body: "# 开头\n\n第一段", rev: 3, archived: false, labels: { category: "论文", source: "arXiv" } }]]);
  const receipts = new Map(), state = { docs, lose: false, items: feed, member: "me", denied: false, facets: null };
  const app = page(() => null, (op, body) => {
    const doc = docs.get(body.id);
    if (state.denied) return { status: 401, body: { error: "access_denied" } };
    if (op === "shelf_facets" && state.facets) return state.facets;
    if (op === "capabilities") return { ...shelfCaps, documentImport: true, member: state.member };
    if (op === "subscription_inbox") return { ...fixture(), items: state.items };
    if (op === "put") {
      const digest = JSON.stringify(body), prior = receipts.get(body.request);
      if (prior && prior.digest !== digest) return { status: 409, body: { error: "request_changed" } };
      if (!prior) {
        if (doc?.archived || body.base !== (doc?.rev ?? 0)) return { status: 409, body: { error: "revision_conflict" } };
        docs.set(body.id, { title: body.title, body: body.body, rev: body.base + 1, archived: false,
          labels: { category: body.category ?? doc?.labels.category ?? "", source: doc?.labels.source ?? "" } });
        receipts.set(body.request, { digest, reply: { id: body.id, rev: body.base + 1 } });
      }
      if (state.lose) { state.lose = false; return { status: 503, body: { error: "busy" } }; }
      return receipts.get(body.request).reply;
    }
    if (op === "read" || op === "reader") {
      if (op === "read" && doc?.archived) return { id: body.id, owner: "me", title: doc.title, body: doc.body, rev: doc.rev, archived: true, attachments: [] };
      if (!doc || doc.archived) return { status: 404, body: { error: "not_found" } };
      return op === "read" ? { id: body.id, owner: "me", title: doc.title, body: doc.body, rev: doc.rev, archived: false, shared: doc.shared === true, attachments: [] } :
        readingItem("doc", body.id, { title: doc.title, body: doc.body, rev: doc.rev, version: 0, owner: "me", labels: doc.labels });
    }
    if (op === "archive" || op === "restore") {
      if (body.rev !== doc.rev) return { status: 409, body: { error: "revision_conflict" } };
      doc.rev++; doc.archived = op === "archive";
      return { id: body.id, rev: doc.rev, archived: doc.archived };
    }
    if (op === "label") { doc.labels = { category: body.category, source: body.source }; return body; }
    const alive = [...docs].filter(([, entry]) => !entry.archived);
    if (op === "versions") return Object.fromEntries(alive.map(([id, { rev }]) => [id, rev]));
    if (op === "pull") return { items: [...docs].map(([id, { title, rev, archived }]) => ({ id, title, rev, archived, owner: "me" })), next: null };
    if (op === "shelf") return { items: alive.map(([id, { title, rev, labels }]) => labelled(id, { title, rev, ...labels })), next: null };
    if (op === "subscription_clip") {
      state.items = body.urls.map((url, index) => ({ id: `c${index}`, source: "single-1", state: "unknown", title: url, url, video: url.includes("youtube") ? "abcdefghijk" : "", document: "", job: "", published: "", ...state.clipped }));
    }
    if (op === "subscription_clip") return { ...fixture(), items: [{ ...state.items[0], id: "stranger", title: "别的新条目" }, ...state.items], clipped: state.items.map(item => item.id) };
    if (op === "subscription_plan") return { plan: "p1", count: body.selected.length, allowAudio: false, service: "team", groups: [], model: "仅抓取正文",
      ...freeTerms, expectedCalls: 0, remaining: 5 };
    if (op === "subscription_confirm") return { plan: "p1" };
    if (op === "subscription_start" && state.loseStart) { state.loseStart = false; return { status: 503, body: { error: "busy" } }; }
    if (op === "subscription_start") return { jobs: [], documents: state.items.slice(1).map(item => item.id), failed: ["c0"], leftOut: 0 };
    return { capabilities: { ...shelfCaps, documentImport: true }, shelf_facets: shelfFacets, continuity_list: { items: [] },
      personal_get: { version: 0, fields: {} }, brief: { today: 1, total: 0, unread: 0, items: [], edition: null } }[op] ??
      { ...fixture(), items: state.items };
  }, false, () => state.token ?? "fixture-only", Date, "http://127.0.0.1:18761", kept);
  if (kept) kept.history.app = app;
  const write = async (name, value) => {
    const field = app.$("dialog").querySelector(`[name="${name}"]`);
    field.value = value;
    await app.fire(field, "input");
  };
  const settle = async () => { for (let i = 0; i < 6; i++) await app.settle(); };
  const open = async () => {
    await app.connect({ stay: true });
    await app.click("view", "shelf");
    await app.click("document", "a");
    await settle();
  };
  return { app, state, docs, write, settle, open };
}

test("随手记：关掉后内容还在，回复丢失再保存不重复，存好后出现在书架", async () => {
  const { app, state, docs, write, settle } = keeper();
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  await app.fire(app.$("capture"), "click");
  await app.click("capture", "note");
  await write("body", "# 散步时想到\n\n<b>第二行</b>");
  await app.click("close");
  assert.equal(warnsOnLeave(app), true);
  await app.fire(app.$("capture"), "click");
  assert.match(app.$("note-form").querySelector('[name="body"]').value, /散步时想到/);
  state.lose = true;
  await app.fire(app.$("note-form"), "submit");
  await settle();
  assert.equal(app.$("dialog").open, true);
  await app.fire(app.$("note-form"), "submit");
  await settle();
  assert.equal(app.$("dialog").open, false);
  assert.equal(docs.size, 2);
  const [, saved] = [...docs][1];
  assert.deepEqual([saved.title, saved.rev, saved.labels.category], ["散步时想到", 1, "随手记"]);
  assert.match(app.$("main-list").textContent, /散步时想到/);
  assert.equal(warnsOnLeave(app), false);
});

test("编辑文章：预览、别处改过时先选择，覆盖后回到文章并停用旧草稿", async () => {
  const { app, docs, write, settle, open } = keeper();
  await open();
  await app.click("reader-edit", "a");
  await settle();
  assert.equal(app.$("edit-form").querySelector('[name="body"]').value, "# 开头\n\n第一段");
  await write("body", "# 开头\n\n改过的**段落**<img src=x>");
  await app.click("edit-preview", "1");
  assert.equal(app.$("edit-preview").querySelector("strong").textContent, "段落");
  assert.equal(app.$("edit-preview").querySelector("img"), null);
  Object.assign(docs.get("a"), { body: "另一端的正文", rev: 4 });
  await app.fire(app.$("edit-form"), "submit");
  await settle();
  assert.equal(docs.get("a").body, "另一端的正文");
  assert.match(app.$("dialog").textContent, /在别处改过/);
  await app.click("edit-overwrite", "a");
  await app.flushTimers();
  await settle();
  assert.equal(docs.get("a").rev, 5);
  assert.match(docs.get("a").body, /改过的/);
  assert.equal(app.$("dialog").classList.contains("as-page"), true);
  assert.match(app.$("reader-scroll").textContent, /改过的段落/);
  assert.equal(warnsOnLeave(app), false);
});

test("改分类和来源，移到废纸篓后可以恢复", async () => {
  const { app, docs, settle, open } = keeper();
  await open();
  await app.click("reader-label", "a");
  await settle();
  assert.equal(app.$("label-form").querySelector('[name="source"]').value, "arXiv");
  assert.equal(app.$("label-form").querySelector('[name="category"]').value, "论文");
  app.$("label-form").querySelector('[name="category"]').value = "报告";
  await app.fire(app.$("label-form"), "submit");
  await settle();
  assert.deepEqual(docs.get("a").labels, { category: "报告", source: "arXiv" });
  assert.match(app.$("dialog").querySelector(".reader-head").textContent, /报告/);
  await app.click("reader-archive", "a");
  await settle();
  await app.click("archive-confirm");
  await settle();
  assert.equal(docs.get("a").archived, true);
  assert.doesNotMatch(app.$("main-list").textContent, /旧标题/);
  await app.click("view", "trash");
  await settle();
  assert.equal(app.$("workspace-title").textContent, "废纸篓");
  await app.click("bin-restore", "a");
  await settle();
  assert.equal(docs.get("a").archived, false);
  assert.match(app.$("main-list").textContent, /废纸篓是空的/);
  await app.click("view", "shelf");
  await settle();
  assert.match(app.$("main-list").textContent, /旧标题/);
});

test("收录网页链接一步完成，含节目时先看计划", async () => {
  const { app, settle } = keeper();
  await app.connect({ stay: true });
  await app.fire(app.$("capture"), "click");
  app.$("clip-form").querySelector('[name="urls"]').value = "https://a.invalid/1\nhttps://a.invalid/2";
  await app.fire(app.$("clip-form"), "submit");
  await settle();
  assert.deepEqual(callsFor(app, "subscription_plan")[0].selected, ["c0", "c1"]);
  assert.deepEqual(callsFor(app, "subscription_start"), [{ plan: "p1" }]);
  assert.match(app.$("feedback").textContent, /已收录 1 篇。1 个链接没有抓到/);
  await app.fire(app.$("capture"), "click");
  app.$("clip-form").querySelector('[name="urls"]').value = "https://www.youtube.com/watch?v=abcdefghijk";
  await app.fire(app.$("clip-form"), "submit");
  await settle();
  assert.equal(callsFor(app, "subscription_start").length, 1);
  assert.equal(app.$("workspace-title").textContent, "订阅工作台");
});

const paidTerms = { ...freeTerms, paidModel: true, payer: "member", model: "some/model" };

test("文章收录后由自己选的模型整理，先说明费用，也可以不要", async () => {
  const items = [{ id: "c0", source: "s", state: "new", title: "文章", url: "https://a.invalid/1", video: "", document: "", job: "", published: "" }];
  const snapshot = { ...fixture(), items: items.map(item => ({ ...item, source: fixture().sources[0].id })) };
  const app = page(snapshot, (op, body) => ({
    capabilities: { subscriptionSources: true, articleEdition: true, service: snapshot.service, remaining: 5, episodeTerms: paidTerms },
    subscription_plan: { plan: "p", count: 1, groups: [], service: snapshot.service, allowAudio: false, remaining: 5, expectedCalls: 0,
      ...(body.organize ? { ...paidTerms, organizing: 1 } : { model: "仅抓取正文", organizing: 0 }) },
    jobs: { items: [] },
    articles: { open: 1, items: [{ id: "d1", title: "<b>坏</b>", state: "failed", error: "model_credit", updated: 1 }, { id: "d2", title: "二", state: "running", progress: "正在翻译 1 / 3", error: "", updated: 1 }] }
  })[op]);
  await app.connect();
  const box = app.document.querySelector('[data-select="c0"]');
  box.checked = true;
  await app.fire(box, "change");
  await app.click("preview");
  assert.equal(callsFor(app, "subscription_plan")[0].organize, true);
  assert.match(app.$("dialog").textContent, /1 篇文章收录后由 some\/model 写小结，外文同时翻译，费用由模型服务商向你收取/);
  const wish = app.$("organize-articles");
  wish.checked = false;
  await app.fire(wish, "change");
  await app.settle();
  assert.equal(callsFor(app, "subscription_plan")[1].organize, false);
  assert.doesNotMatch(app.$("dialog").textContent, /篇文章收录后由/);
  await app.click("close");
  await app.click("view", "jobs");
  await app.settle();
  const shown = app.$("article-tasks").textContent;
  assert.match(shown, /<b>坏<\/b>[^]*模型账户余额不足[^]*正在翻译 1 \/ 3/);
  await app.click("article-ask", "d1");
  assert.match(app.$("dialog").textContent, /由 some\/model 写小结/);
  await app.click("article-organize", "d1");
  assert.deepEqual(callsFor(app, "article_organize"), [{ id: "d1", model: "some/model" }]);
});

test("旧服务没有文章整理时，不发送新的字段", async () => {
  const { app, settle } = keeper();
  await app.connect({ stay: true });
  await app.fire(app.$("capture"), "click");
  assert.equal(app.$("clip-form").querySelector('[name="organize"]'), null);
  app.$("clip-form").querySelector('[name="urls"]').value = "https://a.invalid/1\nhttps://a.invalid/2";
  await app.fire(app.$("clip-form"), "submit");
  await settle();
  assert.equal("organize" in callsFor(app, "subscription_plan")[0], false);
});

const browser = () => ({ session: storage(), local: storage(), history: browserHistory() });

test("浏览器后退先关掉表单，内容还在；收藏的筛选能后退，刷新后也还在", async () => {
  const kept = browser();
  const { app, write, settle } = keeper({ kept });
  const back = async () => { kept.history.back(); await settle(); };
  await app.connect({ stay: true });
  await app.fire(app.$("capture"), "click");
  await app.click("capture", "note");
  await write("body", "写到一半");
  await back();
  assert.equal(app.$("dialog").open, false);
  assert.equal(app.$("workspace-title").textContent, "今天");
  assert.equal(warnsOnLeave(app), true);
  await app.click("shelf-list", "later");
  await app.click("shelf-list", "starred");
  await settle();
  assert.equal(kept.history.at, 2);
  await back();
  assert.equal(app.$("workspace-title").textContent, "稍后再读");
  assert.equal(callsFor(app, "shelf").at(-1).list, "later");
  await app.fire(app.window, "pagehide");
  await app.fire(app.window, "pageshow");
  await settle();
  assert.equal(app.$("workspace-title").textContent, "稍后再读");
  await back();
  assert.equal(app.$("workspace-title").textContent, "今天");
});

test("侧栏数量迟到时，不清掉正在填写的内容", async () => {
  const { app, state, settle } = keeper();
  let release;
  state.facets = new Promise(resolve => { release = () => resolve(shelfFacets); });
  await app.connect({ stay: true });
  await app.click("view", "jobs");
  const field = app.$("job-lookup-id");
  field.value = "job-1";
  release();
  await settle();
  assert.equal(app.$("job-lookup-id"), field);
  assert.match(app.$("collections").textContent, /arXiv/);
});

test("只有共享变了不算冲突，但会先提醒保存将停止共享；放弃修改要先确认", async () => {
  const { app, docs, write, settle, open } = keeper();
  await open();
  await app.click("reader-edit", "a");
  await settle();
  await write("body", "我的版本");
  Object.assign(docs.get("a"), { rev: 4, shared: true });
  await app.fire(app.$("edit-form"), "submit");
  await settle();
  assert.equal(docs.get("a").rev, 4);
  assert.doesNotMatch(app.$("dialog").textContent, /在别处改过/);
  assert.match(app.$("dialog").textContent, /保存后会停止共享/);
  Object.assign(docs.get("a"), { rev: 5, body: "别处的版本" });
  await app.fire(app.$("edit-form"), "submit");
  await settle();
  await app.click("edit-reload", "a");
  await settle();
  assert.equal(app.$("edit-form").querySelector('[name="body"]').value, "我的版本");
  assert.equal(warnsOnLeave(app), true);
  app.confirmWith(() => true);
  await app.click("edit-reload", "a");
  await settle();
  assert.equal(app.$("edit-form").querySelector('[name="body"]').value, "别处的版本");
});

test("随手记的标题不改原文，回复丢失又在别处改过时另存一篇", async () => {
  const { app, state, docs, write, settle } = keeper();
  await app.connect({ stay: true });
  const save = async text => {
    await app.fire(app.$("capture"), "click");
    if (!app.$("note-form")) await app.click("capture", "note");
    await write("body", text);
    await app.fire(app.$("note-form"), "submit");
    await settle();
    const last = [...docs.values()].at(-1);
    return [last.title, last.body];
  };
  assert.deepEqual(await save("# -5℃ 的早晨\n\n正文"), ["-5℃ 的早晨", "正文"]);
  assert.deepEqual(await save("**重要**：明天"), ["重要：明天", "**重要**：明天"]);
  assert.deepEqual(await save("# **标题**\n\n正文"), ["标题", "正文"]);
  assert.deepEqual(await save("\n    code\n文字"), ["code", "    code\n文字"]);
  assert.deepEqual(await save("- 买菜"), ["买菜", "- 买菜"]);
  const long = "字".repeat(29) + "😀后面";
  assert.deepEqual(await save(long), ["字".repeat(29) + "😀", long]);
  state.lose = true;
  await save("第一版");
  const [id] = [...docs].at(-1);
  Object.assign(docs.get(id), { body: "手机改过", rev: 2 });
  await write("body", "第二版");
  await app.fire(app.$("note-form"), "submit");
  await settle();
  assert.equal(docs.get(id).body, "手机改过");
  assert.equal([...docs.values()].at(-1).body, "第二版");
});

test("会话失效后，没保存的内容只还给同一个账号", async () => {
  for (const member of ["me", "other"]) {
    const { app, state, write, settle } = keeper();
    await app.connect({ stay: true });
    await app.fire(app.$("capture"), "click");
    await app.click("capture", "note");
    await write("body", "很长的内容");
    state.denied = true;
    await app.fire(app.$("note-form"), "submit");
    await settle();
    assert.equal(app.$("workspace").hidden, true);
    assert.doesNotMatch(app.document.body.innerHTML, /很长的内容/);
    assert.match(app.$("feedback").textContent, /同一账号重新连接/);
    assert.equal(warnsOnLeave(app), true);
    Object.assign(state, { denied: false, member });
    await app.connect({ stay: true });
    await settle();
    await app.fire(app.$("capture"), "click");
    if (!app.$("note-form")) await app.click("capture", "note");
    assert.equal(app.$("note-form").querySelector('[name="body"]').value, member === "me" ? "很长的内容" : "");
  }
});

test("收录链接：去掉 # 后的位置，指出不合格的一行，说明废纸篓里的旧文章", async () => {
  const { app, state, docs, settle } = keeper();
  await app.connect({ stay: true });
  const clip = async text => {
    await app.fire(app.$("capture"), "click");
    app.$("clip-form").querySelector('[name="urls"]').value = text;
    await app.fire(app.$("clip-form"), "submit");
    await settle();
  };
  await clip("https://a.invalid/1\nhttp://b.invalid/2");
  assert.match(app.$("dialog").textContent, /不是可以收录的 HTTPS 链接：http:\/\/b\.invalid\/2/);
  assert.equal(callsFor(app, "subscription_clip").length, 0);
  await app.click("close");
  await clip("https://a.invalid/1#one\nhttps://a.invalid/1#two\nhttps://a.invalid/2");
  assert.deepEqual(callsFor(app, "subscription_clip")[0].urls, ["https://a.invalid/1", "https://a.invalid/2"]);
  docs.get("a").archived = true;
  state.clipped = { state: "collected", document: "a" };
  await clip("https://a.invalid/old");
  assert.match(app.$("feedback").textContent, /在废纸篓里/);
});

test("后退记录里没有来源名，换账号后退不出现上一个账号的来源", async () => {
  const kept = browser();
  const { app, state, settle } = keeper({ kept });
  await app.connect({ stay: true });
  await app.click("shelf-source", "arXiv");
  await settle();
  await app.click("view", "profile");
  await settle();
  assert.doesNotMatch(JSON.stringify(kept.history.entries), /arXiv/);
  await app.fire(app.$("disconnect"), "click");
  state.member = "other";
  state.facets = { ...shelfFacets, sources: [] };
  await app.connect({ stay: true });
  await settle();
  kept.history.back();
  await settle();
  assert.equal(app.$("workspace-title").textContent, "书架");
  assert.equal(app.$("main-list").querySelector('[data-shelf-filter="source"]'), null);
});

test("在收藏里读文章时点书架，后退一次回到收藏", async () => {
  const kept = browser();
  const { app, settle } = keeper({ kept });
  await app.connect({ stay: true });
  await app.click("shelf-list", "starred");
  await app.click("document", "a");
  await settle();
  await app.click("view", "shelf");
  await settle();
  assert.equal(app.$("workspace-title").textContent, "书架");
  kept.history.back();
  await settle();
  assert.equal(app.$("workspace-title").textContent, "星标");
});

test("保存没有回音又遇到会话失效，重新连接后再保存不会多出一篇", async () => {
  const { app, state, docs, write, settle } = keeper();
  await app.connect({ stay: true });
  await app.fire(app.$("capture"), "click");
  await app.click("capture", "note");
  await write("body", "只要一篇");
  state.lose = true;
  await app.fire(app.$("note-form"), "submit");
  await settle();
  state.denied = true;
  await app.fire(app.$("note-form"), "submit");
  await settle();
  state.denied = false;
  await app.connect({ stay: true });
  await settle();
  await app.fire(app.$("capture"), "click");
  await app.fire(app.$("note-form"), "submit");
  await settle();
  assert.equal(docs.size, 2);
  assert.match(app.$("feedback").textContent, /已保存到书架/);
});

test("收录没有回音时，再点一次沿用同一计划", async () => {
  const { app, state, settle } = keeper();
  await app.connect({ stay: true });
  await app.fire(app.$("capture"), "click");
  app.$("clip-form").querySelector('[name="urls"]').value = "https://a.invalid/x|y\nhttps://a.invalid/2";
  state.loseStart = true;
  await app.fire(app.$("clip-form"), "submit");
  await settle();
  assert.equal(app.$("dialog").open, true);
  await app.fire(app.$("clip-form"), "submit");
  await settle();
  assert.deepEqual(callsFor(app, "subscription_clip").map(call => call.urls), [["https://a.invalid/x%7Cy", "https://a.invalid/2"]]);
  assert.equal(callsFor(app, "subscription_start").length, 2);
  assert.match(app.$("feedback").textContent, /已收录 1 篇/);
});

test("只显示一次的邀请码还在页面上时，后退先确认", async () => {
  const history = browserHistory();
  const people = { items: [{ id: "me", role: "owner", active: true, expires: 0 }] };
  const app = page(fixture(), op => ({ capabilities: { ...shelfCaps, role: "owner", member: "me" }, shelf_facets: shelfFacets, continuity_list: { items: [] },
    shelf: { items: [], next: null }, brief: { today: 1, total: 0, unread: 0, items: [], edition: null }, members: people,
    invitations: { items: [{ id: "i1", expires: 4000000000 }] }, invite: { id: "i1", invitation: "ONE-TIME-CODE" } })[op],
  false, undefined, Date, "http://127.0.0.1:18761", { session: storage(), local: storage(), history });
  history.app = app;
  const settle = async () => { for (let i = 0; i < 6; i++) await app.settle(); };
  await app.connect({ stay: true });
  await app.click("view", "members");
  await settle();
  await app.fire(app.$("invite-form"), "submit");
  await settle();
  assert.equal(app.$("access-code").textContent, "ONE-TIME-CODE");
  history.back();
  await settle();
  assert.equal(app.$("access-code").textContent, "ONE-TIME-CODE");
  app.confirmWith(() => true);
  history.back();
  await settle();
  assert.equal(app.$("workspace-title").textContent, "今天");
});

// A review whose questions are answered by the member's own model.
function answering({ paid = true } = {}) {
  const docs = { example: readingItem("doc", "example", { rev: 3, title: "甲", owner: "A", body: "开头\n\n完整引用\n\n第三段成本" }) };
  const state = { docs, version: 0, saved: null, reply: null, down: false, reports: [], sources: [] };
  const app = page({ ...reviewSnapshot, service: "cloud" }, (op, body) => {
    if (op === "capabilities") return { version: 1, service: "cloud", role: "member", paired: false, workspace: "ws", member: "A", subscriptionSources: true, reading: true,
      continuity: { version: 1, recent: true, review: true, handoff: true }, reviewAnswers: true, reviewChoice: paid ? "digest" : "", memberModels: true, reports: { version: 1, save: true },
      episodeTerms: paid ? { paidModel: true, payer: "member", provider: "openrouter", model: "some/model" } : { paidModel: false } };
    if (op === "shelf") return { items: [shelfItem("doc", "example")], next: null };
    if (op === "reader" && state.hold) { const held = state.hold; state.hold = null; return held.then(() => docs[body.id]); }
    if (op === "reader") return docs[body.id] ?? { status: 404, body: { error: "not_found" } };
    if (op === "versions") return state.versions ?? { example: docs.example.rev };
    if (op === "continuity_list") return { items: [] };
    if (op === "review_ask" || op === "review_answer") {
      if (state.down) return { status: 503, body: { error: "busy" } };
      if (state.refuse) return { status: 409, body: { error: state.refuse, id: state.running } };
      return { id: body.id, kind: "answer", model: "some/model", ...(op === "review_answer" && state.reply ? state.reply : { state: "running" }) };
    }
    if (op === "review_stop") return { id: body.id, kind: "answer", model: "some/model", ...(state.stopped ?? { state: "failed", reason: "stopped" }) };
    if (op === "review_save") {
      if (state.receipts?.[body.request]) return state.receipts[body.request];
      if (body.baseVersion !== state.version) return { status: 409, body: { error: "revision_conflict" } };
      state.version++;
      state.saved = { version: state.version, confirmedAt: 5, sources: body.sources, content: body.content };
      (state.receipts ??= {})[body.request] = { version: state.version, confirmedAt: 5 };
      if (state.lostSave) { state.lostSave = false; return { status: 503, body: { error: "busy" } }; }
      return state.receipts[body.request];
    }
    if (op === "review_get") return state.gone ?? state.saved;
    if (op === "report_save") {
      state.reports.push(body);
      if (state.lose) { state.lose = false; return { status: 503, body: { error: "busy" } }; }
      docs[body.id] = readingItem("doc", body.id, { rev: 1, title: body.title, owner: "A", body: body.body, labels: { category: "报告", source: "" } });
      return { id: body.id, rev: 1 };
    }
    if (op === "report_get") return { id: body.id, title: "报告", rev: 1, sources: state.sources, next: null };
  });
  const settle = async () => { for (let i = 0; i < 8; i++) await app.settle(); };
  const ask = async (words = "成本怎么变？") => {
    app.$("review-question").value = words;
    await app.fire(app.$("review-question"), "input");
    await app.click("answer-ask");
  };
  const tick = async () => { await app.flushTimers(); await settle(); };
  return { app, state, ask, settle, tick };
}
const reply = { state: "done", text: "单价会下降[1]。", sourceIndices: [0] };

test("复盘提问：先核对内容和模型才发送，回答带原段编号并自动保存", async () => {
  const { app, state, ask, settle, tick } = answering();
  await selectReview(app);
  await ask();
  assert.equal(callsFor(app, "review_ask").length, 0);
  assert.match(app.$("dialog").textContent, /some\/model.*费用由服务商向你收取.*成本怎么变？.*选材 1 段/s);
  await app.click("answer-send");
  await settle();
  const [sent] = callsFor(app, "review_ask");
  assert.deepEqual([sent.kind, sent.question, sent.choice, sent.history], ["answer", "成本怎么变？", "digest", []]);
  assert.deepEqual(sent.sources, [{ kind: "doc", id: "example", rev: 3, section: "body", paragraph: 1, quote: "完整引用" }]);
  assert.match(reviewText(app), /正在回答/);
  assert.equal(warnsOnLeave(app), true);
  state.reply = reply;
  await tick();
  assert.match(reviewText(app), /单价会下降\[1\]。.*由 some\/model 根据选材生成/s);
  assert.equal(app.document.querySelector(".citation").dataset.value, "0");
  assert.deepEqual(state.saved.content.messages.map(({ role, sourceIndices }) => [role, sourceIndices]), [["user", []], ["assistant", [0]]]);
  assert.match(reviewText(app), /回答已随会话保存/);
  assert.equal(state.saved.content.title, "成本怎么变？");
  assert.equal(app.$("review-question").value, "");
  assert.equal(warnsOnLeave(app), false);
  // The next question carries the conversation.
  await ask("那质量呢？");
  await app.click("answer-send");
  await settle();
  assert.deepEqual(callsFor(app, "review_ask")[1].history.map(turn => turn.role), ["user", "assistant"]);
  await tick();
  assert.equal(state.version, 2);
  assert.equal(state.saved.content.messages.length, 4);
});

test("提问时断线重试同一个请求，停止和失败都保留问题", async () => {
  const { app, state, ask, settle, tick } = answering();
  await selectReview(app);
  await ask();
  state.down = true;
  await app.click("answer-send");
  await settle();
  assert.match(reviewText(app), /正在重试。同一个问题不会重复计费/);
  state.down = false;
  await tick();
  const asked = callsFor(app, "review_ask");
  assert.equal(asked.length, 2);
  assert.deepEqual(asked[0], asked[1]);
  await app.click("answer-stop");
  await tick();
  assert.equal(callsFor(app, "review_stop").length, 1);
  assert.match(reviewText(app), /已停止。已经发出的请求可能产生费用/);
  assert.equal(app.$("review-question").value, "成本怎么变？");
  state.refuse = "not_owner";
  await app.click("answer-ask");
  await app.click("answer-send");
  await settle();
  assert.match(reviewText(app), /别人共享的内容，不能发给模型/);
  assert.equal(app.$("review-question").value, "成本怎么变？");
  state.refuse = "";
  state.reply = { state: "done", text: "没有根据", sourceIndices: [4] };
  await app.click("answer-ask");
  await app.click("answer-send");
  await settle();
  await tick();
  assert.match(reviewText(app), /回答格式不对，没有采用/);
  assert.doesNotMatch(reviewText(app), /没有根据/);
});

test("有了问答以后，新选的段落接在后面，移出段落先确认", async () => {
  const { app, state, ask, settle, tick } = answering();
  await selectReview(app);
  await ask();
  await app.click("answer-send");
  await settle();
  // No question may lose its paragraphs while it is being answered.
  await app.click("review-remove", "0");
  assert.match(reviewText(app), /完整引用/);
  state.reply = reply;
  await tick();
  await app.click("view", "shelf");
  await app.click("document", "example");
  await app.click("reader-pick", "2");
  await app.click("close");
  await openReview(app);
  assert.match(reviewText(app), /单价会下降/);
  await app.click("review-save");
  assert.deepEqual([state.version, state.saved.sources.map(source => source.paragraph)], [2, [1, 2]]);
  app.confirmWith(() => false);
  await app.click("review-remove", "0");
  assert.match(reviewText(app), /单价会下降/);
  app.confirmWith(() => true);
  await app.click("review-remove", "0");
  assert.doesNotMatch(reviewText(app), /单价会下降|完整引用/);
});

test("回答存为报告：回复丢失后重试不重复，书架里能回到原段", async () => {
  const { app, state, ask, settle, tick } = answering();
  await selectReview(app);
  await ask();
  await app.click("answer-send");
  await settle();
  state.reply = reply;
  await tick();
  await app.click("answer-report");
  assert.equal(app.$("report-form").querySelector("[name=title]").value, "讨论：成本怎么变？");
  state.lose = true;
  await app.fire(app.$("report-form"), "submit");
  await settle();
  await app.fire(app.$("report-form"), "submit");
  await settle();
  assert.equal(state.reports.length, 2);
  assert.deepEqual(state.reports[0], state.reports[1]);
  const [{ id, body, sources }] = state.reports;
  assert.match(body, /单价会下降\[1\]。[^]*## 依据[^]*\[1\] [^]*第 2 段[^]*> 完整引用/);
  assert.equal(sources.length, 1);
  state.sources = [{ state: "current", kind: "doc", id: "example", title: "甲", rev: 3, section: "body", paragraph: 1, quote: "完整引用" }, { state: "unavailable" }];
  await app.click("report-open");
  await settle();
  await app.click("reader-panel", "basis");
  await settle();
  assert.match(app.$("reader-basis").textContent, /甲.*完整引用.*原文已不可用/s);
  await app.click("report-source", "0");
  await settle();
  assert.equal(app.$("dialog").querySelector(".review-focus .reader-text").textContent, "完整引用");
  await app.click("reader-to-report");
  await settle();
  assert.match(app.$("dialog-title").textContent, /成本怎么变/);
  assert.equal(id.startsWith("report-"), true);
});

test("按关键词找段落并加入，整篇加入复盘", async () => {
  const { app, settle } = answering({ paid: false });
  await app.connect();
  await openReview(app);
  await app.click("find-open");
  app.$("find-form").querySelector("[name=words]").value = "成本 没有的词";
  await app.fire(app.$("find-form"), "submit");
  await settle();
  const boxes = app.$("find-results").querySelectorAll("[data-found]");
  assert.equal(boxes.length, 1);
  boxes[0].checked = true;
  await app.click("find-add");
  await settle();
  assert.match(reviewText(app), /第三段成本/);
  // Without a model nothing can be sent, and the page says how to get one.
  assert.equal(app.$("review-question"), null);
  assert.equal(reviewControls(app, "answer-model").length, 1);
  await app.click("view", "shelf");
  await app.click("document", "example");
  await app.click("reader-pick-all");
  await app.click("close");
  await openReview(app);
  assert.match(reviewText(app), /本次选材 · 3 段/);
});

test("回答自动保存时丢了回执，改动后仍能接着保存", async () => {
  const { app, state, ask, settle, tick } = answering();
  await selectReview(app);
  app.$("review-draft").value = "草稿";
  await app.fire(app.$("review-draft"), "input");
  await ask();
  await app.click("answer-send");
  await settle();
  state.reply = reply;
  state.lostSave = true;
  await tick();
  assert.match(reviewText(app), /回答还没有保存到会话/);
  assert.equal(warnsOnLeave(app), true);
  app.$("review-draft").value = "草稿改了";
  await app.fire(app.$("review-draft"), "input");
  await app.click("review-save");
  await settle();
  assert.match(reviewText(app), /会话已保存/);
  assert.deepEqual([state.version, state.saved.content.draft, state.saved.content.messages.length], [2, "草稿改了", 2]);
});

test("核对来源时到达的回答，核对完自动保存", async () => {
  const { app, state, ask, settle, tick } = answering();
  await selectReview(app);
  await ask();
  await app.click("answer-send");
  await settle();
  await app.click("view", "shelf");
  let release;
  state.hold = new Promise(resolve => { release = resolve; });
  await openReview(app);
  assert.match(reviewText(app), /正在核对来源/);
  state.reply = reply;
  await tick();
  assert.equal(state.version, 0);
  release();
  await settle();
  assert.equal(state.version, 1);
  assert.match(reviewText(app), /单价会下降.*回答已随会话保存/s);
});

test("回答途中原文变化，停止回答，不让编号指向别的段落", async () => {
  const { app, state, ask, settle, tick } = answering();
  await selectReview(app);
  await ask();
  await app.click("answer-send");
  await settle();
  state.docs.example = { ...state.docs.example, rev: 4, body: "开头\n\n改过了\n\n第三段成本" };
  await app.click("view", "shelf");
  await openReview(app);
  await settle();
  assert.equal(callsFor(app, "review_stop").length, 1);
  assert.match(reviewText(app), /正在回答的问题已停止/);
  state.reply = reply;
  await tick();
  assert.doesNotMatch(reviewText(app), /单价会下降/);
});

test("断线时放弃的问题，恢复后先停掉再问新的", async () => {
  const { app, state, ask, settle, tick } = answering();
  await selectReview(app);
  await ask();
  await app.click("answer-send");
  await settle();
  state.down = true;
  await tick();
  await app.click("answer-stop");
  assert.match(reviewText(app), /已不再等待/);
  const first = callsFor(app, "review_ask")[0].id;
  state.down = false;
  await app.click("answer-ask");
  await app.click("answer-send");
  await settle();
  assert.deepEqual(callsFor(app, "review_stop"), [{ id: first }]);
  state.reply = { state: "done", text: "资料没有提到质量。", sourceIndices: [] };
  await tick();
  assert.match(reviewText(app), /资料没有提到质量/);
});

async function answered(fixture, { keep = true } = {}) {
  const { app, state, ask, settle, tick } = fixture;
  await selectReview(app);
  await ask();
  await app.click("answer-send");
  await settle();
  state.reply = reply;
  if (!keep) state.lostSave = true;
  await tick();
}

test("别处的改动没有碰到选中的段落时，选材和问答都留着", async () => {
  const fixture = answering(), { app, state, settle } = fixture;
  await answered(fixture);
  state.docs.example = { ...state.docs.example, rev: 4, body: "开头\n\n完整引用\n\n第三段改了" };
  state.saved.sources = state.saved.sources.map(source => ({ ...source, rev: 4 }));
  await app.click("view", "shelf");
  await openReview(app);
  await settle();
  assert.match(reviewText(app), /完整引用/);
  assert.match(reviewText(app), /单价会下降/);
});

test("原文变化使会话打不开时，这一页的问答放进草稿，会话在别处删掉时不放", async () => {
  for (const [keep, changed] of [[false, true], [true, true], [true, false]]) {
    const fixture = answering(), { app, state, settle } = fixture;
    await answered(fixture, { keep });
    state.gone = { status: 404, body: { error: "not_found", changed } };
    if (changed) state.docs.example = { ...state.docs.example, rev: 4, body: "开头\n\n改过了\n\n第三段成本" };
    await app.click("view", "shelf");
    await openReview(app);
    await settle();
    assert.doesNotMatch(reviewText(app), /完整引用/);
    const draft = app.$("review-draft")?.value ?? "";
    assert.equal(/单价会下降/.test(draft), changed);
    assert.equal(warnsOnLeave(app), changed);
  }
});

test("来源收回后，引用它的报告窗口也关上", async () => {
  const { app, state, settle } = answering();
  await selectReview(app);
  await app.click("excerpt-report");
  assert.match(app.$("dialog").textContent, /完整引用/);
  delete state.docs.example;
  state.versions = {};
  await app.fire(app.document, "visibilitychange");
  await settle();
  assert.equal(app.$("dialog").open, false);
  assert.doesNotMatch(app.$("dialog").textContent + reviewText(app), /完整引用/);
});

test("还没发出就停止的问题不再发出", async () => {
  const { app, state, ask, settle, tick } = answering();
  await selectReview(app);
  await ask();
  // The first one is still ending, so the service refuses the next for a moment.
  state.refuse = "answer_running";
  state.running = "old";
  await app.click("answer-send");
  await settle();
  state.refuse = "answer_running";
  await app.click("answer-ask");
  await app.click("answer-send");
  await settle();
  assert.match(reviewText(app), /正在回答/);
  await app.click("answer-stop");
  state.refuse = "";
  const before = callsFor(app, "review_ask").length;
  await tick();
  assert.equal(callsFor(app, "review_ask").length, before);
  assert.match(reviewText(app), /已停止/);
});

test("断线时放弃的问题其实已经答完，再问同一句直接用那份回答", async () => {
  const { app, state, ask, settle, tick } = answering();
  await selectReview(app);
  await ask();
  await app.click("answer-send");
  await settle();
  state.down = true;
  await tick();
  await app.click("answer-stop");
  state.down = false;
  state.stopped = reply;
  await app.click("answer-ask");
  await app.click("answer-send");
  await settle();
  assert.equal(callsFor(app, "review_ask").length, 1);
  assert.match(reviewText(app), /单价会下降/);
});

test("保存回答时断线，恢复后自动再存一次", async () => {
  const fixture = answering(), { app, state, settle } = fixture;
  await answered(fixture, { keep: false });
  assert.match(reviewText(app), /恢复后会再保存一次/);
  await app.fire(app.document, "visibilitychange");
  await settle();
  assert.match(reviewText(app), /回答已随会话保存/);
  assert.deepEqual([state.version, warnsOnLeave(app)], [1, false]);
});

test("刷新前的问题还在回答时，先说明，再次发送会停掉它", async () => {
  const { app, state, ask, settle } = answering();
  await selectReview(app);
  await ask();
  state.refuse = "answer_running";
  state.running = "old";
  await app.click("answer-send");
  await settle();
  assert.match(reviewText(app), /上一个问题还在回答/);
  assert.equal(app.$("review-question").value, "成本怎么变？");
  state.refuse = "";
  await app.click("answer-ask");
  await app.click("answer-send");
  await settle();
  assert.deepEqual(callsFor(app, "review_stop"), [{ id: "old" }]);
  assert.match(reviewText(app), /正在回答/);
});

test("主动断开时先停止正在回答的问题", async () => {
  const { app, ask, settle } = answering();
  await selectReview(app);
  await ask();
  await app.click("answer-send");
  await settle();
  const [{ id }] = callsFor(app, "review_ask");
  app.confirmWith(() => true);
  await app.fire(app.$("disconnect"), "click");
  await settle();
  assert.deepEqual(callsFor(app, "review_stop"), [{ id }]);
});

function comfortable(reply = () => undefined, kept, data = fixture()) {
  const items = [labelled("a"), labelled("b")];
  const app = page(data, (op, body) => reply(op, body) ?? ({
    capabilities: { ...shelfCaps, library: { ...shelfCaps.library, related: true, series: true } },
    shelf_facets: { ...shelfFacets, series: [
      { category: "播客", name: "节目甲", count: 12, updated: 5 }, { category: "会议", name: "示例大会 2026", count: 3, updated: 4 }] },
    shelf: { items, next: null }, continuity_list: { items: [] }, brief: { today: 1, total: 0, unread: 0, items: [], edition: null },
    versions: { a: 3, b: 3 }, reader: readingItem("doc", body.id, { rev: 3, title: "文章 " + body.id, body: "正文" }),
    personal_get: { version: 0, fields: {} }, related: { items: body.id === "a" ? [{ ...labelled("b"), words: ["数据中心"] }] : [] }
  })[op], false, undefined, undefined, undefined, kept);
  const key = async (key, more = {}, target = app.document) => {
    const event = Object.assign(new app.window.Event("keydown", { bubbles: true, cancelable: true }), { key, ...more });
    target.dispatchEvent(event);
    await app.settle();
    return event.defaultPrevented;
  };
  return { app, key };
}

test("播客和会议先列节目，点开只看这一档，再回到全部", async () => {
  const { app } = comfortable();
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  assert.equal(app.document.querySelector(".series"), null);
  await app.click("shelf-category", "播客");
  assert.match(app.document.querySelector(".series").textContent, /节目 1 档.*节目甲.*12 期/s);
  await app.click("shelf-series", "节目甲");
  assert.deepEqual([callsFor(app, "shelf").at(-1).category, callsFor(app, "shelf").at(-1).source], ["播客", "节目甲"]);
  assert.match(app.document.querySelector(".series-head").textContent, /节目甲 共 12 期/);
  await app.click("shelf-series", "");
  assert.equal(callsFor(app, "shelf").at(-1).source, undefined);
  await app.click("shelf-series", "节目甲");
  await app.click("shelf-category", "会议");
  assert.equal(callsFor(app, "shelf").at(-1).source, undefined);
  const cover = app.document.querySelector(".cover");
  assert.deepEqual([cover.querySelector("b").textContent, cover.querySelector("i").textContent], ["示例大会", "2026"]);
});

test("文末列出相关阅读和理由，点开后关闭仍回到原来的列表", async () => {
  let versions = { a: 3, b: 3 };
  const { app } = comfortable(op => op === "versions" ? versions : undefined);
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  await app.click("document", "a");
  assert.match(app.$("reader-related").textContent, /b.*都提到「数据中心」/s);
  await app.click("reader-related", '["doc","b"]');
  assert.equal(app.$("dialog-title").textContent, "文章 b");
  assert.equal(app.$("reader-related").hidden, true);
  await app.click("close");
  assert.equal(app.focus().dataset.value, "a");
  // What was taken back disappears from the end of the other article too.
  await app.click("document", "a");
  versions = { a: 3 };
  await app.fire(app.document, "visibilitychange");
  assert.equal(app.$("reader-related").hidden, true);
  assert.doesNotMatch(app.$("reader-related").textContent, /数据中心/);
});

test("快捷键照页面上的按钮做事，打字、窗口和组合键不受影响", async () => {
  const { app, key } = comfortable();
  assert.equal(await key("2"), false);
  await app.connect({ stay: true });
  assert.equal(await key("2"), true);
  assert.equal(app.$("workspace-title").textContent, "书架");
  await key("j");
  assert.equal(app.focus().dataset.value, "a");
  await key("j");
  await key("k");
  assert.equal(app.focus().dataset.value, "a");
  assert.equal(await key("1", {}, app.$("shelf-query")), false);
  assert.equal(await key("1", { metaKey: true }), false);
  assert.equal(await key("1", { isComposing: true }), false);
  await app.click("document", "a");
  assert.equal(await key("f"), true);
  assert.equal(app.document.body.classList.contains("focused"), true);
  await key("f");
  assert.equal(await key("k", { ctrlKey: true }), true);
  assert.equal(app.$("dialog").open, false);
  assert.equal(app.focus().id, "shelf-query");
  await key("?");
  assert.match(app.$("dialog").textContent, /键盘快捷键/);
  assert.equal(await key("1"), false);
  app.$("keys-single").checked = false;
  await app.fire(app.$("keys-single"), "change");
  await app.click("close");
  assert.equal(await key("1"), false);
  assert.equal(await key("k", { metaKey: true }), true);
});

test("外观跟随系统，自己选的保存在浏览器", async () => {
  const stored = new Map(), store = { getItem: key => stored.get(key) ?? null, setItem: (key, value) => stored.set(key, String(value)), removeItem: key => stored.delete(key) };
  const kept = { session: { getItem: () => null, setItem() {}, removeItem() {} }, local: store, history: { state: null, pushState() {}, replaceState() {}, back() {} } };
  const { app } = comfortable(undefined, kept);
  assert.equal(app.document.documentElement.dataset.look, undefined);
  await app.connect({ stay: true });
  await app.click("view", "profile");
  await app.change("look", "dark");
  assert.equal(app.document.documentElement.dataset.look, "dark");
  assert.equal(comfortable(undefined, kept).app.document.documentElement.dataset.look, "dark");
  await app.change("look", "");
  assert.equal(app.document.documentElement.dataset.look, undefined);
});

test("阅读时按 ⌘K 去搜索，不留下多余的后退", async () => {
  const { app, kept, open } = pageReader();
  await open();
  assert.equal(kept.history.state.open, true);
  app.document.dispatchEvent(Object.assign(new app.window.Event("keydown", { bubbles: true, cancelable: true }), { key: "k", metaKey: true }));
  await app.settle();
  await app.settle();
  assert.deepEqual([app.$("dialog").open, app.focus().id, Boolean(kept.history.state.open)], [false, "shelf-query", false]);
});

test("文章还在保存时打的字归搜索，不会变成快捷键", async () => {
  let finish;
  const { app, key } = comfortable(op => op === "personal_patch" ? new Promise(resolve => { finish = () => resolve({ version: 1, confirmedAt: 100 }); }) : undefined);
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  await app.click("document", "a");
  await key("s");
  assert.equal(await key("/"), true);
  assert.equal(app.$("dialog").open, true);
  for (const letter of ["4", " ", "L", "x", "Backspace", "m", "Enter", "x"]) assert.equal(await key(letter), true);
  finish();
  await app.settle();
  await app.settle();
  assert.deepEqual([app.$("dialog").open, app.$("shelf-query").value], [false, "4 Lm"]);
  assert.equal(callsFor(app, "shelf").at(-1).query, "4 Lm");
  assert.deepEqual(callsFor(app, "personal_patch").map(call => Object.keys(call.set)), [["starred"]]);
  assert.equal(app.$("workspace-title").textContent, "书架");
});

test("没存成时留在文章里，后面打的字不会改动星标", async () => {
  let finish;
  const { app, key } = comfortable(op => op === "personal_patch" ? new Promise(resolve => { finish = resolve; }) : undefined);
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  await app.click("document", "a");
  await key("s");
  await key("/");
  assert.equal(app.focus().id, "dialog-title");
  await key("g");
  assert.equal(await key("k", { ctrlKey: true }), true);
  for (let i = 0; i < 4; i++) { finish({ status: 503, body: { error: "busy" } }); await app.settle(); }
  assert.equal(app.$("dialog").open, true);
  const sent = callsFor(app, "personal_patch").length;
  for (const letter of ["l", "m", "4"]) assert.equal(await key(letter), true);
  assert.deepEqual([callsFor(app, "personal_patch").length, app.$("dialog").open], [sent, true]);
});

test("只显示一次的密钥不会因为误按一个键就丢", async () => {
  const { app, key } = comfortable(op => ({
    capabilities: { ...cloudMember, library: shelfCaps.library, memberModels: true }, devices: { items: [], requests: [] },
    relays: { items: [], waiting: 0, everybody: false }, relay_add: { id: "r1", key: "relay-secret" } })[op], undefined, { ...fixture(), service: "cloud" });
  await app.connect();
  await key("4");
  await app.click("relay-add");
  app.$("relay-form").querySelector('[name="label"]').value = "书房";
  await app.fire(app.$("relay-form"), "submit");
  const asked = [];
  app.confirmWith(message => { asked.push(message); return false; });
  await key("1");
  await key("/");
  await key("k", { metaKey: true });
  await key("4");
  assert.equal(asked.length, 3);
  assert.equal(app.$("relay-key").textContent, "relay-secret");
  app.confirmWith(() => true);
  await key("1");
  assert.equal(app.$("workspace-title").textContent, "今天");
});

test("信息按日期分组，一天的可以一起标为已读", async () => {
  const now = new Date().setHours(12, 0, 0, 0) / 1000;
  const items = [["a", now], ["b", now - 60], ["c", now - 86400], ["d", now - 400 * 86400]].map(([id, updated]) => labelled(id, { category: "信息", read: id === "b", updated }));
  let refuse = false;
  const { app } = comfortable((op, body) => op === "shelf" ? { items: structuredClone(items), next: null } :
    op === "mark_read" ? refuse ? { status: 503, body: { error: "busy" } } : { marked: 1 } :
    op === "capabilities" ? { ...shelfCaps, library: { ...shelfCaps.library, markRead: true } } : undefined);
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  assert.equal(app.document.querySelector(".shelf-day"), null);
  await app.click("shelf-category", "信息");
  const days = () => [...app.document.querySelectorAll(".shelf-day")].map(day => [day.querySelector("h2").textContent.trim().slice(0, 2), day.querySelectorAll(".row").length,
    day.querySelector("[data-action=shelf-read]")?.textContent ?? ""]);
  assert.deepEqual(days().map(([, ...rest]) => rest), [[2, "标为已读 · 1"], [1, "标为已读 · 1"], [1, "标为已读 · 1"]]);
  assert.deepEqual(days().slice(0, 2).map(([name]) => name), ["今天", "昨天"]);
  app.document.querySelector("[data-action=shelf-read]").click();
  for (let i = 0; i < 4; i++) await app.settle();
  assert.deepEqual(callsFor(app, "mark_read"), [{ items: [{ kind: "doc", id: "a" }] }]);
  assert.deepEqual(days().map(([, ...rest]) => rest[1]), ["", "标为已读 · 1", "标为已读 · 1"]);
  refuse = true;
  app.document.querySelector("[data-action=shelf-read]").click();
  for (let i = 0; i < 4; i++) await app.settle();
  assert.equal(days()[1][2], "标为已读 · 1");
});

test("固定的来源排在侧栏，别的设备刚固定的也保留", async () => {
  let fields = {}, version = 0, clash = true;
  const { app } = comfortable((op, body) => {
    if (op === "capabilities") return { ...shelfCaps, library: { ...shelfCaps.library, series: true, pins: true } };
    if (body.target?.kind !== "preferences") return undefined;
    if (op === "personal_get") return { version, fields };
    if (clash) { clash = false; fields = { pins: ["别处固定的"] }; version = 5; return { status: 409, body: { error: "version_conflict" } }; }
    assert.equal(body.baseVersion, version);
    fields = { ...fields, ...body.set };
    return { version: ++version, confirmedAt: 1 };
  });
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  assert.match(app.$("collections").textContent, /常看来源/);
  await app.click("shelf-category", "播客");
  await app.click("shelf-series", "节目甲");
  await app.click("shelf-pin", "节目甲");
  await app.settle();
  assert.deepEqual(fields.pins, ["别处固定的", "节目甲"]);
  assert.match(app.$("collections").textContent, /固定来源别处固定的节目甲/);
  await app.click("shelf-pin", "节目甲");
  await app.settle();
  assert.deepEqual(fields.pins, ["别处固定的"]);
});

test("本周复盘摘录自己的资料，每周一篇，原文里的符号不当作格式", async () => {
  let written = [], elsewhere = false, held = null, release = () => {};
  const hold = () => { held = new Promise(resolve => { release = resolve; }); };
  const { app } = comfortable((op, body) => {
    if (op === "capabilities") return { ...shelfCaps, documentImport: true, library: shelfCaps.library };
    if (op === "shelf" && body.query) return { items: written, next: null };
    if (op === "shelf" && body.owned) return body.after ? { items: [labelled("b", { category: "播客", title: "第二篇" })], next: null } :
      { items: [labelled("a", { category: "信息", title: "# [标题]", summary: "1. <b>摘要" }), labelled("r", { category: "报告", title: "旧报告" })], next: "more" };
    if (op === "versions" && body.ids[0].startsWith("week-")) {
      const answer = { [body.ids[0]]: elsewhere ? 1 : null };
      return held ? held.then(() => answer) : answer;
    }
    if (op === "put") return body.id.length < 80 ? { status: 409, body: { error: "revision_conflict" } } : { id: body.id, rev: 1 };
  });
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  await app.click("shelf-category", "报告");
  await app.click("shelf-week");
  // Naming the report takes longer than one turn of the event loop.
  for (let i = 0; i < 20 && callsFor(app, "put").length < 2; i++) await new Promise(resolve => setTimeout(resolve, 10));
  await app.settle();
  const puts = callsFor(app, "put"), { title, body, category } = puts.at(-1);
  assert.equal(puts.length, 2);
  assert.notEqual(puts[0].request, puts[0].id);
  assert.notEqual(puts[0].id, puts[1].id);
  assert.match(title, /^周复盘：\d{4}年\d{1,2}月\d{1,2}日$/);
  assert.equal(category, "报告");
  assert.match(body, /本周共收录或修改 2 篇[\s\S]*## 信息 · 1 篇\n\n### \\# \[标题\]\n\n1\\. &lt;b>摘要[\s\S]*## 播客 · 1 篇\n\n### 第二篇/);
  assert.doesNotMatch(body, /旧报告/);
  await app.click("close");
  written = [labelled("w", { category: "报告", title })];
  app.document.querySelector("[data-action=shelf-week]").focus();
  await app.click("shelf-week");
  for (let i = 0; i < 3; i++) await app.settle();
  assert.equal(callsFor(app, "put").length, 2);
  assert.equal(callsFor(app, "reader").at(-1).id, "w");
  await app.click("close");
  written = [];
  elsewhere = true;
  app.document.querySelector("[data-action=shelf-week]").focus();
  // The answer is held back, because a fast computer would finish the report before the next press.
  hold();
  await app.click("shelf-week");
  // An article opened in the meantime stays.
  await app.click("document", "a");
  release();
  for (let i = 0; i < 20 && callsFor(app, "put").length < 3; i++) await new Promise(resolve => setTimeout(resolve, 10));
  await app.settle();
  assert.equal(callsFor(app, "put").length, 3);
  assert.equal(callsFor(app, "reader").at(-1).id, "a");
  // The list behind it still gets the new report.
  assert.equal(callsFor(app, "shelf").at(-1).category, "报告");
  await app.click("close");
  // Somebody who searches meanwhile keeps the results.
  const opened = callsFor(app, "reader").length;
  hold();
  await app.click("shelf-week");
  await searchShelf(app, "别的");
  assert.equal(callsFor(app, "reader").length, opened);
  release();
  for (let i = 0; i < 20 && callsFor(app, "put").length < 4; i++) await new Promise(resolve => setTimeout(resolve, 10));
  for (let i = 0; i < 3; i++) await app.settle();
  assert.equal(callsFor(app, "put").length, 4);
  assert.equal(callsFor(app, "reader").length, opened);
  assert.equal(callsFor(app, "shelf").at(-1).query, "别的");
});

test("PDF 的文字按段落合起来，不当作 Markdown，读不了时说明原因", async () => {
  const context = vm.createContext({ Error, console, TextEncoder, setTimeout, clearTimeout });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "pdf-text.js"), "utf8"), context);
  const line = (str, bottom, { left = 50, width = 400, height = 10 } = {}) => ({ str, width, height, transform: [height, 0, 0, height, left, bottom], hasEOL: true });
  let pages = [[line("标题", 700, { width: 60, height: 18 }), line("数据中心正在争夺", 670), line("稳定的电力。", 655, { width: 100 }), line("The sup-", 620), line("ply of *power*", 605), line("grows", 590, { width: 40 }),
    line("# 1", 560, { width: 20 }), line("\u0000见 https://a.invalid/b_c.html，d_e\ud800", 520, { width: 30 })], [], [line("第二栏接着", 700), line("上一栏", 300), line("继续", 690, { left: 320, width: 30 })]];
  const file = () => ({ numPages: pages.length, getPage: async n => ({ getTextContent: async () => ({ items: pages[n - 1] }), cleanup() {} }), getMetadata: async () => ({ info: { Title: "Microsoft Word - a.docx" } }) });
  let fail = null, destroyed = 0;
  const read = context.createPdfText({ load: async () => ({ GlobalWorkerOptions: {}, getDocument: () => ({ promise: fail ? Promise.reject(fail) : Promise.resolve(file()), destroy: () => destroyed++ }) }) });
  const seen = [];
  const found = await read(new Uint8Array(), (...step) => seen.push(step.join("/")));
  assert.equal(found.body, "## 第 1 页\n\n标题\n\n数据中心正在争夺稳定的电力。\n\nThe supply of \\*power\\* grows\n\n\\# 1\n\n见 <https://a.invalid/b_c.html>，d\\_e\n\n## 第 3 页\n\n第二栏接着\n\n上一栏继续\n");
  assert.deepEqual([found.title, found.pages, found.read, found.empty, seen.at(-1)], ["", 3, 3, 1, "3/3"]);
  assert.equal(await read(new Uint8Array(), undefined, () => true), null);
  pages = [[]];
  await assert.rejects(read(new Uint8Array()), /没有文字层/);
  fail = Object.assign(new Error(), { name: "PasswordException" });
  await assert.rejects(read(new Uint8Array()), /有密码/);
  fail = new Error();
  await assert.rejects(read(new Uint8Array()), /可能已损坏/);
  assert.equal(destroyed, 5);
});

test("摘录和 PDF 里的符号照原样显示，网址和公式不变", () => {
  const context = vm.createContext({});
  vm.runInContext(fs.readFileSync(path.join(__dirname, "pdf-text.js"), "utf8"), context);
  for (const [text, written] of [["见 https://a.invalid/b_c 和 www.b.invalid/d_e", "见 <https://a.invalid/b_c> 和 www.b.invalid/d_e"], ["(https://a.invalid/x_(y)).", "(<https://a.invalid/x_(y)>)."], ["见https://a.invalid/b，运行c_d", "见<https://a.invalid/b>，运行c\\_d"], ["[1]: https://a.invalid/x", "[1]\\: <https://a.invalid/x>"],
    ["公式 $x_1$，价格 $5 和 $6 a_b", "公式 $x_1$，价格 $5 和 $6 a\\_b"], ["==a== ~~b~~ [[c]] [^2]", "&#61;&#61;a&#61;&#61; \\~\\~b\\~\\~ &#91;[c]] &#91;^2]"], ["&copy; R&D", "&amp;copy; R&D"],
    ["2. 方法", "2\\. 方法"], ["- a", "\\- a"], ["3~5", "3~5"], ["<img src=x>", "&lt;img src=x>"], ["a[i](x) `~/a`", "a[i]&#40;x) &#96;~/a&#96;"], ["<!-- a -->", "&lt;!-- a -->"]])
    assert.equal(context.plainMarkdown(text), written);
});

test("PDF 转过的页面、表格、列表和断开的词都分得清，载入失败后可以重试", async () => {
  const context = vm.createContext({ Error, console, TextEncoder, setTimeout, clearTimeout });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "pdf-text.js"), "utf8"), context);
  const at = (str, left, bottom, width, hasEOL = false, turned = false) => ({ str, width, height: 10, hasEOL, transform: turned ? [0, 10, -10, 0, -bottom, left] : [10, 0, 0, 10, left, bottom] });
  let items = [], title = "", worker = false;
  const asked = [];
  const read = context.createPdfText({ load: async again => { asked.push(again); return { GlobalWorkerOptions: {}, getDocument: () => ({ destroy() {}, promise: worker ?
    Promise.reject(new Error('Setting up fake worker failed: "x".')) : Promise.resolve({ numPages: 1, getPage: async () => ({ getTextContent: async () => ({ items }), cleanup() {} }), getMetadata: async () => ({ info: { Title: title } }) }) }) }; } });
  const body = async () => (await read(new Uint8Array())).body.replace("## 第 1 页\n\n", "").trim();
  items = [at("full line one", 50, 700, 400, true, true), at("goes on", 50, 688, 400, true, true), at("Another paragraph", 50, 640, 400, true, true)];
  assert.equal(await body(), "full line one goes on\n\nAnother paragraph");
  items = [at("Year", 50, 700, 30), at("Cost", 400, 700, 50, true), at("2023", 50, 688, 30), at("300", 400, 688, 50, true)];
  assert.equal(await body(), "Year Cost\n\n2023 300");
  items = [at("1.", 50, 700, 10), at("The committee notes the", 90, 700, 360, true), at("report of 2020 with", 50, 688, 400, true), at("3.5 percent", 50, 676, 400, true)];
  assert.equal(await body(), "1\\. The committee notes the report of 2020 with 3.5 percent");
  items = [at("• one", 50, 700, 400, true), at("• two", 50, 688, 400, true)];
  assert.equal(await body(), "• one\n\n• two");
  items = [at("elec\u00ad", 50, 700, 400, true), at("tricity https://a.invalid/data-", 50, 688, 400, true), at("center", 50, 676, 400, true)];
  assert.equal(await body(), "electricity <https://a.invalid/data-center>");
  items = [at("שלום", 400, 700, 40), at("עולם", 350, 700, 40, true)];
  assert.equal(await body(), "שלום עולם");
  for (const [name, kept] of [["红楼梦", "红楼梦"], ["Êý¾ÝÖÐÐÄ", ""], ["A real title", "A real title"], ["report.docx", ""], ["(anonymous)", ""]]) {
    title = name;
    assert.equal((await read(new Uint8Array())).title, kept);
  }
  worker = true;
  await assert.rejects(read(new Uint8Array()), /检查网络/);
  worker = false;
  await body();
  assert.deepEqual(asked, ["", "?1"]);
});

test("阅读页：节目两份稿子共用一份目录，点另一份的小标题会切过去，相关推荐在最后一项", async () => {
  const items = [1, 2, 3, 4].map(n => ({ ...shelfItem("doc", "r" + n, "推荐" + n), category: "剪藏", source: "来源", summary: "一句话" + n, words: ["电网"] }));
  const caps = { ...stage15Caps("team"), library: { version: 1, related: true } };
  const app = page(fixture(), (op, body) => {
    if (op === "capabilities") return caps;
    if (op === "shelf") return { items: [shelfItem("job", "j")], next: null };
    if (op === "reader") return readingItem("job", "j", { section: "summary", summary: "## 要点\n\n小结", body: "## 开场\n\n正文\n\n## 结尾\n\n完" });
    if (op === "related") return { items };
    if (op === "reading_save") return { version: body.version + 1 };
  });
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  await app.click("episode-reader", "j");
  await app.settle();
  const names = () => [...app.$("reader-outline").querySelectorAll("button")].map(entry => entry.textContent);
  const list = ["小结", "要点", "整理稿", "开场", "结尾", "相关推荐"];
  assert.deepEqual(names(), list);
  assert.match(app.$("reader-related").textContent, /相关推荐\s*推荐1\s*一句话1\s*剪藏 · 来源/);
  assert.doesNotMatch(app.$("reader-related").textContent, /推荐4/);
  await app.click("reader-heading", "2");
  assert.match(app.$("reader-scroll").textContent, /正文/);
  assert.equal(app.focus().textContent, "结尾");
  assert.deepEqual(names(), list);
  assert.equal(app.$("reader-outline").querySelector("[aria-current]").textContent, "结尾");
  await app.click("reader-heading", "related");
  assert.equal(app.focus().textContent, "相关推荐");
  assert.equal(app.$("reader-outline").querySelector("[aria-current]").textContent, "相关推荐");
});

test("阅读页：笔记超过 4 条先列 3 条，整段批注也列出，窄窗口时跟在正文后面", async () => {
  const marks = Object.fromEntries([0, 1, 2, 3, 4].map(n => ["n" + n, { ...phoneMark, start: 9 + n, end: 10 + n, quote: "两项**安排**"[n], note: "笔记" + n }]));
  const { app, open } = markedReader({ marks });
  await open();
  const rows = () => app.$("reader-marks").querySelectorAll("li").length;
  assert.equal(rows(), 3);
  await app.click("exact-all");
  assert.equal(rows(), 5);
  await app.click("exact-all");
  await app.click("reader-mark", "2");
  assert.match(app.$("reader-remarks").textContent, /整段批注 1/);
  await app.fire(app.$("reader-side-toggle"), "click");
  assert.equal(app.$("reader-notes").contains(app.$("reader-remarks")), true);
  assert.equal(rows(), 5);
});

test("阅读版式：原来的默认宽度换成 840，自己调过的保留", () => {
  const context = vm.createContext({ document: {}, localStorage: { getItem: () => context.saved, setItem: (_, text) => { context.saved = text; } } });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "reader-text.js"), "utf8"), context);
  const view = context.createReaderText();
  const width = saved => { context.saved = JSON.stringify(saved); return view.load().width; };
  assert.deepEqual([width({ width: 666, size: 21 }), width({ width: 700 }), width({ width: 666, version: 2 })], [840, 700, 666]);
  view.save({ ...view.defaults(), width: 666 });
  assert.equal(view.load().width, 666);
});

test("阅读页：右栏收起再打开，笔记只显示一份，正在写的也不丢", async () => {
  const { app, open } = markedReader();
  await open();
  await app.fire(app.$("reader-side-toggle"), "click");
  await app.click("exact-edit", "m1");
  assert.equal(app.$("reader-p-0").querySelectorAll("#exact-note").length, 1);
  await app.fire(app.$("reader-side-toggle"), "click");
  assert.equal(app.$("reader-p-0").querySelector("[data-exact-notes]").textContent, "");
  assert.equal(app.$("reader-scroll").querySelectorAll("#exact-note").length, 1);
  assert.equal(app.$("reader-marks").querySelector("#exact-note").value, "手机上写的");
});

test("阅读页：「更多」里进入专注后面板收起，焦点回到按钮", async () => {
  const { app, open } = markedReader();
  await open();
  await app.fire(app.$("reader-more-toggle"), "click");
  assert.equal(app.$("reader-more").hidden, false);
  app.$("reader-focus").focus();
  await app.fire(app.$("reader-focus"), "click");
  assert.equal(app.$("reader-more").hidden, true);
  assert.equal(app.$("reader-side").hidden, true);
  assert.equal(app.focus(), app.$("reader-more-toggle"));
});

test("阅读页：提问先把文章加入选材再打开复盘，选材满了就留在原文", async () => {
  const run = async paragraphs => {
    const caps = stage15Caps("team");
    const app = page(fixture(), (op, body) => {
      if (op === "capabilities") return caps;
      if (op === "shelf") return { items: [shelfItem("doc", "d1"), shelfItem("doc", "d2")], next: null };
      if (op === "reader") return readingItem("doc", body.id, { body: Array.from({ length: paragraphs }, (_, n) => body.id + "正文" + n).join("\n\n") });
      if (op === "reading_save") return { version: body.version + 1 };
    });
    await app.connect({ stay: true });
    await app.click("view", "shelf");
    await app.click("document", "d1");
    await app.click("reader-ask");
    await app.settle();
    assert.equal(app.$("dialog").open, false);
    assert.equal(app.$("workspace-title").textContent, "复盘");
    await app.click("view", "shelf");
    await app.click("document", "d2");
    await app.click("reader-ask");
    await app.settle();
    return app.$("dialog").open;
  };
  assert.equal(await run(2), false);
  assert.equal(await run(40), true);
});

// 复盘 with its four pages, and questions over the whole library.
function lookingBack(state = {}) {
  Object.assign(state, { topics: [{ name: "电网", count: 3, fresh: 1, kind: "技术" }, { name: "电网技术", count: 1, fresh: 0, kind: "技术" }], alike: [{ one: "电网", other: "电网技术" }], preferences: { version: 0, fields: {} }, saved: null, version: 0, ...state });
  const quote = (id, words, more = {}) => ({ kind: "doc", id, title: "文章" + id, category: "剪藏", source: "周刊", updated: 1000, section: "body", paragraph: 1, start: 0, quote: words, note: "", at: 900, ...more });
  const doc = id => readingItem("doc", id, { rev: 1, title: "文章" + id, owner: "A", body: "开头\n\n" + id + "第二段\n\n" + id + "第三段" });
  const caps = { version: 1, service: "cloud", role: "member", paired: false, workspace: "ws", member: "A", subscriptionSources: true, reading: true,
    library: { version: 1, lookBack: true }, continuity: { version: 1, recent: true, review: true, handoff: true }, reviewAnswers: true, reviewChoice: "digest", memberModels: true, reports: { version: 1, save: true },
    episodeTerms: { paidModel: true, payer: "member", provider: "openrouter", model: "some/model" } };
  const app = page({ ...reviewSnapshot, service: "cloud" }, (op, body) => {
    if (op === "capabilities") return caps;
    if (op === "look_back") return state.overview ?? { read: 2, marked: 5, top: { name: "电网", count: 4 }, common: [{ name: "电网", count: 4 }], quotes: [quote("d1", "第一句划线"), quote("d2", "第二句 <b>划线</b>")], topics: 2 };
    if (op === "noted") return body.after ? { articles: 2, marks: 2, items: [{ kind: "doc", id: "d2", title: "文章d2", category: "", source: "", updated: 1, remark: "整篇备注", marks: [] }], next: null }
      : { articles: 2, marks: 2, items: [{ kind: "doc", id: "d1", title: "文章d1", category: "", source: "", updated: 1, remark: "", marks: [quote("d1", "第一句划线", { note: "我的批注" })] }], next: [1, "doc", "d1"] };
    if (op === "topics") return body.beside ? { count: 3, beside: [{ name: "机房", count: 2 }] } : { topics: state.topics, alike: state.alike };
    if (op === "topic_merge") { state.alike = []; return { items: [{ kind: "doc", id: "d1", tags: ["电网技术"] }] }; }
    if (op === "topic_restore") return { restored: body.items.length };
    if (op === "personal_get") return state.preferences;
    if (op === "personal_patch") return { version: 1 };
    if (op === "review_find") return state.find?.(body) ?? { items: ["d1", "d2"].map(id => ({ kind: "doc", id, rev: 1, title: "文章" + id, category: "剪藏", source: "周刊", updated: 1, paragraphs: [{ section: "body", paragraph: 1, text: id + "第二段" }] })) };
    if (op === "shelf") return { items: [shelfItem("doc", "d1"), shelfItem("doc", "d2")], next: null };
    if (op === "reader") return doc(body.id);
    if (op === "versions") return state.versions ?? { d1: 1, d2: 1 };
    if (op === "continuity_list") return { items: [] };
    if (op === "review_ask" || op === "review_answer") return { id: body.id, kind: "answer", model: "some/model", state: "done", text: "结论[2]。", sourceIndices: [1] };
    if (op === "review_save") { state.saved = { version: ++state.version, confirmedAt: 5, sources: body.sources, content: body.content }; return { version: state.version, confirmedAt: 5 }; }
    if (op === "review_get") return state.saved;
  });
  const settle = async () => { for (let i = 0; i < 8; i++) await app.settle(); };
  const open = async () => { await app.connect({ stay: true }); await app.click("view", "lookback"); await settle(); };
  const list = () => app.$("main-list").textContent.replace(/\s+/g, " ");
  const type = async (id, value) => { app.$(id).value = value; await app.fire(app.$(id), "input"); };
  const ask = async (words = "电网为什么重要？") => { await type("lookback-question", words); await app.fire(app.$("lookback-ask"), "submit"); await settle(); };
  const material = async (index, checked) => { const box = app.document.querySelectorAll("[data-material]")[index]; box.checked = checked; await app.fire(box, "change"); await settle(); };
  return { app, state, settle, open, list, type, ask, material };
}

test("复盘四页：概览、读书笔记、复盘报告和主题，划线能回到原文", async () => {
  const { app, open, list, settle } = lookingBack();
  await open();
  assert.match(list(), /近 7 天，阅读 2 篇，划线 5 处.*电网.*共 4 处.*往期划线换一条第一句划线/);
  await app.click("lookback-next");
  assert.match(list(), /第二句 划线|第二句 <b>划线<\/b>/);
  assert.equal(app.$("main-list").querySelector(".old-quote b"), null);
  await app.click("lookback-tab", "notes");
  await settle();
  assert.match(list(), /2 篇，2 处划线.*文章d1.*第一句划线批注我的批注/);
  await app.click("lookback-more");
  await settle();
  assert.match(list(), /文章d1.*文章d2.*整篇备注/);
  await app.click("lookback-tab", "reports");
  await settle();
  assert.match(list(), /历史报告/);
  assert.equal(callsFor(app, "shelf").at(-1).category, "报告");
  await app.click("lookback-tab", "topics");
  await settle();
  await app.click("lookback-topic", "电网");
  await settle();
  assert.equal(app.$("workspace-title").textContent, "电网");
  assert.equal(callsFor(app, "shelf").at(-1).tag, "电网");
  assert.match(app.$("page-side").textContent, /相关主题.*机房/s);
  await app.click("lookback-marks", "电网");
  await settle();
  assert.equal(callsFor(app, "noted").at(-1).tag, "电网");
  await app.click("lookback-quote");
  await settle();
  assert.equal(callsFor(app, "reader").at(-1).id, "d1");
});

test("旧服务没有复盘数据时，仍打开原来的复盘页", async () => {
  const { app } = answering();
  await app.connect({ stay: true });
  await app.click("view", "review");
  assert.equal(callsFor(app, "look_back").length, 0);
  assert.equal(app.document.querySelector(".shelf-tabs [data-action=lookback-tab]"), null);
});

test("主题：合并后能撤销，不是同一个和分类只改自己的偏好", async () => {
  const { app, state, open, list, settle } = lookingBack();
  state.preferences = { version: 4, fields: { topics: { kinds: { 机房: "商业" }, apart: ["甲\n乙"] } } };
  await open();
  await app.click("lookback-tab", "topics");
  await settle();
  await app.click("lookback-apart", "0");
  await settle();
  const [saved] = callsFor(app, "personal_patch");
  assert.equal(saved.baseVersion, 4);
  assert.deepEqual(saved.set, { topics: { kinds: { 机房: "商业" }, apart: ["甲\n乙", "电网\n电网技术"] } });
  await app.click("lookback-merge", "0");
  await settle();
  const [merge] = callsFor(app, "topic_merge");
  assert.deepEqual([merge.gone, merge.into], ["电网技术", "电网"]);
  assert.match(list(), /已把「电网技术」合并到「电网」，改动 1 篇/);
  await app.click("lookback-undo");
  await settle();
  assert.deepEqual(callsFor(app, "topic_restore")[0].items, [{ kind: "doc", id: "d1", tags: ["电网技术"] }]);
  assert.doesNotMatch(list(), /已把「/);
});

test("提问：先列出资料，去掉的不发送，点发送才交给模型，编号对应出处", async () => {
  const { app, open, list, ask, material, settle } = lookingBack();
  await open();
  await ask();
  assert.equal(app.$("workspace-title").textContent, "提问");
  assert.equal(callsFor(app, "review_find")[0].question, "电网为什么重要？");
  assert.equal(callsFor(app, "review_ask").length, 0);
  assert.match(list(), /将发送的资料.*2 篇，2 段.*发送给 OpenRouter 的 some\/model/);
  await material(0, false);
  assert.match(list(), /1 篇，1 段/);
  await material(app.document.querySelectorAll("[data-material]").length - 1, true);
  assert.match(list(), /2 篇，2 段/);
  const shown = [...app.document.querySelectorAll(".material b")].map(el => el.textContent);
  await app.click("answer-ask");
  await settle();
  await app.flushTimers();
  await settle();
  const [sent] = callsFor(app, "review_ask");
  assert.deepEqual(sent.sources.map(source => "文章" + source.id), shown);
  assert.match(list(), /结论\[2\]/);
  assert.match(app.$("page-side").textContent.replace(/\s+/g, " "), new RegExp("出处.*2 ?" + shown[1]));
});

test("提问：去掉一篇后只发送其余的，重新找资料保留亲手选的段落", async () => {
  const { app, open, ask, material, settle, list } = lookingBack();
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  await app.click("document", "d1");
  await settle();
  await app.click("reader-pick-all");
  await settle();
  await app.click("close");
  await app.click("view", "lookback");
  await settle();
  await ask();
  assert.equal(callsFor(app, "review_find").length, 0);
  await app.click("answer-gather");
  await settle();
  assert.match(list(), /文章d1.*文章d2/);
  await app.click("answer-gather");
  await settle();
  const boxes = [...app.document.querySelectorAll("[data-material]")];
  assert.equal(boxes.length, 2);
  await material(1, false);
  await app.click("answer-ask");
  await settle();
  const [sent] = callsFor(app, "review_ask");
  assert.deepEqual([...new Set(sent.sources.map(source => source.id))], ["d1"]);
  assert.equal(sent.sources.length, 3);
});

test("提问：没找到资料时说明，换账号后问题和资料都清掉", async () => {
  const { app, state, open, ask, list, settle } = lookingBack();
  state.find = () => ({ items: [] });
  await open();
  await ask();
  assert.match(app.$("feedback").textContent, /没有找到相关资料/);
  assert.equal(app.$("review-question").value, "电网为什么重要？");
  assert.doesNotMatch(list(), /将发送的资料/);
  app.confirmWith(() => true);
  await app.fire(app.$("disconnect"), "click");
  await settle();
  assert.doesNotMatch(app.$("main-list").textContent, /电网/);
});

test("提问：新问题重新找资料，打开别的提问不带来去掉的资料", async () => {
  const { app, open, ask, material, settle, list } = lookingBack();
  await open();
  await ask("第一个问题");
  await material(0, false);
  await app.click("view", "lookback");
  await settle();
  await ask("第二个问题");
  assert.deepEqual(callsFor(app, "review_find").map(call => call.question), ["第一个问题", "第二个问题"]);
  assert.match(list(), /2 篇，2 段/);
  assert.equal(app.document.querySelectorAll("[data-material]").length, 2);
});

test("提问：找资料时按关键词查找，不会一直停在正在找资料", async () => {
  const { app, state, open, ask, settle, list } = lookingBack();
  let answer;
  state.find = () => new Promise(resolve => { answer = () => resolve({ items: [] }); });
  await open();
  await ask();
  assert.match(list(), /正在找资料/);
  await app.click("find-open");
  app.$("find-form").querySelector("[name=words]").value = "电网";
  await app.fire(app.$("find-form"), "submit");
  answer();
  await settle();
  assert.doesNotMatch(list(), /正在找资料/);
});

test("复盘：共享撤回后划线马上消失，读完返回时列表不缩短，快捷键 3 能打开", async () => {
  const { app, state, open, list, settle } = lookingBack();
  await app.connect({ stay: true });
  app.document.dispatchEvent(Object.assign(new app.window.Event("keydown", { bubbles: true, cancelable: true }), { key: "3" }));
  await settle();
  assert.equal(app.$("workspace-title").textContent, "复盘");
  await app.click("lookback-tab", "notes");
  await settle();
  await app.click("lookback-more");
  await settle();
  await app.click("lookback-quote");
  await settle();
  await app.click("close");
  await settle();
  assert.match(list(), /文章d1.*文章d2/);
  state.versions = { d2: 1 };
  await app.tick(5000);
  await settle();
  assert.doesNotMatch(list(), /文章d1|第一句划线/);
  assert.match(list(), /文章d2/);
});

test("浏览来源、我的分页、生成报告和收录里的订阅", async () => {
  const caps = { ...shelfCaps, library: { ...shelfCaps.library, sources: true, home: true, lookBack: true } };
  const source = (name, extra = {}) => ({ name, category: "信息", count: 2, unread: 1, updated: 1760000000, latest: { kind: "doc", id: "d1", title: "最新一篇" }, ...extra });
  const app = page(fixture(), op => ({ capabilities: caps, shelf_facets: shelfFacets, sources: { items: [source("源甲"), source("源乙", { category: "论文" })] },
    home: { picks: [], recent: [], resume: null } })[op] ?? null);
  await app.connect();
  await app.click("view", "browse");
  assert.equal(app.$("workspace-title").textContent, "来源");
  assert.match(app.$("main-list").textContent, /源甲[\s\S]*最新一篇[\s\S]*源乙/);
  await app.click("shelf-origin", "论文");
  assert.doesNotMatch(app.$("main-list").textContent, /源甲/);
  await app.click("view", "profile");
  const panel = () => [...app.$("main-list").querySelectorAll(".profile-panel")].filter(el => !el.hidden).map(el => el.dataset.panel);
  assert.deepEqual(panel(), ["sync"]);
  await app.click("profile-tab", "account");
  assert.deepEqual(panel(), ["account"]);
});

const layoutView = () => {
  const context = vm.createContext({ window: {}, document: parseHTML("<body></body>").document });
  context.window.window = context.window;
  for (const name of ["markdown.js", "reader-text.js"]) vm.runInContext(fs.readFileSync(path.join(__dirname, name), "utf8"), context);
  context.window.markdown ??= context.markdown;
  return context.createReaderText();
};

test("划线排版：引文去掉 Markdown 符号，保留加粗和列表，小标题成一行加粗", () => {
  const view = layoutView(), box = parseHTML("<body></body>").document.body;
  box.innerHTML = view.quote({ words: "### 结论\n**组合优化**（如[芯片布局](https://example.com/a)）与==接入点==。[^note-1]", note: "对照<看>", go: ["exact-go", "m1"] });
  const words = box.querySelector(".hl-words");
  assert.equal(words.textContent.replace(/\s+/g, ""), "结论组合优化（如芯片布局）与接入点。");
  assert.deepEqual([...words.querySelectorAll("strong")].map(entry => entry.textContent), ["结论", "组合优化"]);
  assert.equal(words.querySelectorAll("a,mark,h3,button,sup").length, 0);
  assert.equal(box.querySelector(".hl-note").textContent, "批注对照<看>");
  assert.equal(box.querySelector(".hl-go").dataset.value, "m1");
  box.innerHTML = view.quote({ words: "正则 `[^a-z]` 匹配" });
  assert.equal(box.querySelector(".hl-words code").textContent, "[^a-z]");
  box.innerHTML = view.quote({ words: "- 甲\n- 乙" });
  assert.equal(box.querySelectorAll("li").length, 2);
  assert.equal(box.querySelector(".hl-go, .hl-note, .hl-fold"), null);
  box.innerHTML = view.quote({ words: "很长的话。".repeat(80) });
  assert.equal(box.querySelector(".hl").classList.contains("folded"), true);
  assert.equal(box.querySelector(".hl-fold").textContent, "展开");
});

test("节目开头的信息：标题下面说过的不再显示，其余放到正文后面", () => {
  const view = layoutView(), updated = new Date(2026, 11, 2, 12).getTime() / 1000;
  const of = (list, episode = true) => { const found = view.opening(list, { updated, source: "某节目", episode }); return JSON.parse(JSON.stringify([[...found.told], found.after])); };
  assert.deepEqual(of(["发表于：2026-12-02", "> 介绍", "原网页：https://a.example/1", "正文。"]), [[0], [1, 2]]);
  assert.deepEqual(of(["发表于：2026-12-02 · 时长：1:00:00", "正文。"]), [[], [0]]);
  assert.deepEqual(of(["- 时长：约 0:00\n- 播出时间：2026-12-02", "- 说明：本文由 AI 整理", "## 小结", "正文。"]), [[0], [1]]);
  for (const list of [["> 一句引语", "正文。"], ["- 第一点\n- 第二点", "正文。"], ["正文。", "发表于：2026-12-02"]]) assert.deepEqual(of(list), [[], []]);
  assert.deepEqual(of(["- 作者：小林", "正文。"], false), [[], []]);
});

test("划线排版：文章开头的来源和时间并进标题下面的一行", () => {
  const view = layoutView();
  assert.deepEqual({ ...view.sourceLines("- 来源：示例来源\n- 发布时间：2026年11月30日，19:14（UTC+1）\n- 收录时间：2025-12-02", 2026) },
    { source: "示例来源", address: "", published: "11 月 30 日", collected: "2025 年 12 月 2 日" });
  assert.equal(view.sourceLines("- 来源：[示例](https://example.com/a)", 2026).address, "https://example.com/a");
  assert.equal(view.sourceLines("- 来源：样例\n- 作者：某人", 2026), null);
  assert.deepEqual([view.sourceLines("- 来源：https://example.com/a", 2026).source, view.sourceLines("- 来源：某站 [原文](https://example.com/a)", 2026)], ["example.com", null]);
  assert.equal(view.sourceLines("正文。", 2026), null);
});

const listedDigests = {
  pages: [{ id: "p1", kind: "show", title: "节目甲", updated: 1760000000 }], tasks: [], listed: 3,
  topics: [{ name: "开发工具", items: ["doc:a", "doc:b"] }],
  items: [{ ref: "doc:a", title: "第一期", day: "2026-12-01" }, { ref: "doc:b", title: "第二期", day: "" }]
};
const offered = { model: "claude-sonnet-5-5", provider: "anthropic", calls: 1, mostCalls: 2, inputTokens: 1200, outputTokens: 7000,
  sent: 2, listed: 3, update: true, replaces: true, usd: 0.0724, mostUsd: 0.32, plan: "mark" };

test("节目页写总结：先给出模型、次数和费用，确认后才开始；专题要勾至少两期", async () => {
  const { app } = comfortable(op => op === "capabilities" ? { ...shelfCaps, digests: true, library: { ...shelfCaps.library, series: true } }
    : op === "digests" ? listedDigests : op === "digest_plan" ? offered : op === "digest_start" ? { id: "t1", state: "queued" } : undefined);
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  await app.click("shelf-category", "播客");
  await app.click("shelf-series", "节目甲");
  await app.click("digests");
  assert.deepEqual(callsFor(app, "digests").at(-1), { category: "播客", source: "节目甲" });
  await app.click("digest-plan", JSON.stringify(["topic", false]));
  assert.equal(callsFor(app, "digest_plan").length, 0);
  await app.click("digest-plan", JSON.stringify(["show", false]));
  assert.match(app.$("dialog").textContent, /claude-sonnet-5-5.*调用 1 次.*\$0\.0724.*旧稿进废纸篓/s);
  assert.equal(callsFor(app, "digest_start").length, 0);
  await app.click("digest-start");
  assert.deepEqual(callsFor(app, "digest_start"), [{ category: "播客", source: "节目甲", kind: "show", plan: "mark" }]);
  await app.click("digest-topic", "0");
  // The parsed page keeps the attribute only; a browser checks the boxes from it.
  for (const box of app.document.querySelectorAll("[data-digest-item]")) box.checked = box.hasAttribute("checked");
  await app.click("digest-plan", JSON.stringify(["topic", false]));
  assert.deepEqual(callsFor(app, "digest_plan").at(-1), { category: "播客", source: "节目甲", kind: "topic", topic: "开发工具", items: ["doc:a", "doc:b"] });
});

test("写作进行时刷新列表，不盖掉确认框，也不丢掉已勾选的内容", async () => {
  let progress = "第 1 步";
  const running = () => ({ ...listedDigests, tasks: [{ id: "t1", kind: "show", topic: "", state: "running", error: "", doc: "", progress }] });
  const { app } = comfortable(op => op === "capabilities" ? { ...shelfCaps, digests: true, library: { ...shelfCaps.library, series: true } }
    : op === "digests" ? running() : op === "digest_plan" ? offered : undefined);
  await app.connect({ stay: true });
  await app.click("view", "shelf");
  await app.click("shelf-category", "播客");
  await app.click("shelf-series", "节目甲");
  await app.click("digests");
  for (const box of app.document.querySelectorAll("[data-digest-item]")) box.checked = true;
  app.$("digest-topic").setAttribute("value", "自己起的名");
  app.$("digest-topic").value = "自己起的名";
  progress = "第 2 步";
  await app.flushTimers();
  assert.match(app.$("dialog").textContent, /第 2 步/);
  assert.equal(app.document.querySelectorAll("[data-digest-item][checked]").length, 2);
  assert.equal(app.$("digest-topic").getAttribute("value"), "自己起的名");
  for (const box of app.document.querySelectorAll("[data-digest-item]")) box.checked = true;
  await app.click("digest-plan", JSON.stringify(["topic", false]));
  progress = "第 3 步";
  await app.flushTimers();
  assert.ok(app.document.querySelector('[data-action="digest-start"]'));
});

test("服务没有总结能力时节目页不出现入口；拒绝原因用中文说明", async () => {
  const open = async digests => {
    const { app } = comfortable(op => op === "capabilities" ? { ...shelfCaps, digests, library: { ...shelfCaps.library, series: true } }
      : op === "digests" ? listedDigests : op === "digest_plan" ? { status: 409, body: { error: "summary_kept" } } : undefined);
    await app.connect({ stay: true });
    await app.click("view", "shelf");
    await app.click("shelf-category", "播客");
    await app.click("shelf-series", "节目甲");
    return app;
  };
  assert.equal((await open(false)).document.querySelector('[data-action="digests"]'), null);
  const app = await open(true);
  await app.click("digests");
  await app.click("digest-plan", JSON.stringify(["show", false]));
  assert.match(app.document.body.textContent, /您划过线、批注、改过/);
  assert.equal(callsFor(app, "digest_start").length, 0);
});

test("YouTube 频道可以列出全部往期，没读完时说明", async () => {
  const snapshot = fixture();
  snapshot.sources[0] = { ...snapshot.sources[0], kind: "podcast", url: "https://www.youtube.com/channel/UC0000000000000000000000" };
  const app = page(snapshot, (op) => op === "subscription_check" ? { ...snapshot, partial: ["s0"] } : undefined);
  await app.connect();
  await app.click("view", "sources");
  await app.click("source-more", "s0");
  await app.click("check-all", "s0");
  assert.deepEqual(callsFor(app, "subscription_check"), [{ ids: ["s0"], everything: true }]);
  assert.match(app.document.body.textContent, /往期列表没有读完/);
  await app.click("source-more", "s1");
  assert.equal(app.document.querySelector('[data-action="check-all"]'), null);
});
