// 复盘: what the person read and marked lately, the notes by article, the reports, and the topics. No model is asked here.
// A service without the capability never gets here. Then 复盘 opens the page for questions, as before.
globalThis.createLookBack = host => {
  const { $, esc, button, option, post, notify } = host;
  const tabs = { "": "概览", notes: "读书笔记", reports: "复盘报告", topics: "主题" };
  const scopes = { "": "全部资料", recent: "近 30 天", noted: "有笔记的文章" };
  const kinds = ["技术", "机构", "商业"];
  const step = 40, latest = 6, few = 40, longest = 400;
  const blank = () => ({ tab: "", topic: "", marks: "" });

  // `topic` lists the articles of one topic, and `marks` the highlights in them. Both are pages of their own.
  let chosen = blank(), ticket = 0;
  let overview = null, topics = null, beside = null, trouble = {};
  // The list of the page: { key, items, next, loading, error } and the counts that came with it.
  let list = null, remarked = false, kind = kinds[0], shown = step, words = "", quote = 0;
  let question = "", scope = "", merging = false, merged = null, composing = false, waiting = false;

  const available = () => host.capabilities()?.library?.lookBack === true;
  const named = () => chosen.topic || chosen.marks;
  const keyOf = () => JSON.stringify([chosen, remarked]);
  const place = item => [item.category || (item.kind === "doc" ? "文章" : "播客"), item.source, host.day(item.updated)].filter(Boolean).map(esc).join("，");
  const failed = (name, action) => `<div class="empty"><p role="status">${esc(trouble[name])}</p><div class="actions">${button("重试", action)}</div></div>`;
  const wait = '<p class="empty muted" role="status">正在读取…</p>';

  // ---- What the service is asked

  // Only the latest answer of each kind counts.
  const turns = {};
  async function ask(name, work) {
    const active = ticket, turn = turns[name] = (turns[name] ?? 0) + 1;
    delete trouble[name];
    try {
      const reply = await work();
      if (active === ticket && turn === turns[name]) return reply;
    } catch (error) {
      if (active !== ticket || turn !== turns[name]) return null;
      if (error.status === 401) { host.lost(); return null; }
      trouble[name] = host.errorText(error);
      redraw();
    }
    return null;
  }

  async function loadOverview() {
    const reply = await ask("overview", () => post("look_back"));
    if (!Array.isArray(reply?.quotes) || !Array.isArray(reply.common)) return;
    overview = reply;
    redraw();
  }

  async function loadTopics() {
    const reply = await ask("topics", () => post("topics"));
    if (!Array.isArray(reply?.topics) || !Array.isArray(reply.alike)) return;
    topics = reply;
    redraw();
  }

  async function loadBeside() {
    const name = chosen.topic;
    const reply = await ask("beside", () => post("topics", { beside: name }));
    if (!Array.isArray(reply?.beside) || name !== chosen.topic) return;
    beside = { name, ...reply };
    redraw();
  }

  // The first page of the list, or the one after what is shown.
  async function loadList(more = false) {
    const key = keyOf(), before = list?.key === key ? list : null;
    if (more && (!before?.next || before.loading)) return;
    list = { ...(before ?? { items: [] }), key, loading: true, error: "" };
    if (more) redraw();
    const after = more ? before.next : null;
    const request = chosen.topic ? from => post("shelf", { query: "", after: from ?? "", today: 0, tag: chosen.topic })
      : chosen.tab === "reports" ? from => post("shelf", { query: "", after: from ?? "", today: 0, category: "报告" })
      : from => post("noted", { ...(from ? { after: from } : {}), ...(chosen.marks ? { tag: chosen.marks } : remarked ? { remarked } : {}) });
    const reply = await ask("list", async () => {
      const first = await request(after);
      // Read again as far as the list was open, so that the place in it stays.
      for (let pages = 1; !more && before && first?.next && first.items.length < before.items.length && pages < 25; pages++) {
        const { items, next } = await request(first.next);
        const seen = new Set(first.items.map(item => item.kind + " " + item.id));
        first.items.push(...items.filter(item => !seen.has(item.kind + " " + item.id)));
        first.next = next;
      }
      return first;
    });
    if (list.key !== key) return;
    if (!Array.isArray(reply?.items)) {
      if (trouble.list) { list.loading = false; list.error = trouble.list; redraw(); }
      return;
    }
    // Something may have moved between two pages.
    const known = new Set(more ? list.items.map(item => item.kind + " " + item.id) : []);
    list = { ...reply, key, items: [...(more ? list.items : []), ...reply.items.filter(item => !known.has(item.kind + " " + item.id))], next: reply.next, loading: false, error: "" };
    redraw();
  }

  const hasList = () => named() || ["notes", "reports"].includes(chosen.tab);
  function load() {
    if (!available()) return;
    if (hasList()) loadList();
    if (chosen.topic) loadBeside();
    if (chosen.topic || chosen.tab === "topics") loadTopics();
    if (!chosen.topic && chosen.tab !== "topics") loadOverview();
    if (!named() && !chosen.tab) loadReports();
  }
  let reports = null;
  async function loadReports() {
    const reply = await ask("reports", () => post("shelf", { query: "", after: "", today: 0, category: "报告" }));
    if (!Array.isArray(reply?.items)) return;
    reports = reply.items.slice(0, 3);
    redraw();
  }

  // ---- The parts of the page

  const line = (name, detail, action) => `<button type="button" class="side-line" data-action="${action}" data-value="${esc(name)}"><span>${esc(name)}</span><small>${detail}</small></button>`;
  const section = (name, body, tool = "") => body ? `<section><div class="side-head"><h2>${name}</h2>${tool}</div>${body}</section>` : "";
  const block = (name, body, tool = "") => `<section class="look-block"><div class="day-head"><h2>${name}</h2>${tool}</div>${body}</section>`;
  const short = text => [...text].length > longest ? [...text].slice(0, longest).join("") + "…" : text;

  function mark(item, entry) {
    const at = Number.isInteger(entry.paragraph) ? JSON.stringify([item.kind, item.id, entry.section, entry.paragraph]) : "";
    const text = entry.quote ? esc(short(host.plain(entry.quote))) : '<span class="muted">原文已不在文章里</span>';
    return `<div class="quote">${at ? `<button type="button" class="open" data-action="lookback-quote" data-value="${esc(at)}">${text}</button>` : `<p>${text}</p>`}
      ${entry.note.trim() ? `<p class="muted">批注：${esc(entry.note)}</p>` : ""}</div>`;
  }

  const noted = item => `<section class="noted"><h3>${host.opener(item)}</h3><small class="muted">${place(item)}</small>
    ${item.marks.map(entry => mark(item, entry)).join("")}${item.remark ? `<div class="quote"><p class="muted">备注</p><p class="words">${esc(item.remark)}</p></div>` : ""}</section>`;

  function listed(draw, none) {
    if (!list || list.key !== keyOf() || list.loading && !list.items.length) return wait;
    if (list.error && !list.items.length) return `<div class="empty"><p role="status">${esc(list.error)}</p><div class="actions">${button("重试", "lookback-reload")}</div></div>`;
    const items = list.items.filter(host.readable);
    return (items.map(draw).join("") || `<p class="empty muted">${none}</p>`) + (list.error ? `<p role="status">${esc(list.error)}</p>` : "") +
      (list.next ? `<p>${button(list.loading ? "正在读取…" : "继续显示", "lookback-more", "", "link", list.loading)}</p>` : "");
  }

  const asking = () => host.canAsk() ? `<form id="lookback-ask" class="ask-box"><textarea id="lookback-question" rows="1" maxlength="4800" aria-label="问题" placeholder="向资料库提问"></textarea>
    <div><label class="link-choice"><span class="unseen">范围</span><select id="lookback-scope">${Object.entries(scopes).map(([value, name]) =>
      option(value, name).replace("<option", scope === value ? "<option selected" : "<option")).join("")}</select></label><button type="submit">继续</button></div></form>` : "";

  const quotes = () => (overview?.quotes ?? []).filter(host.readable);
  function overviewPage() {
    const top = overview?.top, all = quotes(), one = all[quote % (all.length || 1)];
    const found = (reports ?? []).filter(host.readable);
    return `<div class="page-status"><span>${overview ? `近 7 天，阅读 ${overview.read} 篇，划线 ${overview.marked} 处` : ""}</span></div>${asking()}
      ${!overview ? trouble.overview ? failed("overview", "lookback-reload") : wait :
        (top ? block(esc(top.name), `<p class="muted">近 7 天划线最多的主题，共 ${top.count} 处</p>`, button("查看划线", "lookback-marks", top.name, "link")) : "") +
        block("往期划线", one ? `<div class="old-quote">${mark(one, one)}<small class="muted">${esc(one.title)}，${host.day(one.at || one.updated)}</small></div>`
          : '<p class="muted">暂无划线。阅读时选中文字，可以划线和写批注。</p>', all.length > 1 ? button("换一条", "lookback-next", "", "link") : "")}
      ${found.length ? block("最近报告", found.map(host.row).join(""), button("全部", "lookback-tab", "reports", "link")) : ""}`;
  }

  function notesPage() {
    const count = list?.key === keyOf() && Number.isInteger(list.articles) ? `${list.articles} 篇，${list.marks} 处划线` : "";
    return `<div class="page-status"><span>${count}</span><div class="actions"><div class="pills" role="group" aria-label="笔记">${[[false, "全部"], [true, "有批注"]].map(([value, name]) =>
      `<button type="button" data-action="lookback-remarked" data-value="${value}" aria-pressed="${remarked === value}">${name}</button>`).join("")}</div>
      ${button("按文章列表", "shelf-list", "notes", "link")}</div></div>${listed(noted, remarked ? "暂无批注。" : "暂无笔记。阅读时选中文字，可以划线和写批注。")}`;
  }

  // Each kind is a question to the member's own model. The page that asks lists the materials first, so they can be left out.
  const reportKinds = [["阅读复盘", "一段时间的阅读与收获", "recent"], ["剪藏复盘", "剪藏文章的内容归纳", "recent"],
    ["来龙去脉", "主题的演变过程", ""], ["观点检验", "对过往判断的检验", ""]];
  let subject = "";
  document.addEventListener("input", ({ target }) => { if (target.id === "report-topic") subject = target.value; });
  const maker = () => host.canAsk() ? block("生成报告", `<label>主题或判断<input id="report-topic" value="${esc(subject)}" maxlength="200" placeholder="例如：电网接入" autocomplete="off"></label>
    ${grid(reportKinds.map(([name, detail]) => line(name, detail, "lookback-report")))}
    <p class="muted">下一步列出将使用的资料，可以逐篇去掉，确认后才发给模型。写好的回答可以存为报告。</p>`) : "";
  function generate(key) {
    const [name, detail, scope] = reportKinds.find(entry => entry[0] === key) ?? [];
    const topic = $("report-topic")?.value.trim();
    if (!name) return;
    if (!topic) { notify("请先写一个主题或判断。", true); return $("report-topic")?.focus(); }
    host.ask(`${topic}。请按「${name}」写一份报告：${detail}，只根据所给资料，写明出处。`, scope, "", topic);
  }

  const reportsPage = () => host.week() + maker() + block("历史报告", listed(host.row, "写好的报告会列在这里。"),
    Number.isInteger(host.reports()) ? `<small class="muted">${host.reports()} 篇</small>` : "");

  const topicLine = (topic, detail = `${topic.count} 篇`) => line(topic.name, detail, "lookback-topic");
  const grid = lines => `<div class="topic-grid">${lines.join("")}</div>`;
  function topicsPage() {
    if (!topics) return trouble.topics ? failed("topics", "lookback-reload") : wait;
    const all = topics.topics, sought = words.trim().toLowerCase();
    const undo = merged ? `<p class="page-status" role="status"><span>已把「${esc(merged.gone)}」合并到「${esc(merged.into)}」，改动 ${merged.items.length} 篇。</span>${button("撤销", "lookback-undo", "", "link", merging)}</p>` : "";
    if (!all.length) return undo + '<p class="empty muted">暂无主题。整理文章时会写入标签，也可以在文章的「个人标记」里自己加。</p>';
    const search = `<div class="page-status"><span>${all.length} 个主题</span><label class="topic-search"><span class="unseen">搜索主题</span><input id="lookback-words" type="search" placeholder="搜索主题" value="${esc(words)}"></label></div>${undo}`;
    if (sought) {
      const hits = all.filter(topic => topic.name.toLowerCase().includes(sought));
      return search + (hits.length ? grid(hits.slice(0, 200).map(topic => topicLine(topic))) : '<p class="empty muted">没有找到。</p>');
    }
    // So few need no order.
    if (all.length < few) return search + grid(all.map(topic => topicLine(topic)));
    const fresh = all.filter(topic => topic.fresh).sort((a, b) => b.fresh - a.fresh).slice(0, latest);
    const own = all.filter(topic => topic.kind === kind), many = own.filter(topic => topic.count > 1), single = own.length - many.length;
    return search + (fresh.length ? block("近 30 天", grid(fresh.map(topic => topicLine(topic, `新增 ${topic.fresh} 篇`)))) : "") +
      block("全部主题", `${many.length ? grid(many.slice(0, shown).map(topic => topicLine(topic))) : '<p class="muted">暂无这一类主题。打开一个主题，可以改它的分类。</p>'}
        <div class="page-status">${many.length > shown ? button(`继续显示，还有 ${many.length - shown} 个`, "lookback-all", "", "link") : ""}${single ? `<span>另有 ${single} 个主题只有 1 篇，可以搜索</span>` : ""}</div>`,
        `<div class="pills" role="group" aria-label="分类">${kinds.map(name => `<button type="button" data-action="lookback-kind" data-value="${name}" aria-pressed="${kind === name}">${name}</button>`).join("")}</div>`);
  }

  function topicPage() {
    const known = topics?.topics.find(topic => topic.name === chosen.topic), count = known?.count ?? (beside?.name === chosen.topic ? beside.count : undefined);
    return `<div class="page-status"><span>${count === undefined ? "" : `${count} 篇`}</span><div class="actions">
      ${known ? `<label class="link-choice"><span class="unseen">分类</span><select id="lookback-topic-kind" ${merging ? "disabled" : ""}>${kinds.map(name => option(name, name).replace("<option", known.kind === name ? "<option selected" : "<option")).join("")}</select></label>` : ""}
      ${button("查看划线", "lookback-marks", chosen.topic, "link")}${host.canAsk() ? button("就这个主题提问", "lookback-about", chosen.topic, "link") : ""}</div></div>
      ${listed(host.row, "这个主题下暂无文章。")}`;
  }

  const marksPage = () => `<div class="page-status"><span>${list?.key === keyOf() && Number.isInteger(list.marks) ? `${list.marks} 处划线` : ""}</span>
    <div class="actions">${button("查看文章", "lookback-topic", chosen.marks, "link")}</div></div>${listed(noted, "这个主题下暂无划线。")}`;

  function side() {
    const common = section("划线最多的主题", (overview?.common ?? []).map(({ name, count }) => line(name, `${count} 处`, "lookback-marks")).join(""));
    if (chosen.topic) return beside?.name === chosen.topic ? section("相关主题", beside.beside.map(topic => topicLine(topic)).join("")) : "";
    if (named() || chosen.tab !== "topics") return (!named() && !chosen.tab ? host.agenda() : "") + common;
    return !topics ? "" : section("相近主题", topics.alike.slice(0, 12).map(({ one, other }, index) => `<div class="alike"><p>${esc(one)}<small>${esc(other)}</small></p>
      <div>${button("合并", "lookback-merge", index, "link", merging)}${button("不是同一个", "lookback-apart", index, "link", merging)}</div></div>`).join(""));
  }

  function render() {
    const bar = named() ? `<p>${button(chosen.topic ? "‹ 主题" : "‹ 复盘", "lookback-tab", chosen.topic ? "topics" : "", "link")}</p>` :
      `<div class="shelf-tabs" role="group" aria-label="复盘">${Object.entries(tabs).map(([value, name]) =>
        `<button type="button" data-action="lookback-tab" data-value="${value}" aria-pressed="${chosen.tab === value}">${name}</button>`).join("")}</div>`;
    const page = chosen.topic ? topicPage() : chosen.marks ? marksPage() : chosen.tab === "notes" ? notesPage() : chosen.tab === "reports" ? reportsPage() : chosen.tab === "topics" ? topicsPage() : overviewPage();
    return { main: `<div class="shelf-page lookback">${bar}${page}</div>`, side: side() };
  }

  // Draws the page without interrupting what is being typed or taking the focus away.
  const fields = ["lookback-question", "lookback-words", "report-topic"];
  function draw() {
    if (composing) { waiting = true; return; }
    const held = document.activeElement, field = fields.includes(held?.id) ? held : null;
    const { selectionStart, selectionEnd } = field ?? {};
    const parent = !field && ["main-list", "page-side"].find(id => held && $(id).contains(held));
    const wanted = parent && { id: held.id, ...held.dataset };
    const { main, side: column } = render();
    $("main-list").innerHTML = main;
    host.fillColumn(column);
    if ($("lookback-question")) $("lookback-question").value = question;
    if (field && $(field.id)) {
      $(field.id).focus({ preventScroll: true });
      $(field.id).setSelectionRange?.(selectionStart, selectionEnd);
    }
    if (parent) (wanted.id ? $(wanted.id) : [...$(parent).querySelectorAll("button")].find(el => el.dataset.action === wanted.action && el.dataset.value === wanted.value && !el.disabled))?.focus({ preventScroll: true });
  }
  const redraw = () => host.rerender();

  // ---- What the person does

  async function preference(change) {
    const active = ticket;
    merging = true;
    redraw();
    try {
      for (let again = false; ; again = true) {
        const { version, fields: saved } = await post("personal_get", { target: { kind: "preferences" } });
        if (active !== ticket) return;
        const old = saved?.topics ?? {};
        try {
          await post("personal_patch", { target: { kind: "preferences" }, baseVersion: version, set: { topics: change({ kinds: {}, apart: [], ...old }) }, remove: [], request: crypto.randomUUID() });
          break;
        } catch (error) {
          // Another device may have written in between.
          if (active !== ticket || error.status !== 409 || again) throw error;
        }
      }
      if (active === ticket) await loadTopics();
    } catch (error) {
      if (active !== ticket) return;
      if (error.status === 401) return host.lost();
      notify(host.errorText(error), true);
    } finally {
      if (active === ticket) { merging = false; redraw(); }
    }
  }

  async function change(operation, request, done) {
    if (merging) return;
    const active = ticket;
    merging = true;
    redraw();
    try {
      const reply = await post(operation, request);
      if (active !== ticket) return;
      done(reply);
      await loadTopics();
    } catch (error) {
      if (active !== ticket) return;
      if (error.status === 401) return host.lost();
      notify(host.errorText(error), true);
    } finally {
      if (active === ticket) { merging = false; redraw(); }
    }
  }

  function open(choice) {
    host.show(() => { chosen = { ...blank(), ...choice }; list = null; shown = step; words = ""; });
    load();
    redraw();
    $("workspace-title").focus();
  }

  function act(action, value, control) {
    if (!action.startsWith("lookback-") || !available()) return false;
    switch (action) {
      case "lookback-tab": if (Object.hasOwn(tabs, value ?? "")) open({ tab: value ?? "" }); break;
      case "lookback-topic": open({ topic: value }); break;
      case "lookback-report": generate(value); break;
      case "lookback-marks": open({ marks: value }); break;
      case "lookback-reload": load(); redraw(); break;
      case "lookback-more": loadList(true); break;
      case "lookback-next": quote++; redraw(); break;
      case "lookback-remarked": remarked = value === "true"; loadList(); redraw(); break;
      case "lookback-kind": if (kinds.includes(value)) { kind = value; shown = step; redraw(); } break;
      case "lookback-all": {
        const first = shown;
        shown += 2 * step;
        redraw();
        [...$("main-list").querySelectorAll(".look-block:last-of-type .side-line")][first]?.focus();
        break;
      }
      case "lookback-quote": {
        const [type, id, part, paragraph] = JSON.parse(value);
        host.read(type, id, { opener: control, section: part, paragraph });
        break;
      }
      case "lookback-about": host.ask("", "", value); break;
      case "lookback-merge": {
        const pair = topics?.alike[Number(value)];
        if (pair) change("topic_merge", { gone: pair.other, into: pair.one }, ({ items }) => {
          merged = { gone: pair.other, into: pair.one, items };
          notify(`已合并到「${pair.one}」，可以在「主题」顶部撤销。`);
        });
        break;
      }
      case "lookback-undo":
        if (merged) change("topic_restore", merged, ({ restored }) => {
          notify(restored < merged.items.length ? `已撤销 ${restored} 篇。其余 ${merged.items.length - restored} 篇的标签后来改过，没有动。` : "已撤销合并。");
          merged = null;
        });
        break;
      case "lookback-apart": {
        const pair = topics?.alike[Number(value)];
        if (pair && !merging) preference(old => ({ ...old, apart: [...new Set([...old.apart, [pair.one, pair.other].sort(byCode).join("\n")])] }));
        break;
      }
    }
    return true;
  }
  // The order of the service, which compares whole characters.
  const byCode = (a, b) => {
    const [one, other] = [[...a], [...b]];
    for (let i = 0; i < Math.min(one.length, other.length); i++) if (one[i] !== other[i]) return one[i].codePointAt(0) - other[i].codePointAt(0);
    return one.length - other.length;
  };

  document.addEventListener("input", ({ target }) => {
    if (target.id === "lookback-question") question = target.value;
    if (target.id === "lookback-words") { words = target.value; if (!composing) redraw(); }
  });
  document.addEventListener("compositionstart", ({ target }) => { composing = fields.includes(target.id); });
  document.addEventListener("compositionend", ({ target }) => {
    if (!composing) return;
    composing = false;
    // The final input event of the composition is delivered first.
    if (waiting || target.id === "lookback-words") setTimeout(() => { waiting = false; redraw(); }, 0);
  });
  document.addEventListener("change", ({ target }) => {
    if (target.id === "lookback-scope" && Object.hasOwn(scopes, target.value)) scope = target.value;
    if (target.id === "lookback-topic-kind" && kinds.includes(target.value) && !merging) {
      const name = chosen.topic, value = target.value;
      preference(old => ({ ...old, kinds: { ...old.kinds, [name]: value } }));
    }
  });
  $("main-list").addEventListener("submit", event => {
    if (event.target.id !== "lookback-ask") return;
    event.preventDefault();
    const text = question.trim();
    if (!text) return $("lookback-question").focus();
    if (host.ask(text, scope, "")) question = "";
  });
  // Enter sends it on, as in every other field for one question. A line can still be broken with Shift.
  $("main-list").addEventListener("keydown", event => {
    if (event.target.id !== "lookback-question" || event.key !== "Enter" || event.shiftKey || event.isComposing || composing) return;
    event.preventDefault();
    $("lookback-ask").requestSubmit();
  });

  const choice = () => Object.fromEntries(Object.entries(chosen).filter(([, value]) => value));
  function choose(kept) {
    const text = value => typeof value === "string" ? value.slice(0, 64) : "";
    chosen = { tab: Object.hasOwn(tabs, kept?.tab ?? "") ? kept?.tab ?? "" : "", topic: text(kept?.topic), marks: text(kept?.marks) };
    list = null;
  }

  return {
    available, draw, load, act, choice, choose, scopes,
    title: () => named() || "复盘", tab: () => named() ? "" : chosen.tab, written: () => Boolean(question.trim()),
    find: (type, id) => [...(list?.items ?? []), ...(reports ?? [])].filter(item => item.kind === type && item.id === id),
    // Everything whose words stand here, so that a withdrawn text disappears.
    documents: () => [...(list?.items ?? []), ...(reports ?? []), ...(overview?.quotes ?? [])].filter(item => item.kind === "doc" && host.readable(item)).map(item => item.id),
    clear: () => { chosen = blank(); list = null; words = ""; remarked = false; shown = step; merged = null; },
    reset: () => { ticket++; chosen = blank(); overview = topics = beside = list = reports = merged = null; trouble = {}; subject = question = scope = words = ""; remarked = merging = composing = waiting = false; kind = kinds[0]; quote = 0; shown = step; }
  };
};
