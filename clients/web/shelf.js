// 今天, 书架 and the collections beside them: categories, sources, lists, today's brief, and one-click stars.
// A service without the library capability ignores these questions, so nothing of this is shown for it.
globalThis.createShelf = host => {
  const { $, esc, button, option, post, notify } = host;
  const categories = ["随手记", "剪藏", "论文", "会议", "播客", "信息", "简报", "报告"];
  const lists = { starred: "星标", later: "稍后再读", notes: "读书笔记", recent: "最近阅读" };
  const sorts = { "": "最近更新", title: "名称", unread: "未读在前" };
  // What the person wrote is no news.
  const written = ["报告", "随手记"];
  const flags = { starred: ["星标", "加星标", "取消星标"], later: ["稍后再读", "稍后再读", "移出稍后再读"] };
  const pinnedSources = 6, mostPins = 50, weekRows = 30, firstSeries = 12;
  const units = { "播客": ["节目", "档", "期"], "会议": ["会议", "场", "篇"] };
  // As on the covers of the Mac.
  const covers = 10;
  const blank = () => ({ category: "", source: "", owned: "", list: "", sort: "", part: "" });
  // Neither the order nor the side of a source that is open makes the list shorter than its page.
  const passive = ["sort", "part"];

  // `root` is the part of the choice that opened the page: the category, a source or what others shared.
  let chosen = blank(), root = "category";
  let facets = null, brief = null, briefError = "", ticket = 0, allSeries = false;
  // What the service names besides the list: { picks, recent, resume }. `passed` are the picks that made room for others.
  // `failed` means that the service did not name them, so that the page does without.
  let home = null, passed = [], choosing = false, filtering = false;
  // The sources that this member keeps in the side bar, on every device. `marking` is the day being marked as read.
  let pins = [], pinning = false, marking = null, writing = false;
  const saving = new Set();
  // What the member said about short videos and columns, the sides of the source that is open, the lines that are
  // unfolded, and the last change, which can be taken back.
  let said = {}, sides = null, unfolded = new Set(), undo = null;
  // The sources that the member's materials came from, for the page that browses them.
  let origins = null, originsError = "", askedOrigins = 0, originCategory = "";
  const shownPaused = 5;

  const can = feature => {
    const library = host.capabilities()?.library;
    return library?.version === 1 && library[feature] === true;
  };
  const icon = name => `<svg class="icon" aria-hidden="true"><use href="#i-${name}"></use></svg>`;
  const midnight = () => new Date().setHours(0, 0, 0, 0) / 1000;
  const yesterday = () => { const day = new Date(); day.setHours(0, 0, 0, 0); return day.setDate(day.getDate() - 1) / 1000; };
  const dateOf = (day, more = {}) => day.toLocaleDateString("zh-CN", { ...(day.getFullYear() === new Date().getFullYear() ? {} : { year: "numeric" }), month: "long", day: "numeric", ...more })
    .replace(/(\d+)月(\d+)日/, "$1 月 $2 日");
  const narrowed = () => Object.entries(chosen).some(([name, value]) => !passive.includes(name) && value);
  // The part of the choice that makes it a page of its own. The rest narrows this page.
  const base = () => Object.hasOwn(lists, chosen.list) ? { list: chosen.list } : root === "source" && chosen.source ? { source: chosen.source } :
    root === "owned" && chosen.owned === "others" ? { owned: "others" } : chosen.category ? { category: chosen.category } : {};
  const rootOf = ({ category, source, owned }) => category ? "category" : source ? "source" : owned === "others" ? "owned" : "category";
  const filtered = () => Object.entries(chosen).filter(([name, value]) => !passive.includes(name) && value).length > Object.keys(base()).length;
  const hasTabs = () => { const [name = "category"] = Object.keys(base()); return name === "category"; };
  const keyOf = item => JSON.stringify([item.kind, item.id]);

  function when(time) {
    if (!(time > 0)) return "";
    const day = new Date(time * 1000);
    const clock = day.toLocaleTimeString("zh-CN", { hour: "2-digit", minute: "2-digit" });
    return `${time >= midnight() ? "今天" : time >= yesterday() ? "昨天" : dateOf(day)}${day.getFullYear() === new Date().getFullYear() ? ` ${clock}` : ""}`;
  }

  // Redrawing replaces the control that has the focus. It is given back to the new one, and never taken from elsewhere.
  const lost = () => !document.activeElement || document.activeElement === document.body || !document.activeElement.isConnected;
  const same = ({ action, value, shelfFilter }) => el =>
    el.dataset.action === action && el.dataset.value === value && el.dataset.shelfFilter === shelfFilter;
  function focusAgain(place, wanted) {
    if (lost()) [...$(place).querySelectorAll("button, select")].find(same(wanted))?.focus();
  }
  function redraw() {
    const held = document.activeElement;
    const place = ["main-list", "page-side", "collections"].find(id => held && $(id).contains(held));
    const wanted = place && { ...held.dataset };
    host.rerender();
    if (place) focusAgain(place, wanted);
  }

  // ---- What the service is asked

  // Only what was chosen is sent, so the request stays the one that older services know.
  const filters = (query = "") => {
    if (!can("filters")) return {};
    const asked = Object.fromEntries(Object.entries(chosen).filter(([name, value]) => value && name !== "part"));
    if (!can("folding")) return asked;
    // A search and the collected lists show everything that matches, one by one.
    return { ...asked, folded: true, ...(chosen.source && !chosen.list && !query && chosen.part ? { part: chosen.part } : {}) };
  };
  const folded = () => can("folding") ? { folded: true } : {};

  // Only the latest answer counts, whatever order they arrive in.
  let asked = 0, askedBrief = 0, askedPins = 0, askedHome = 0;
  async function loadFacets() {
    if (!can("filters")) return;
    loadSides();
    const active = ticket, turn = ++asked;
    try {
      const reply = await post("shelf_facets", folded());
      if (active !== ticket || turn !== asked || !Array.isArray(reply?.categories) || !Array.isArray(reply.sources)) return;
      facets = reply;
      redraw();
    } catch (error) {
      if (active === ticket && error.status === 401) host.lost();
      // Without the counts every category and list can still be opened.
    }
  }

  const namesIn = fields => Array.isArray(fields?.pins) ? fields.pins.filter(name => typeof name === "string" && name) : [];
  async function loadPins() {
    if (!can("pins")) return;
    const active = ticket, turn = ++askedPins;
    try {
      const { fields } = await post("personal_get", { target: { kind: "preferences" } });
      if (active !== ticket || turn !== askedPins) return;
      pins = namesIn(fields);
      said = fields?.folding ?? {};
      redraw();
    } catch (error) {
      if (active === ticket && error.status === 401) host.lost();
    }
  }

  async function pin(name) {
    if (!can("pins") || !name || pinning) return;
    const active = ticket, add = !pins.includes(name);
    pinning = true;
    askedPins++;
    try {
      for (let again = false; ; again = true) {
        // Another device may have changed the names, so only this one is added or taken out.
        const { version, fields } = await post("personal_get", { target: { kind: "preferences" } });
        if (active !== ticket) return;
        const next = namesIn(fields).filter(other => other !== name);
        if (add) next.push(name);
        if (next.length > mostPins) return notify(`最多固定 ${mostPins} 个来源，请先取消几个。`, true);
        try {
          await post("personal_patch", { target: { kind: "preferences" }, baseVersion: version, set: { pins: next }, remove: [], request: crypto.randomUUID() });
          if (active !== ticket) return;
          pins = next;
          askedPins++;
          notify(add ? `已固定「${name}」。` : `已取消固定「${name}」。`);
          break;
        } catch (error) {
          if (active !== ticket || error.status !== 409 || again) throw error;
        }
      }
    } catch (error) {
      if (active !== ticket) return;
      if (error.status === 401) return host.lost();
      notify(host.errorText(error), true);
    } finally {
      if (active === ticket) {
        pinning = false;
        redraw();
      }
    }
  }

  async function loadHome() {
    if (!can("home")) return;
    const active = ticket, turn = ++askedHome;
    try {
      let reply = await post("home", { passed, ...folded() });
      if (passed.length && reply?.picks?.length === 0) {
        // Nothing is left to change to, so it begins anew.
        passed = [];
        reply = await post("home", { passed, ...folded() });
      }
      if (active !== ticket || turn !== askedHome) return;
      if (!Array.isArray(reply?.picks) || !Array.isArray(reply.recent)) throw new Error("invalid reply");
      home = reply;
    } catch (error) {
      if (active !== ticket || turn !== askedHome) return;
      if (error.status === 401) return host.lost();
      // The list below reads well without it.
      home ??= { picks: [], recent: [], resume: null, failed: true };
    }
    choosing = false;
    redraw();
  }
  function others() {
    if (!home || choosing) return;
    choosing = true;
    passed = [...passed, ...home.picks.map(({ kind, id }) => ({ kind, id }))].slice(-1000);
    redraw();
    loadHome();
  }

  async function loadBrief() {
    if (!can("brief")) return;
    const active = ticket, turn = ++askedBrief;
    try {
      const reply = await post("brief", { today: midnight() });
      if (active !== ticket || turn !== askedBrief || !Array.isArray(reply?.items)) return;
      brief = reply;
      briefError = "";
    } catch (error) {
      if (active !== ticket || turn !== askedBrief) return;
      if (error.status === 401) return host.lost();
      briefError = host.errorText(error);
    }
    redraw();
  }

  async function loadSources() {
    if (!can("sources")) return;
    const active = ticket, turn = ++askedOrigins;
    try {
      const reply = await post("sources", {});
      if (active !== ticket || turn !== askedOrigins || !Array.isArray(reply?.items)) return;
      origins = reply.items;
      originsError = "";
    } catch (error) {
      if (active !== ticket || turn !== askedOrigins) return;
      if (error.status === 401) return host.lost();
      originsError = host.errorText(error);
    }
    redraw();
  }

  // ---- 浏览来源

  function sourcesPage() {
    const add = host.canCollect() ? `<div class="actions">${button("添加订阅", "add")}</div>` : "";
    const paused = host.paused();
    const stopped = paused.length ? `<section><div class="side-head"><h2>未定期更新</h2></div>${paused.slice(0, shownPaused).map(source =>
      `<div class="side-item"><span>${esc(source.name)}</span> <button type="button" class="link" data-action="shelf-resume" data-value="${esc(source.id)}" aria-label="每天更新 ${esc(source.name)}">每天更新</button></div>`).join("")}
      ${paused.length > shownPaused ? `<p>${button(`全部 ${paused.length} 个`, "view", "sources", "link")}</p>` : ""}</section>` : "";
    host.fillColumn(sideList("最近打开", (home?.recent ?? []).filter(host.readable)) + stopped);
    if (!origins) return originsError ? `<div class="empty"><p role="status">${esc(originsError)}</p><div class="actions">${button("重试", "shelf-sources")}</div></div>` :
      '<p class="empty muted" role="status">正在读取来源…</p>';
    const kinds = categories.filter(name => origins.some(entry => entry.category === name));
    if (!kinds.includes(originCategory)) originCategory = "";
    const tab = name => `<button type="button" data-action="shelf-origin" data-value="${esc(name)}" aria-pressed="${originCategory === name}">${esc(name || "全部")}</button>`;
    const rows = origins.filter(entry => !originCategory || entry.category === originCategory);
    const off = new Set(paused.map(source => source.name));
    const rules = can("folding") ? `<p>${button("导入 1.0 的合订规则", "shelf-rules", "", "link")}</p>` : "";
    return `<div class="shelf-page">${undoLine()}${kinds.length > 1 ? `<div class="shelf-tabs" role="group" aria-label="分类">${["", ...kinds].map(tab).join("")}</div>` : ""}
      <div class="page-status"><span>${rows.length} 个来源</span>${add}</div>
      <section class="reading-list" aria-labelledby="workspace-title">${rows.map(entry => `<div class="row shelf-row"><div class="title">
        <h3>${button(entry.name, "shelf-source", entry.name, "open")}</h3>
        <p class="excerpt">最新：${opener(entry.latest, entry.latest.title || "未命名")}</p>
        <small>${[entry.category || "未分类", `${entry.count} 篇`, entry.unread ? `${entry.unread} 篇未读` : "", off.has(entry.name) ? "仅手动更新" : ""].filter(Boolean).map(esc).join("，")}</small></div></div>`).join("") ||
        '<p class="empty muted">还没有订阅带来的资料。</p>'}</section>${rules}</div>`;
  }

  // ---- One line per material

  const openAction = kind => kind === "doc" ? "document" : "episode-reader";
  const opener = (item, name) => `<button type="button" class="open" data-action="${openAction(item.kind)}" data-value="${esc(item.id)}">${esc(name)}</button>`;
  const kindOf = item => item.category || (item.kind === "doc" ? "文章" : "播客");
  // The list holds its own copy of a material that is also recommended.
  const copies = (kind, id) => [host.find(kind, id), ...host.others(kind, id), ...(home?.picks ?? []), home?.resume].filter(item => item?.kind === kind && item.id === id);

  function flagButton(item, flag) {
    const on = item[flag] === true, [, add, remove] = flags[flag];
    return `<button type="button" class="flag" data-action="shelf-flag" data-value="${esc(JSON.stringify([item.kind, item.id, flag]))}"
      aria-pressed="${on}" aria-label="${on ? remove : add}：${esc(item.title)}" title="${on ? remove : add}" ${saving.has(keyOf(item)) ? "disabled" : ""}>${icon(flag)}</button>`;
  }

  function row(item) {
    const sharing = host.sharing(item);
    const facts = [kindOf(item), item.source, when(item.updated), item.notes > 0 ? `${item.notes} 条笔记` : "", sharing].filter(Boolean);
    return `<div class="row shelf-row${item.read ? " read" : ""}">
      <div class="title"><h3>${opener(item, item.title || "未命名")}</h3>
        ${item.summary ? `<p class="excerpt">${esc(item.summary)}</p>` : ""}
        <small>${item.fold && !chosen.part ? `<span class="fold-tag">${esc(foldName(item.fold))}</span>` : ""}${facts.map(esc).join("，")}${item.read ? '<span class="unseen">，读过</span>' : ""}${moveButton(item)}</small></div>
      ${can("lists") && host.marks() ? `<div class="flags">${flagButton(item, "starred")}${flagButton(item, "later")}</div>` : ""}</div>`;
  }

  // ---- The parts of the page

  function tabs() {
    return `<div class="shelf-tabs" role="group" aria-label="分类">${["", ...shownCategories()].map(name => {
      const unread = name ? entryOf(name)?.unread : facets?.lists?.unread;
      return `<button type="button" data-action="shelf-category" data-value="${name}" aria-pressed="${chosen.category === name}">${nameOf(name)}${
        unread ? `<small>${unread}<span class="unseen"> 篇未读</span></small>` : ""}</button>`;
    }).join("")}</div>`;
  }
  const entryOf = name => facets?.categories.find(entry => entry.name === (name === "none" ? "" : name));
  const nameOf = name => name === "none" ? "未分类" : name || "全部";
  // The other categories stand there even when they are empty, so that nothing moves.
  const shownCategories = () => [...categories.filter(name => name !== "简报" || entryOf(name) || chosen.category === name),
    ...(entryOf("none") || chosen.category === "none" ? ["none"] : [])];

  function choices() {
    const sources = facets?.sources ?? [];
    const names = [...new Set([chosen.source, ...sources.map(source => source.name)])].filter(Boolean);
    const picked = (name, value, label) => option(value, label).replace("<option", chosen[name] === value ? "<option selected" : "<option");
    const shared = facets && facets.total > facets.mine;
    return `<div class="shelf-choices" id="shelf-choices" ${filtering || filtered() ? "" : "hidden"}>
      ${hasTabs() ? "" : `<label>分类 <select data-shelf-filter="category">${["", ...shownCategories()].map(name => picked("category", name, nameOf(name))).join("")}</select></label>`}
      ${names.length ? `<label>来源 <select data-shelf-filter="source">${picked("source", "", "全部来源")}${names.map(name => picked("source", name, name)).join("")}</select></label>` : ""}
      ${shared || chosen.owned ? `<label>归属 <select data-shelf-filter="owned">${[["", "全部"], ["mine", "我的"], ["others", "别人共享的"]].map(([value, name]) => picked("owned", value, name)).join("")}</select></label>` : ""}
      ${can("lists") && ["", "unread"].includes(chosen.list) ? `<button type="button" data-action="shelf-unread" aria-pressed="${chosen.list === "unread"}">只看未读</button>` : ""}
      ${filtered() ? button("清除筛选", "shelf-clear") : ""}</div>`;
  }

  // How many there are, as far as that is known without reading every page.
  function amount(page) {
    if (!page || page.loading || page.error) return "";
    const only = page.query || filtered() ? null : base();
    const total = !only || !facets ? null : only.list ? facets.lists?.[only.list] : only.category ? entryOf(only.category)?.count ?? 0 :
      only.source ? facets.sources.find(entry => entry.name === only.source)?.count : only.owned ? facets.total - facets.mine : facets.total;
    const count = total ?? (page.next || page.cursors.length > 1 ? null : page.items.length);
    const unread = !only ? 0 : only.category ? entryOf(only.category)?.unread : Object.keys(only).length ? 0 : facets?.lists?.unread;
    return [page.query && `「${page.query}」`, count === null ? "" : `${count} 篇`, unread ? `${unread} 篇未读` : ""].filter(Boolean).join("，");
  }

  function status(page) {
    const sortable = can("home") && chosen.list !== "recent";
    return `<div class="page-status"><span>${esc(amount(page))}</span><div class="actions">
      <button type="button" class="link" data-action="shelf-filter" aria-controls="shelf-choices" aria-expanded="${filtering || filtered()}">筛选</button>
      ${sortable ? `<label class="link-choice"><span class="unseen">排序</span><select data-shelf-filter="sort">${Object.entries(sorts).map(([value, name]) =>
        option(value, name).replace("<option", chosen.sort === value ? "<option selected" : "<option")).join("")}</select></label>` : ""}</div></div>`;
  }

  // The brief has a page of its own.
  function briefPage() {
    if (!brief) {
      host.fillColumn("");
      return briefError ? `<div class="empty"><p role="status">${esc(briefError)}</p><div class="actions">${button("重试", "shelf-brief")}</div></div>` :
        '<p class="empty muted" role="status">正在读取资料…</p>';
    }
    const { total, unread, edition } = brief;
    // An article may have been opened or withdrawn since the brief was made.
    const items = brief.items.filter(host.readable);
    const issued = edition && host.readable(edition);
    const shown = issued ? [edition] : items;
    host.fillColumn(sideList("本期内容", shown));
    const waiting = host.waiting();
    const more = waiting ? `<p>${button(`${waiting} 条新内容等你挑选`, "attention", "", "link")}</p>` : "";
    const back = `<div class="actions">${button("读完，返回今天", "view", "today")}</div>`;
    if (issued) return `<div class="shelf-page"><section class="brief" aria-label="今日简报">
      <p class="brief-line"><strong>${esc(edition.source || "简报")}</strong><span>${edition.read ? "读过" : when(edition.updated)}</span></p>
      <h2>${opener(edition, edition.title)}</h2><p class="excerpt">${esc(edition.summary)}</p>${more}</section>${back}</div>`;
    return `<div class="shelf-page"><section class="brief" aria-label="今日简报">
      <p class="brief-line"><strong>${total ? `今天更新了 ${total} 篇` : "今天暂无更新"}</strong>
        <span>${total ? unread ? `${unread} 篇没读` : "都读过了" : ""}</span></p>
      ${items.map(item => `<article class="brief-item"><small>${esc(item.source || item.category || "文章")}</small>${opener(item, item.title)}
        ${item.points?.length ? `<p class="muted">原文要点</p><ul>${item.points.map(point => `<li>${esc(point)}</li>`).join("")}</ul>` :
          item.summary ? `<p class="excerpt">${esc(item.summary)}</p>` : ""}</article>`).join("")}
      ${more || (!total && host.canCheck() ? `<p>${button("检查更新", "check", "", "link")}</p>` : "")}</section>${back}</div>`;
  }

  // ---- 今天

  const recommended = () => (home?.picks ?? []).filter(item => host.readable(item) && !item.read);
  const resumed = () => home?.resume && host.readable(home.resume) && !home.resume.read ? home.resume : null;

  function todayStatus() {
    const waiting = host.waiting(), known = facets?.lists ? facets.categories.every(entry => Number.isInteger(entry.unread)) : false;
    // Reports are the person's own.
    const unread = known ? facets.categories.reduce((sum, entry) => sum + (entry.name === "报告" ? 0 : entry.unread), 0) : facets?.lists?.unread;
    return `<div class="page-status"><span>${esc(dateOf(new Date()))}${unread === undefined ? "" : unread ? `，${unread} 篇未读` : facets.total ? "，全部已读" : "，暂无资料"}</span>
      <div class="actions">${waiting ? button(`${waiting} 条待挑选`, "attention", "", "link") : ""}${can("brief") ? button("今日简报", "view", "brief", "link") : ""}</div></div>`;
  }

  const resumeCard = item => `<section class="resume" aria-label="继续阅读"><h2>继续阅读</h2><h3>${opener(item, item.title || "未命名")}</h3>
    <progress max="1" value="${Number(item.progress) || 0}" aria-label="阅读进度"></progress></section>`;
  const more = () => home.picks.length ? `<button type="button" class="link" data-action="shelf-others">换一批</button>` : "";
  const small = item => `<div class="side-item"${item.reason ? ` title="${esc(item.reason)}"` : ""}>${opener(item, item.title || "未命名")}
    <small>${[kindOf(item), item.source].filter(Boolean).map(esc).join("，")}</small></div>`;
  const sideList = (name, items, tool = "") => items.length ? `<section><div class="side-head"><h2>${name}</h2>${tool}</div>${items.map(small).join("")}</section>` : "";

  const categoryList = () => facets && host.canOpen("shelf") ? `<section><div class="side-head"><h2>分类</h2></div>${shownCategories().map(name =>
    `<button type="button" class="side-line" data-action="shelf-go" data-value="${name}"><span>${nameOf(name)}</span><small>${entryOf(name)?.unread ? `${entryOf(name).unread} 篇未读` : ""}</small></button>`).join("")}</section>` : "";

  // Three ways to begin when nothing is there yet.
  const beginnings = () => {
    const ways = [host.canCollect() && ["添加订阅", "add", "", "feed"], host.canCollect() && ["粘贴链接", "clip", "link", "later"], host.canNote() && ["新建随手记", "clip", "note", "notes"]].filter(Boolean);
    return ways.length ? `<section class="beginnings" aria-label="开始"><h2>开始</h2>${ways.map(([name, action, value, sign]) =>
      `<button type="button" class="side-line" data-action="${action}" data-value="${value}">${icon(sign)}<span>${name}</span></button>`).join("")}</section>` : "";
  };

  // `mark` offers to mark a day as read.

  const pinButton = name => can("pins") ?
    `<button type="button" class="link" data-action="shelf-pin" data-value="${esc(name)}" aria-pressed="${pins.includes(name)}">${pins.includes(name) ? "取消固定" : "固定到侧栏"}</button>` : "";

  // News comes in every day, so it is listed by day, and a day can be marked as read at once.
  function days(items, line, mark = true) {
    const groups = new Map();
    for (const item of items) {
      const day = new Date(item.updated * 1000).setHours(0, 0, 0, 0) / 1000;
      if (!groups.has(day)) groups.set(day, []);
      groups.get(day).push(item);
    }
    return [...groups].map(([day, entries]) => {
      const unread = entries.filter(item => !item.read).length, date = new Date(day * 1000);
      const near = day === midnight() ? mark ? "今天" : "最新" : day === yesterday() ? "昨天" : "";
      const label = day > 0 ? dateOf(date) : "更早";
      const busy = marking?.day === day;
      return `<section class="shelf-day" aria-label="${esc(label)}"><div class="day-head"><h2>${near && mark ? `${near} <small class="muted">${esc(label)}</small>` : near || esc(label)}</h2>
        ${!mark ? "" : busy ? `<span class="muted" role="status">正在标记…</span>` :
          can("markRead") && host.marks() && unread ? `<button type="button" class="link" data-action="shelf-read" data-value="${day}" ${marking ? "disabled" : ""}>标为已读 · ${unread}</button>` : ""}</div>
        ${gather(entries, line, String(day))}</section>`;
    }).join("");
  }

  // ---- 合订：short videos and recurring columns, one line each at the end of their day

  const foldName = fold => fold.kind === "short" ? "短视频" : fold.name;
  const foldKey = fold => fold.kind === "short" ? "short" : JSON.stringify([fold.source, fold.title]);
  let gathering = false;

  function gather(items, line, place) {
    const loose = gathering ? items.filter(item => !item.fold) : items;
    return loose.map(line).join("") + (gathering ? tray(items.filter(item => item.fold), place) : "");
  }

  function tray(items, place) {
    if (!items.length) return "";
    const groups = new Map();
    for (const item of items) {
      const key = foldKey(item.fold);
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(item);
    }
    // Short videos stand first, then the columns in the order of their newest text.
    const ordered = [...groups].sort(([a], [b]) => (b === "short") - (a === "short"));
    return `<div class="tray">${ordered.map(([key, members]) => {
      const fold = members[0].fold, id = JSON.stringify([place, key]), open = unfolded.has(id), short = fold.kind === "short";
      const fresh = members.filter(item => !item.read).length;
      return `<button type="button" class="tray-line" data-action="shelf-tray" data-value="${esc(id)}" aria-expanded="${open}">
        ${icon(short ? "short" : "column")}<strong>${esc(foldName(fold))}</strong><span class="tray-peek">${esc(members.slice(0, 3).map(item => item.title).join(" · "))}</span>
        ${fresh ? `<small class="fresh">${fresh} 新</small>` : ""}<small>${members.length} ${short ? "条" : "篇"}</small></button>
        ${open ? `<div class="tray-open">${members.map(item => `<div class="tray-item${item.read ? " read" : ""}">${opener(item, item.title || "未命名")}
          <small>${esc([item.source, when(item.updated)].filter(Boolean).join(" · "))}</small></div>`).join("")}
          <div class="tray-foot">${fresh && can("markRead") && host.marks() ? `<button type="button" class="link" data-action="shelf-tray-read" data-value="${esc(JSON.stringify(members.map(item => [item.kind, item.id])))}">全部标为已读</button>` : ""}
            ${short ? button("今后和单集一起显示", "shelf-together", JSON.stringify([...new Set(members.map(item => item.source).filter(Boolean))]), "link") : button("不再合订", "shelf-off", JSON.stringify([fold.source, fold.title, fold.name]), "link")}</div></div>` : ""}`;
    }).join("")}</div>`;
  }

  // On the page of one source a single material can be moved between the episodes and the short videos.
  function moveButton(item) {
    if (!can("folding") || !chosen.source || chosen.list || item.category !== "播客") return "";
    const short = item.fold?.kind === "short";
    return ` <button type="button" class="link move" data-action="shelf-move" data-value="${esc(JSON.stringify([item.kind, item.id, short ? "plain" : "short"]))}">${short ? "移回单集" : "归入短视频"}</button>`;
  }

  async function loadSides() {
    const source = chosen.source;
    if (!can("folding") || !source) return;
    const active = ticket;
    try {
      const reply = await post("folds", { source });
      if (active !== ticket || chosen.source !== source || !Array.isArray(reply?.columns)) return;
      sides = { ...reply, source };
      redraw();
    } catch (error) {
      if (active === ticket && error.status === 401) host.lost();
    }
  }

  // The sides of one source: what is not gathered, its short videos and its columns.
  function sideTabs(page) {
    if (!can("folding") || !chosen.source || chosen.list || page?.query || sides?.source !== chosen.source) return "";
    const show = facets?.series?.some(entry => entry.category === "播客" && entry.name === chosen.source);
    const column = sides.columns.find(entry => chosen.part === `column:${entry.title}`);
    const tab = (part, name, count) => `<button type="button" data-action="shelf-part" data-value="${esc(part)}" aria-pressed="${chosen.part === part}">${esc(name)}<small>${count}</small></button>`;
    const parted = sides.short || sides.columns.length || chosen.part !== "main";
    const apart = said.together?.includes(chosen.source);
    return `<div class="fold-sides">${parted ? `<div class="shelf-tabs" role="group" aria-label="这个来源">${tab("main", show ? "单集" : "文章", sides.main)}
        ${sides.short ? tab("short", "短视频", sides.short) : ""}${sides.columns.map(entry => tab(`column:${entry.title}`, entry.name, entry.count)).join("")}</div>` : ""}
      <div class="fold-tools">${column ? `<span class="muted">标题含「${esc(column.title)}」</span>${button("不再合订", "shelf-off", JSON.stringify([column.source, column.title, column.name]), "link")}` : ""}
        ${chosen.part === "short" ? button("短视频和单集一起显示", "shelf-together", JSON.stringify([chosen.source]), "link") : ""}
        ${apart ? button("短视频单独收起", "shelf-apart", chosen.source, "link") : ""}
        ${button("按标题合订", "shelf-new-column", "", "link")}</div></div>`;
  }

  const sameRule = (a, b) => a.source === b.source && a.title === b.title;

  // Takes one change back from what is stored now, and leaves what was decided elsewhere meanwhile.
  function reverted(now, before, after) {
    const result = structuredClone(now);
    const has = (list, entry) => list.some(other => typeof entry === "string" ? other === entry : sameRule(other, entry));
    for (const name of ["series", "off", "together"]) {
      const old = before[name] ?? [], made = after[name] ?? [];
      const kept = (result[name] ?? []).filter(entry => has(old, entry) || !has(made, entry));
      result[name] = [...kept, ...old.filter(entry => !has(made, entry) && !has(kept, entry))];
    }
    result.items = { ...result.items };
    for (const key of new Set([...Object.keys(before.items ?? {}), ...Object.keys(after.items ?? {})])) {
      const old = before.items?.[key];
      if (old === after.items?.[key]) continue;
      if (old === undefined) delete result.items[key];
      else result.items[key] = old;
    }
    return result;
  }

  // Every change is made to what the service holds now, because another device may have written meanwhile.
  // Changes made in quick succession wait for one another.
  let waiting = Promise.resolve();
  function decide(change, message) {
    const active = ticket;
    waiting = waiting.then(() => active === ticket && saveChoice(change, message));
    return waiting;
  }
  async function saveChoice(change, message) {
    if (!can("folding")) return;
    const active = ticket;
    askedPins++;
    try {
      for (let again = false; ; again = true) {
        const { version, fields } = await post("personal_get", { target: { kind: "preferences" } });
        if (active !== ticket) return;
        const before = fields?.folding ?? {}, next = change(structuredClone(before));
        try {
          await post("personal_patch", { target: { kind: "preferences" }, baseVersion: version, set: { folding: next }, remove: [], request: crypto.randomUUID() });
        } catch (error) {
          if (active !== ticket || error.status !== 409 || again) throw error;
          continue;
        }
        if (active !== ticket) return;
        said = next;
        askedPins++;
        undo = message ? { message, before, after: next } : null;
        break;
      }
      loadFacets();
      loadHome();
      // The reader keeps the page and the place, unless the side that was open may be gone.
      const gone = chosen.part.startsWith("column:") ? !(said.series ?? []).some(entry => `column:${entry.title}` === chosen.part) || (said.off ?? []).some(entry => `column:${entry.title}` === chosen.part) :
        chosen.part === "short" && said.together?.includes(chosen.source);
      if (gone) {
        chosen.part = "main";
        host.load();
      } else host.reread();
      redraw();
    } catch (error) {
      if (active !== ticket) return;
      if (error.status === 401) return host.lost();
      notify(host.errorText(error), true);
    }
  }

  const stop = (source, title, name) => decide(value => {
    const own = (value.series ?? []).filter(entry => !sameRule(entry, { source, title }));
    // A column that was found by itself is also kept from being found again.
    return { ...value, series: own, off: [...(value.off ?? []).filter(entry => !sameRule(entry, { source, title })), { source, title }].slice(-200) };
  }, `「${name}」不再合订`);
  const together = names => decide(value => ({ ...value, together: [...new Set([...(value.together ?? []), ...names])].slice(-200) }),
    "短视频改为和单集一起显示");
  const apart = name => decide(value => ({ ...value, together: (value.together ?? []).filter(other => other !== name) }), "");
  const move = (kind, id, to) => decide(value => ({ ...value, items: { ...(value.items ?? {}), [`${kind}:${id}`]: to } }),
    to === "short" ? "已归入短视频" : "已移回单集");
  const addColumns = (entries, message) => decide(value => {
    const fresh = entry => !entries.some(other => sameRule(entry, other));
    return { ...value, series: [...(value.series ?? []).filter(fresh), ...entries].slice(-200), off: (value.off ?? []).filter(fresh) };
  }, message);

  const undoLine = () => undo ? `<p class="fold-undo" role="status"><span>${esc(undo.message)}</span>${button("撤销", "shelf-undo", "", "link")}</p>` : "";

  function newColumn() {
    host.modal("按标题合订", `<form id="column-form" data-source="${esc(chosen.source)}">
      <label>标题里含有 <input name="title" required maxlength="100" autocomplete="off"></label>
      <p class="muted">这个来源里标题含有这几个字的资料，在列表里合成一行。</p></form>`,
      button("取消", "close") + '<button type="submit" class="primary" form="column-form">合订</button>');
  }

  // Spark 1.0 kept its rules in the library, at Spark/.organize-rules.json. Those that go by a title become columns.
  function importRules() {
    host.modal("导入 1.0 的合订规则", `<form id="rules-form">
      <label>规则文件 <input type="file" name="file" accept=".json,application/json" required></label>
      <p class="muted">文件在 1.0 资料库的 Spark 文件夹里，名为 .organize-rules.json。在选择窗口按 ⌘⇧. 显示隐藏文件。</p></form>`,
      button("取消", "close") + '<button type="submit" class="primary" form="rules-form">导入</button>');
  }

  // A rule of 1.0 names its source by a folder or by a part of the name. Here it names a subscription.
  function columnsFrom(rules, names) {
    const entries = [];
    let skipped = 0;
    for (const rule of rules) {
      const where = rule?.where ?? {};
      const title = typeof where.title_contains === "string" ? where.title_contains.trim().slice(0, 200) : "";
      const folder = typeof where.folder === "string" ? where.folder.split("/").filter(Boolean) : null;
      const part = String((folder ? folder[1] : where.source_contains) ?? "").trim().toLowerCase();
      const sources = part ? names.filter(name => name.toLowerCase().includes(part)) : [""];
      // Without words from the title there is nothing to tell a column by, and paid articles are not marked here.
      // A rule for a whole category or by web address would gather more here than it did there.
      if (!title || where.paid === true || where.domains || folder && !part || !sources.length) { skipped++; continue; }
      for (const source of sources) entries.push({ source, title, name: String(rule.name || title).slice(0, 40) });
    }
    return { entries: entries.slice(0, 200), skipped };
  }

  async function readRules(file) {
    let rules;
    try {
      if (file.size > 1_000_000) throw new Error("too large");
      rules = JSON.parse(await file.text()).rules;
      if (!Array.isArray(rules)) throw new Error("no rules");
    } catch {
      return notify("这个文件不是 1.0 的合订规则。", true);
    }
    const { entries, skipped } = columnsFrom(rules, [...new Set([...host.subscribed(), ...(facets?.sources ?? []).map(({ name }) => name)])]);
    host.close();
    if (!entries.length) return notify("没有能导入的规则。", true);
    addColumns(entries, `已导入 ${rules.length - skipped} 条规则${skipped ? `，${skipped} 条用不上` : ""}`);
  }

  document.addEventListener("submit", event => {
    const form = event.target;
    if (form.id !== "column-form" && form.id !== "rules-form") return;
    event.preventDefault();
    if (form.id === "rules-form") {
      const [file] = form.elements.file.files;
      if (file) readRules(file);
      return;
    }
    const title = form.elements.title.value.trim();
    if (!title) return;
    addColumns([{ source: form.dataset.source, title, name: title.slice(0, 40) }], `已按「${title}」合订`);
    host.close();
  });

  // Podcasts and conferences are found by the show, so its covers come before the list.
  const seriesOf = category => Object.hasOwn(units, category) && Array.isArray(facets?.series) ? facets.series.filter(entry => entry.category === category) : [];
  function series(page) {
    const [name, measure, unit] = units[chosen.category] ?? [], found = seriesOf(chosen.category);
    // Pinned ones come first, in the order in which they were pinned.
    const place = entry => pins.includes(entry.name) ? pins.indexOf(entry.name) : mostPins;
    found.sort((a, b) => place(a) - place(b));
    if (!found.length || page?.query || chosen.list || chosen.owned) return "";
    if (chosen.source) {
      const entry = found.find(entry => entry.name === chosen.source);
      const digest = host.capabilities()?.digests === true && ["播客", "会议"].includes(chosen.category) ?
        button(chosen.category === "会议" ? "大会总结" : "节目总结与专题", "digests", JSON.stringify([chosen.category, entry.name])) : "";
      return entry ? `<div class="series-head">${button(`‹ 全部${name}`, "shelf-series", "", "link")}
        <p><strong>${esc(entry.name)}</strong> <span class="muted">共 ${entry.count} ${unit}</span></p>${digest}${pinButton(entry.name)}</div>` : "";
    }
    const shown = allSeries ? found : found.slice(0, firstSeries);
    return `<section class="series" aria-label="${name}"><h2>${name} <small class="muted">${found.length} ${measure}</small></h2>
      <ul>${shown.map(entry => {
        // The year of a conference stands apart from its name, as on a book.
        const year = chosen.category === "会议" ? /(?:19|20)\d{2}(?!\d)/.exec(entry.name)?.[0] ?? "" : "";
        const words = (year && entry.name.replace(year, " ").replace(/\s+/g, " ").replace(/^[\s·_-]+|[\s·_-]+$/g, "")) || entry.name;
        const cover = [...entry.name].reduce((sum, letter) => (sum * 31 + letter.codePointAt(0)) % covers, 0);
        return `<li><button type="button" data-action="shelf-series" data-value="${esc(entry.name)}" title="${esc(entry.name)}">
          <span class="cover" data-cover="${cover}" aria-hidden="true"><b>${esc(words)}</b>${year ? `<i>${year}</i>` : ""}</span>
          <span class="series-name">${esc(entry.name)}</span><small class="muted">${entry.count} ${unit}</small></button></li>`;
      }).join("")}</ul>${found.length > shown.length ? button(`全部 ${found.length} ${measure}`, "shelf-all-series", "", "link") : ""}</section>`;
  }

  const weekTool = () => canWeek() ? `<div class="series-head"><p class="muted">把本周收录的资料按分类摘录成一篇，不调用模型。</p>
      <button type="button" data-action="shelf-week" ${writing ? "disabled" : ""}>${writing ? "正在整理…" : "生成本周复盘"}</button></div>` : "";
  function heading(page) {
    if (page.query) return "";
    if (chosen.category === "报告" && !chosen.source && !chosen.list && canWeek()) return weekTool();
    if (chosen.source && !seriesOf(chosen.category).length && can("pins")) return `<div class="series-head">${pinButton(chosen.source)}</div>`;
    return "";
  }

  // The caller supplies what other parts of the page own. `content` stands for the list when it is loading or failed.
  // `side` is for the column at the right. Without room for one it follows the list, and on 今天 the recommendations come first.
  function render({ view, page, content, pagination, recent, agenda, reviews, discover, column }) {
    const isToday = view === "today" && !page?.query, isFirst = !page || page.cursors.length === 1;
    const line = item => row(item), left = resumed(), chosenOnes = recommended();
    // A page that already is one side of a source, a search and the collected lists gather nothing.
    gathering = can("folding") && !page?.query && ["", "unread"].includes(chosen.list) && !(chosen.source && chosen.part);
    const picks = home ? sideList("推荐", chosenOnes, more()) : "";
    const items = page?.items ?? [];
    if (isToday) {
      const above = new Set([left, ...chosenOnes].filter(Boolean).map(keyOf));
      const rest = items.filter(item => !above.has(keyOf(item)) && !written.includes(item.category));
      const waits = content ?? (can("home") && !home ? '<p class="empty muted" role="status">正在读取资料…</p>' : null);
      const isEmpty = !waits && isFirst && !items.length && !page?.next;
      const categoriesHere = isEmpty ? "" : categoryList();
      return { main: `<div class="shelf-page today">${todayStatus()}
        ${isFirst && !waits ? `${left ? resumeCard(left) : !home || home.failed ? recent : ""}${agenda}${!column && chosenOnes.length ?
          `<section class="picks" aria-label="推荐"><div class="day-head"><h2>推荐</h2>${more()}</div>${chosenOnes.map(line).join("")}</section>` : ""}` : ""}
        ${undoLine()}<section class="reading-list" aria-labelledby="workspace-title">${waits ?? (rest.length ? days(rest, line, false) : isEmpty ? beginnings() || '<p class="empty muted">书架上还没有资料。</p>' :
          chosenOnes.length || left ? "" : '<p class="empty muted">没有其他文章。</p>')}${pagination}</section></div>`,
        side: waits ? "" : (column ? picks : "") + categoriesHere };
    }
    const none = `<div class="empty muted"><p>没有符合条件的资料。</p>${filtered() ? `<div class="actions">${button("清除筛选", "shelf-clear")}</div>` : ""}</div>`;
    const byDay = chosen.category === "信息" && !chosen.sort && !page?.query && chosen.list !== "recent";
    // Outside of news the days have no headings. Their lines still stand at the end of each day; another order has one at the end.
    const plainList = () => {
      if (!gathering) return items.map(line).join("");
      const runs = [];
      for (const item of items) {
        const day = chosen.sort ? "all" : String(new Date(item.updated * 1000).setHours(0, 0, 0, 0));
        if (runs.at(-1)?.day !== day) runs.push({ day, entries: [] });
        runs.at(-1).entries.push(item);
      }
      return runs.map(run => gather(run.entries, line, run.day)).join("");
    };
    const list = content ?? ((byDay ? days(items, line) : plainList()) || none);
    return { main: `<div class="shelf-page">${narrowed() || page?.query ? "" : phoneEntries()}${hasTabs() ? tabs() : ""}${status(page)}${choices()}
        ${series(page) + heading(page ?? { loading: true }) + sideTabs(page) + undoLine()}
        <section class="reading-list" aria-labelledby="workspace-title">${list}${pagination}</section></div>`,
      side: [reviews, chosen.list === "recent" ? "" : sideList("最近打开", (home?.recent ?? []).filter(host.readable)), picks, discover].filter(Boolean).join("") };
  }

  // ---- The side bar

  const drawGroups = groups => groups.map(([name, lines]) => `<section><h2>${name}</h2>${lines.join("")}</section>`).join("");
  const side = view => drawGroups(groupsOf(view));
  // A phone has no side bar. There the entries stand on the shelf itself.
  const phoneEntries = () => `<div class="phone-entries">${drawGroups(groupsOf("shelf").filter(([name]) => !["固定来源", "常看来源"].includes(name)))}</div>`;

  function groupsOf(view) {
    const line = (name, action, value, sign, current, count) =>
      `<button type="button" data-action="${action}" data-value="${esc(value)}" aria-current="${current ? "page" : "false"}">${sign ? icon(sign) : ""}<span>${esc(name)}</span>${count ? `<small>${count}</small>` : ""}</button>`;
    const onShelf = view === "shelf";
    const groups = [];
    const list = key => line(lists[key], "shelf-list", key, key, onShelf && chosen.list === key, facets?.lists?.[key]);
    const isShared = onShelf && base().owned === "others";
    if (can("lists")) groups.push(["收藏", [list("starred"), list("later"), host.lookback() ? line(lists.notes, "lookback-tab", "notes", "notes", host.page() === "notes", facets?.lists?.notes) : list("notes"),
      ...(facets?.total > facets?.mine || isShared ? [line("与我共享", "shelf-shared", "", "shared", isShared, facets ? facets.total - facets.mine : 0)] : []),
      ...(can("home") ? [list("recent")] : []),
      host.lookback() ? line("报告", "lookback-tab", "reports", "report", host.page() === "reports") : line("报告", "shelf-reports", "", "report", onShelf && !chosen.list && chosen.category === "报告")]]);
    for (const [name, entries] of host.desk()) {
      if (entries.length) groups.push([name, entries.map(({ name, view: value, sign, count }) => line(name, "view", value, sign, view === value, count))]);
    }
    // Until something is pinned, the sources with the most texts stand in.
    const sources = pins.length ? pins.map(name => ({ name })) : (facets?.sources ?? []).slice(0, pinnedSources);
    if (sources.length) groups.push([pins.length ? "固定来源" : "常看来源", sources.map(({ name }) => line(name, "shelf-source", name, "", onShelf && !chosen.list && chosen.source === name))]);
    return groups;
  }

  const title = () => lists[chosen.list] ?? (chosen.source || (base().owned ? "与我共享" : "书架"));
  const collected = () => !hasTabs() || chosen.category === "报告" || Boolean(chosen.source);

  // ---- What the person does

  async function save(item, active, set) {
    const target = { kind: item.kind, id: item.id };
    for (let again = false; ; again = true) {
      const { version } = await post("personal_get", { target });
      if (active !== ticket) return;
      try {
        return await post("personal_patch", { target, sourceRev: item.rev, baseVersion: version, set, remove: [], request: crypto.randomUUID() });
      } catch (error) {
        // Another device may have written in between. A changed text is found out by reading the list again.
        if (active !== ticket || error.status !== 409 || again) throw error;
      }
    }
  }

  // Marks what the person sees of one day. What arrived since then stays unread.
  const readDay = day => readItems(host.items().filter(item => !item.read && new Date(item.updated * 1000).setHours(0, 0, 0, 0) / 1000 === day).slice(0, 100), day);
  async function readItems(items, day, tray) {
    if (!items.length || marking || !can("markRead") || !host.marks()) return;
    const active = ticket, held = $("main-list").contains(document.activeElement);
    marking = { day };
    redraw();
    try {
      await post("mark_read", { items: items.map(({ kind, id }) => ({ kind, id })) });
      if (active !== ticket) return;
      // The list may have been read again since the click.
      for (const item of items) Object.assign(host.find(item.kind, item.id) ?? {}, { read: true });
      notify(`已把 ${items.length} 篇标为已读。`);
      loadFacets();
      if (brief) loadBrief();
    } catch (error) {
      if (active !== ticket) return;
      if (error.status === 401) return host.lost();
      notify(host.errorText(error), true);
    } finally {
      if (active === ticket) {
        marking = null;
        redraw();
        // The button of this day is back after a failure and gone after a success. Then the next day follows.
        if (held && lost() && tray) {
          [...$("main-list").querySelectorAll('[data-action="shelf-tray"]')].find(el => el.dataset.value === tray)?.focus({ preventScroll: true });
        } else if (held && lost()) {
          const left = [...$("main-list").querySelectorAll('[data-action="shelf-read"]')];
          (left.find(el => Number(el.dataset.value) <= day) ?? left[0] ?? $("main-list").querySelector(".shelf-day .open"))?.focus();
        }
      }
    }
  }

  // ---- The week, put together from the summaries that are already there

  const canWeek = () => can("labels") && can("filters") && host.canWrite();
  const monday = () => {
    const day = new Date();
    day.setHours(0, 0, 0, 0);
    day.setDate(day.getDate() - (day.getDay() + 6) % 7);
    return day;
  };
  const plain = text => globalThis.plainMarkdown(String(text ?? "").replace(/\s+/g, " ").trim());

  function weekText(items, more) {
    const groups = new Map();
    for (const item of items) {
      const name = item.category || (item.kind === "doc" ? "未分类" : "播客");
      groups.set(name, [...(groups.get(name) ?? []), item]);
    }
    const order = ["信息", "播客", "会议", "论文", "剪藏", "随手记", "未分类"];
    return `生成时间：${new Date().toLocaleString("zh-CN", { dateStyle: "long", timeStyle: "short" })}。${more ? `本周收录或修改超过 ${items.length} 篇，只统计最近的这些` : `本周共收录或修改 ${items.length} 篇`}，每类列出最近 ${weekRows} 篇。\n\n` +
      [...groups].sort(([a], [b]) => order.indexOf(a) - order.indexOf(b)).map(([name, entries]) => `## ${name} · ${entries.length} 篇\n\n` + entries.slice(0, weekRows).map(item =>
        [`### ${plain([...item.title].slice(0, 160).join("")) || "未命名"}`, plain([...(item.summary ?? "")].slice(0, 300).join("")), plain([item.source, new Date(item.updated * 1000).toLocaleDateString("zh-CN", { month: "long", day: "numeric" })].filter(Boolean).join(" · "))]
          .filter(Boolean).join("\n\n")).join("\n\n")).join("\n\n") + "\n";
  }

  // The person may have gone on to something else in the meantime, such as a note that is not saved yet.
  const place = () => JSON.stringify([chosen, host.place()]);
  function shown(id, message, before) {
    notify(message);
    if (chosen.category !== "报告" && host.page() !== "reports") return;
    if (!host.idle() || place() !== before) return void host.reread();
    host.load();
    host.openDoc(id);
  }

  async function week() {
    if (!canWeek() || writing) return;
    const active = ticket, before = place(), start = monday(), since = start.getTime() / 1000;
    const pad = number => String(number).padStart(2, "0");
    const title = `周复盘：${start.getFullYear()}年${start.getMonth() + 1}月${start.getDate()}日`;
    // Written before the name changed, it still counts.
    const earlier = `本周复盘 ${start.getFullYear()}-${pad(start.getMonth() + 1)}-${pad(start.getDate())}`;
    const held = $("main-list").contains(document.activeElement);
    writing = true;
    redraw();
    try {
      let written;
      for (const name of [title, earlier]) {
        const { items: known } = await post("shelf", { query: name, after: "", today: 0, category: "报告", owned: "mine" });
        if (active !== ticket) return;
        written = known.find(item => item.kind === "doc" && item.title === name);
        if (written) break;
      }
      if (written) {
        return shown(written.id, "本周复盘已经有了。要重新生成，请先把它移到废纸篓。", before);
      }
      const items = [];
      let more = true;
      for (let after = "", page = 0; more && page < 10; page++) {
        const reply = await post("shelf", { query: "", after, today: since, owned: "mine" });
        if (active !== ticket) return;
        items.push(...reply.items.filter(item => !["简报", "报告"].includes(item.category)));
        after = reply.next;
        more = Boolean(after);
      }
      if (!items.length) return notify("本周还没有收录资料。");
      // The same name on two devices makes one report. One in the trash still has it, and then a new name is due.
      let id = await host.nameFor("week", title), rev;
      if (active !== ticket) return;
      const report = { base: 0, title, body: weekText(items, more), category: "报告", source: "本周摘录" };
      try {
        ({ rev } = await post("put", { ...report, id, request: crypto.randomUUID() }));
      } catch (error) {
        if (active !== ticket || error.status !== 409) throw error;
        const versions = await post("versions", { ids: [id] });
        if (active !== ticket) return;
        if (versions[id]) {
          return shown(id, "本周复盘已经有了，可能刚在别处生成，或者改过名称、分类。要重新生成，请先把它移到废纸篓。", before);
        }
        id += "-" + crypto.randomUUID();
        ({ rev } = await post("put", { ...report, id, request: id }));
      }
      if (active !== ticket) return;
      if (!Number.isInteger(rev)) throw new Error("invalid receipt");
      loadFacets();
      shown(id, "本周复盘已存到「报告」。", before);
    } catch (error) {
      if (active !== ticket) return;
      if (error.status === 401) return host.lost();
      notify(host.errorText(error), true);
    } finally {
      if (active === ticket) {
        writing = false;
        redraw();
        if (held && !$("dialog").open) focusAgain("main-list", { action: "shelf-week" });
      }
    }
  }

  async function toggle(kind, id, flag) {
    const [item] = copies(kind, id);
    if (!item || !Object.hasOwn(flags, flag) || saving.has(keyOf(item)) || !host.marks()) return;
    const active = ticket, value = !item[flag];
    const held = $("main-list").contains(document.activeElement);
    saving.add(keyOf(item));
    redraw();
    try {
      await save(item, active, { [flag]: value });
      if (active !== ticket) return;
      // The list may have been read again since the click.
      for (const row of [item, ...copies(kind, id)]) row[flag] = value;
      loadFacets();
    } catch (error) {
      if (active !== ticket) return;
      if (error.status === 401) return host.lost();
      notify(error.status === 409 || error.status === 404 ? "这篇资料刚有变化，请刷新后再试。" : host.errorText(error), true);
    } finally {
      if (active === ticket) {
        saving.delete(keyOf(item));
        redraw();
        if (held) focusAgain("main-list", { action: "shelf-flag", value: JSON.stringify([kind, id, flag]) });
      }
    }
  }

  // What is chosen now, for a step in the browser's history. It comes back from there, so it is checked.
  const choice = () => ({ ...Object.fromEntries(Object.entries(chosen).filter(([, value]) => value)), ...(root === "category" ? {} : { root }) });
  function choose(kept) {
    const { category = "", source = "", owned = "", list = "", sort = "", part = "" } = kept ?? {};
    chosen = !can("filters") ? blank() : {
      category: category === "none" || categories.includes(category) ? category : "",
      source: typeof source === "string" ? source : "",
      owned: ["mine", "others"].includes(owned) ? owned : "",
      list: can("lists") && (list === "unread" || Object.hasOwn(lists, list)) && (list !== "recent" || can("home")) ? list : "",
      sort: can("home") && Object.hasOwn(sorts, sort) ? sort : "",
      part: typeof part === "string" ? part : ""
    };
    sided();
    root = ["source", "owned"].includes(kept?.root) ? kept.root : "category";
  }

  // A source opens on what is not gathered. Without a source there are no sides.
  const sided = () => { chosen.part = can("folding") && chosen.source && !chosen.list ? chosen.part || "main" : ""; };

  // Opens the shelf with exactly this choice.
  function open(choice) {
    host.show(() => { chosen = { ...blank(), ...choice, part: "" }; root = rootOf(choice); sided(); undo = null; });
    host.load();
  }

  function change(choice) {
    chosen = { ...chosen, ...("source" in choice ? { part: "" } : {}), ...choice };
    sided();
    undo = null;
    host.changed();
    host.load();
  }

  function act(action, value) {
    if (!action.startsWith("shelf-")) return false;
    switch (action) {
      case "shelf-list": if (Object.hasOwn(lists, value)) open({ list: value }); return true;
      case "shelf-shared": open({ owned: "others" }); return true;
      case "shelf-go": open({ category: value }); return true;
      case "shelf-brief": briefError = ""; redraw(); loadBrief(); return true;
      case "shelf-sources": originsError = ""; redraw(); loadSources(); return true;
      case "shelf-origin": originCategory = value; redraw(); return true;
      case "shelf-resume": host.resume(value, () => redraw()); return true;
      case "shelf-others": others(); return true;
      case "shelf-filter":
        filtering = !(filtering || filtered());
        redraw();
        return true;
      case "shelf-reports": open({ category: "报告" }); return true;
      case "shelf-source": open({ source: value }); return true;
      case "shelf-category":
        // A show belongs to its category. Under another one the shelf would be empty.
        change({ category: value, ...(seriesOf(chosen.category).some(entry => entry.name === chosen.source) ? { source: "" } : {}) });
        return true;
      case "shelf-series": open({ ...chosen, source: value }); return true;
      case "shelf-all-series":
        allSeries = true;
        redraw();
        // The pressed button is gone. Going on from the first new cover keeps the place.
        $("main-list").querySelectorAll(".series li button")[firstSeries]?.focus();
        return true;
      case "shelf-pin": pin(value); return true;
      case "shelf-tray": unfolded.has(value) ? unfolded.delete(value) : unfolded.add(value); redraw(); return true;
      case "shelf-tray-read": {
        const wanted = new Set(JSON.parse(value).map(([kind, id]) => keyOf({ kind, id })));
        const line = document.activeElement?.closest?.(".tray-open")?.previousElementSibling?.dataset.value;
        readItems(host.items().filter(item => !item.read && wanted.has(keyOf(item))).slice(0, 100), null, line);
        return true;
      }
      case "shelf-part": change({ part: value }); return true;
      case "shelf-off": stop(...JSON.parse(value)); return true;
      case "shelf-together": together(JSON.parse(value)); return true;
      case "shelf-apart": apart(value); return true;
      case "shelf-move": move(...JSON.parse(value)); return true;
      case "shelf-new-column": newColumn(); return true;
      case "shelf-rules": importRules(); return true;
      case "shelf-undo": if (undo) { const { before, after } = undo; undo = null; decide(now => reverted(now, before, after), ""); } return true;
      case "shelf-read": readDay(Number(value)); return true;
      case "shelf-week": week(); return true;
      case "shelf-unread": change({ list: chosen.list === "unread" ? "" : "unread" }); return true;
      case "shelf-clear": change({ ...blank(), ...base(), sort: chosen.sort }); return true;
      case "shelf-flag": { const [kind, id, flag] = JSON.parse(value); toggle(kind, id, flag); return true; }
      default: return false;
    }
  }

  // ---- Beside an article: others about the same things

  async function related(reader, drawn) {
    if (!can("related") || reader.related) return;
    const active = ticket, own = reader.related = { items: [] };
    try {
      const { items } = await post("related", { kind: reader.kind, id: reader.id });
      if (active !== ticket || reader.related !== own || !Array.isArray(items)) return;
      own.items = items;
      drawn();
    } catch (error) {
      // An article reads well without this. The next check finds out about a lost session.
    }
  }

  function relatedList(reader) {
    const items = (reader.related?.items ?? []).filter(host.readable).slice(0, 3);
    if (!items.length) return "";
    return `<h2>相关推荐</h2><ul>${items.map(item => `<li><div>
      <button type="button" class="open" data-action="reader-related" data-value="${esc(JSON.stringify([item.kind, item.id]))}">${esc(item.title || "未命名")}</button>
      ${item.summary ? `<p class="excerpt">${esc(item.summary)}</p>` : ""}
      <small class="muted">${[item.category, item.source, Array.isArray(item.words) && item.words.length ? `都提到${item.words.map(word => `「${word}」`).join("")}` : ""].filter(Boolean).map(esc).join(" · ")}</small></div></li>`).join("")}</ul>`;
  }

  // A reader that saved the marks of a material tells the lists about it.
  function note(kind, id, fields) {
    const found = copies(kind, id);
    for (const item of found) for (const name of ["starred", "later", "read"]) if (name in fields) item[name] = fields[name] === true;
    if (found.length || brief) { loadFacets(); if (brief) loadBrief(); }
  }

  return {
    available: () => can("filters"), canBrowse: () => can("sources"), loadSources, sourcesPage, row, opener, when, weekTool, count: name => entryOf(name)?.count, filters, sources: () => (facets?.sources ?? []).map(({ name }) => name), loadFacets, loadBrief, loadHome, loadPins, render, briefPage, related, relatedList, side, title, collected, narrowed, act, note, choice, choose, find: host.find,
    pick: (name, value) => { if (["source", "owned", "category", "sort"].includes(name)) change({ [name]: value }); },
    clear: () => { undo = null; chosen = blank(); root = "category"; filtering = false; },
    reset: () => { ticket++; chosen = blank(); root = "category"; facets = brief = marking = home = origins = null; originsError = originCategory = briefError = ""; passed = []; said = {}; sides = undo = null; unfolded = new Set(); allSeries = pinning = writing = choosing = filtering = false; pins = []; saving.clear(); }
  };
};
