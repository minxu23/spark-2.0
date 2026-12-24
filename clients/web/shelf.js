// 今天, 书架 and the collections beside them: categories, sources, lists, today's brief, and one-click stars.
// A service without the library capability ignores these questions, so nothing of this is shown for it.
globalThis.createShelf = host => {
  const { $, esc, button, option, post, notify } = host;
  const categories = ["信息", "播客", "会议", "论文", "剪藏", "随手记", "简报", "报告"];
  const lists = { later: "稍后再读", starred: "星标", notes: "我的笔记" };
  const flags = { starred: ["星标", "加星标", "取消星标"], later: ["稍后再读", "稍后再读", "移出稍后再读"] };
  const pinnedSources = 6, todayRows = 20, firstSeries = 12;
  const units = { "播客": ["节目", "档", "期"], "会议": ["会议", "场", "篇"] };
  // As on the covers of the Mac.
  const covers = 10;
  const blank = () => ({ category: "", source: "", owned: "", list: "" });

  let chosen = blank();
  let facets = null, brief = null, ticket = 0, allSeries = false;
  const saving = new Set();

  const can = feature => {
    const library = host.capabilities()?.library;
    return library?.version === 1 && library[feature] === true;
  };
  const icon = name => `<svg class="icon" aria-hidden="true"><use href="#i-${name}"></use></svg>`;
  const midnight = () => new Date().setHours(0, 0, 0, 0) / 1000;
  const today = () => new Date().toLocaleDateString("zh-CN", { month: "long", day: "numeric", weekday: "long" });
  const narrowed = () => Object.values(chosen).some(Boolean);
  const keyOf = item => JSON.stringify([item.kind, item.id]);

  function when(time) {
    if (!(time > 0)) return "";
    const day = new Date(time * 1000), now = new Date();
    if (time >= midnight()) return day.toLocaleTimeString("zh-CN", { hour: "2-digit", minute: "2-digit" });
    if (time >= midnight() - 86400) return "昨天";
    return day.toLocaleDateString("zh-CN", { ...(day.getFullYear() === now.getFullYear() ? {} : { year: "numeric" }), month: "long", day: "numeric" });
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
    const place = ["main-list", "collections"].find(id => held && $(id).contains(held));
    const wanted = place && { ...held.dataset };
    host.rerender();
    if (place) focusAgain(place, wanted);
  }

  // ---- What the service is asked

  // Only what was chosen is sent, so the request stays the one that older services know.
  const filters = () => can("filters") ? Object.fromEntries(Object.entries(chosen).filter(([, value]) => value)) : {};

  // Only the latest answer counts, whatever order they arrive in.
  let asked = 0, askedBrief = 0;
  async function loadFacets() {
    if (!can("filters")) return;
    const active = ticket, turn = ++asked;
    try {
      const reply = await post("shelf_facets");
      if (active !== ticket || turn !== asked || !Array.isArray(reply?.categories) || !Array.isArray(reply.sources)) return;
      facets = reply;
      redraw();
    } catch (error) {
      if (active === ticket && error.status === 401) host.lost();
      // Without the counts every category and list can still be opened.
    }
  }

  async function loadBrief() {
    if (!can("brief")) return;
    const active = ticket, turn = ++askedBrief;
    try {
      const reply = await post("brief", { today: midnight() });
      if (active !== ticket || turn !== askedBrief || !Array.isArray(reply?.items)) return;
      brief = reply;
      redraw();
    } catch (error) {
      if (active === ticket && error.status === 401) host.lost();
    }
  }

  // ---- One line per material

  const openAction = kind => kind === "doc" ? "document" : "episode-reader";
  const opener = (item, name) => `<button type="button" class="open" data-action="${openAction(item.kind)}" data-value="${esc(item.id)}">${esc(name)}</button>`;
  const badge = item => `<span class="kind" data-kind="${esc(item.category)}">${esc(item.category || (item.kind === "doc" ? "文章" : "播客"))}</span>`;

  function flagButton(item, flag) {
    const on = item[flag] === true, [, add, remove] = flags[flag];
    return `<button type="button" class="flag" data-action="shelf-flag" data-value="${esc(JSON.stringify([item.kind, item.id, flag]))}"
      aria-pressed="${on}" aria-label="${on ? remove : add}：${esc(item.title)}" title="${on ? remove : add}" ${saving.has(keyOf(item)) ? "disabled" : ""}>${icon(flag)}</button>`;
  }

  function row(item, sharing) {
    const facts = [item.source, when(item.updated), item.notes > 0 ? `${item.notes} 条笔记` : "", item.read ? "读过" : "", sharing].filter(Boolean);
    return `<div class="row shelf-row${item.read ? " read" : ""}">${badge(item)}
      <div class="title"><h3>${opener(item, item.title || "未命名")}</h3>
        ${item.summary ? `<p class="excerpt">${esc(item.summary)}</p>` : ""}
        <small>${facts.map(esc).join(" · ")}</small></div>
      ${can("lists") && host.marks() ? `<div class="flags">${flagButton(item, "starred")}${flagButton(item, "later")}</div>` : ""}</div>`;
  }

  // ---- The parts of the page

  function tabs() {
    const count = name => facets?.categories.find(entry => entry.name === name)?.count ?? 0;
    const names = [...categories, ...(count("") || chosen.category === "none" ? ["none"] : [])];
    return `<div class="shelf-tabs" role="group" aria-label="分类">${["", ...names].map(name =>
      `<button type="button" data-action="shelf-category" data-value="${name}" aria-pressed="${chosen.category === name}">${name === "none" ? "未分类" : name || "全部"}</button>`).join("")}</div>`;
  }

  function choices() {
    const sources = facets?.sources ?? [];
    const names = [...new Set([chosen.source, ...sources.map(source => source.name)])].filter(Boolean);
    const picked = (name, value, label) => option(value, label).replace("<option", chosen[name] === value ? "<option selected" : "<option");
    const shared = facets && facets.total > facets.mine;
    return `<div class="shelf-choices">
      ${names.length ? `<label>来源 <select data-shelf-filter="source">${picked("source", "", "全部来源")}${names.map(name => picked("source", name, name)).join("")}</select></label>` : ""}
      ${shared || chosen.owned ? `<label>归属 <select data-shelf-filter="owned">${[["", "全部"], ["mine", "我的"], ["others", "别人共享的"]].map(([value, name]) => picked("owned", value, name)).join("")}</select></label>` : ""}
      ${can("lists") && ["", "unread"].includes(chosen.list) ? `<button type="button" data-action="shelf-unread" aria-pressed="${chosen.list === "unread"}">只看未读</button>` : ""}
      ${narrowed() ? button("清除筛选", "shelf-clear") : ""}</div>`;
  }

  function briefCard() {
    if (!brief) return "";
    const { total, unread, edition } = brief;
    // An article may have been opened or withdrawn since the brief was made.
    const items = brief.items.filter(host.readable);
    const waiting = host.waiting();
    const more = waiting ? `<p>${button(`${waiting} 条新内容等你挑选`, "attention", "", "link")}</p>` : "";
    if (edition && host.readable(edition)) return `<section class="brief" aria-label="今日简报">
      <p class="brief-line">${icon("today")}<strong>今日简报</strong><span>${edition.read ? "读过" : when(edition.updated)}</span></p>
      <h2>${opener(edition, edition.title)}</h2><p class="excerpt">${esc(edition.summary)}</p>${more}</section>`;
    return `<section class="brief" aria-label="今日简报">
      <p class="brief-line">${icon("today")}<strong>${total ? `今天更新了 ${total} 篇` : "今天暂无更新"}</strong>
        <span>${total ? unread ? `${unread} 篇没读` : "都读过了" : ""}</span></p>
      ${items.map(item => `<div class="brief-item"><small>${esc(item.source || item.category || "文章")}</small>${opener(item, item.title)}</div>`).join("")}
      ${more || (!total && host.canCheck() ? `<p>${button("检查更新", "check", "", "link")}</p>` : "")}</section>`;
  }

  // With a category chosen the list must hold everything of it.
  const leads = () => brief && !narrowed() ? new Set([...(brief.edition ? [brief.edition] : brief.items)].map(keyOf)) : new Set();

  // Podcasts and conferences are found by the show, so its covers come before the list.
  const seriesOf = category => Object.hasOwn(units, category) && Array.isArray(facets?.series) ? facets.series.filter(entry => entry.category === category) : [];
  function series(page) {
    const [name, measure, unit] = units[chosen.category] ?? [], found = seriesOf(chosen.category);
    if (!found.length || page?.query || chosen.list || chosen.owned) return "";
    if (chosen.source) {
      const entry = found.find(entry => entry.name === chosen.source);
      return entry ? `<div class="series-head">${button(`‹ 全部${name}`, "shelf-series", "", "link")}
        <p><strong>${esc(entry.name)}</strong> <span class="muted">共 ${entry.count} ${unit}</span></p></div>` : "";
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

  function heading(page) {
    if (!facets || page.loading || page.error || page.query || narrowed()) return "";
    return `<p class="shelf-count">共 ${facets.total} 篇 · 最近更新在前</p>`;
  }

  // The caller supplies what other parts of the page own. `content` stands for the list when it is loading or failed.
  function render({ view, page, content, pagination, sharing, recent, agenda, reviews, discover }) {
    const isToday = view === "today" && !page?.query;
    let items = page?.items ?? [];
    let rest = pagination;
    if (isToday) {
      const above = leads();
      items = items.filter(item => !above.has(keyOf(item)));
      if (items.length > todayRows || page?.next) rest = `<p class="shelf-more">${button("在书架查看全部", "shelf-all", "", "link")}</p>`;
      items = items.slice(0, todayRows);
    }
    const none = narrowed() ? `<div class="empty muted"><p>没有符合条件的资料。</p><div class="actions">${button("清除筛选", "shelf-clear")}</div></div>` :
      isToday ? '<p class="empty muted">书架上还没有其他资料。</p>' : "";
    const list = content ?? (items.map(item => row(item, sharing(item))).join("") || none || '<p class="empty muted">没有符合条件的资料。</p>');
    const rail = [recent, reviews, discover].filter(Boolean).join("");
    return `<div class="shelf-page${isToday ? " today" : ""}${rail ? "" : " alone"}">
      ${isToday ? `<div class="shelf-lead">${agenda}${briefCard()}</div>` : ""}
      <div class="shelf-main">${isToday ? "<h2>最近收录</h2>" : ""}
        <div class="shelf-bar">${tabs()}${isToday ? "" : choices()}</div>
        ${isToday ? "" : series(page) + heading(page ?? { loading: true })}
        <section class="reading-list" aria-labelledby="workspace-title">${list}${rest}</section></div>
      ${rail ? `<aside class="shelf-rail" aria-label="相关内容">${rail}</aside>` : ""}</div>`;
  }

  // ---- The side bar

  function side(view) {
    const line = (name, action, value, sign, current, count) =>
      `<button type="button" data-action="${action}" data-value="${esc(value)}" aria-current="${current ? "page" : "false"}">${sign ? icon(sign) : ""}<span>${esc(name)}</span>${count ? `<small>${count}</small>` : ""}</button>`;
    const onShelf = view === "shelf";
    const groups = [];
    if (can("lists")) groups.push(["个人收藏", [
      ...Object.entries(lists).map(([key, name]) => line(name, "shelf-list", key, key, onShelf && chosen.list === key, facets?.lists?.[key])),
      line("报告", "shelf-reports", "", "report", onShelf && !chosen.list && chosen.category === "报告")]]);
    const desk = host.desk();
    if (desk.length) groups.push(["工作台", desk.map(({ name, view: value, sign, count }) => line(name, "view", value, sign, view === value, count))]);
    const sources = (facets?.sources ?? []).slice(0, pinnedSources);
    if (sources.length) groups.push(["常看来源", sources.map(({ name }) => line(name, "shelf-source", name, "", onShelf && !chosen.list && chosen.source === name))]);
    return groups.map(([name, lines]) => `<section><h2>${name}</h2>${lines.join("")}</section>`).join("");
  }

  const title = () => lists[chosen.list] ?? (chosen.source || "书架");
  const collected = () => Object.hasOwn(lists, chosen.list) || chosen.category === "报告" || Boolean(chosen.source);

  // ---- What the person does

  async function toggle(kind, id, flag) {
    const item = host.find(kind, id);
    if (!item || !Object.hasOwn(flags, flag) || saving.has(keyOf(item)) || !host.marks()) return;
    const active = ticket, target = { kind, id }, value = !item[flag];
    const held = $("main-list").contains(document.activeElement);
    saving.add(keyOf(item));
    redraw();
    try {
      for (let again = false; ; again = true) {
        const { version } = await post("personal_get", { target });
        if (active !== ticket) return;
        try {
          await post("personal_patch", { target, sourceRev: item.rev, baseVersion: version, set: { [flag]: value }, remove: [], request: crypto.randomUUID() });
          break;
        } catch (error) {
          // Another device may have written in between. A changed text is found out by reading the list again.
          if (active !== ticket || error.status !== 409 || again) throw error;
        }
      }
      if (active !== ticket) return;
      // The list may have been read again since the click.
      for (const row of [item, host.find(kind, id)]) if (row) row[flag] = value;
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
  const choice = () => Object.fromEntries(Object.entries(chosen).filter(([, value]) => value));
  function choose(kept) {
    const { category = "", source = "", owned = "", list = "" } = kept ?? {};
    chosen = !can("filters") ? blank() : {
      category: category === "none" || categories.includes(category) ? category : "",
      source: typeof source === "string" ? source : "",
      owned: ["mine", "others"].includes(owned) ? owned : "",
      list: can("lists") && (list === "unread" || Object.hasOwn(lists, list)) ? list : ""
    };
  }

  // Opens the shelf with exactly this choice.
  function open(choice) {
    host.show(() => { chosen = { ...blank(), ...choice }; });
    host.load();
  }

  function change(choice) {
    chosen = { ...chosen, ...choice };
    host.changed();
    host.load();
  }

  function act(action, value) {
    if (!action.startsWith("shelf-")) return false;
    switch (action) {
      case "shelf-list": if (Object.hasOwn(lists, value)) open({ list: value }); return true;
      case "shelf-all": open({ category: chosen.category }); return true;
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
      case "shelf-unread": change({ list: chosen.list === "unread" ? "" : "unread" }); return true;
      case "shelf-clear": change({ category: "", source: "", owned: "", list: Object.hasOwn(lists, chosen.list) ? chosen.list : "" }); return true;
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
    const items = (reader.related?.items ?? []).filter(host.readable);
    if (!items.length) return "";
    return `<h2>相关阅读</h2><ul>${items.map(item => `<li>${badge(item)}<div>
      <button type="button" class="open" data-action="reader-related" data-value="${esc(JSON.stringify([item.kind, item.id]))}">${esc(item.title || "未命名")}</button>
      <small class="muted">${[item.source, Array.isArray(item.words) && item.words.length ? `都提到${item.words.map(word => `「${word}」`).join("")}` : ""].filter(Boolean).map(esc).join(" · ")}</small></div></li>`).join("")}</ul>`;
  }

  // A reader that saved the marks of a material tells the lists about it.
  function note(kind, id, fields) {
    const item = host.find(kind, id);
    if (item) for (const name of ["starred", "later", "read"]) if (name in fields) item[name] = fields[name] === true;
    if (item || brief) { loadFacets(); if (brief) loadBrief(); }
  }

  return {
    available: () => can("filters"), filters, sources: () => (facets?.sources ?? []).map(({ name }) => name), loadFacets, loadBrief, render, related, relatedList, side, title, collected, narrowed, today, act, note, choice, choose, find: host.find,
    pick: (name, value) => { if (["source", "owned"].includes(name)) change({ [name]: value }); },
    clear: () => { chosen = blank(); },
    reset: () => { ticket++; chosen = blank(); facets = brief = null; allSeries = false; saving.clear(); }
  };
};
