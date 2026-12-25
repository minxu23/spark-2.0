// 今天, 书架 and the collections beside them: categories, sources, lists, today's brief, and one-click stars.
// A service without the library capability ignores these questions, so nothing of this is shown for it.
globalThis.createShelf = host => {
  const { $, esc, button, option, post, notify } = host;
  const categories = ["信息", "播客", "会议", "论文", "剪藏", "随手记", "简报", "报告"];
  const lists = { later: "稍后再读", starred: "星标", notes: "我的笔记" };
  const flags = { starred: ["星标", "加星标", "取消星标"], later: ["稍后再读", "稍后再读", "移出稍后再读"] };
  const pinnedSources = 6, mostPins = 50, weekRows = 30, todayRows = 20, firstSeries = 12;
  const units = { "播客": ["节目", "档", "期"], "会议": ["会议", "场", "篇"] };
  // As on the covers of the Mac.
  const covers = 10;
  const blank = () => ({ category: "", source: "", owned: "", list: "" });

  let chosen = blank();
  let facets = null, brief = null, ticket = 0, allSeries = false;
  // The sources that this member keeps in the side bar, on every device. `marking` is the day being marked as read.
  let pins = [], pinning = false, marking = null, writing = false;
  const saving = new Set();

  const can = feature => {
    const library = host.capabilities()?.library;
    return library?.version === 1 && library[feature] === true;
  };
  const icon = name => `<svg class="icon" aria-hidden="true"><use href="#i-${name}"></use></svg>`;
  const midnight = () => new Date().setHours(0, 0, 0, 0) / 1000;
  const yesterday = () => { const day = new Date(); day.setHours(0, 0, 0, 0); return day.setDate(day.getDate() - 1) / 1000; };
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
  let asked = 0, askedBrief = 0, askedPins = 0;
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

  const namesIn = fields => Array.isArray(fields?.pins) ? fields.pins.filter(name => typeof name === "string" && name) : [];
  async function loadPins() {
    if (!can("pins")) return;
    const active = ticket, turn = ++askedPins;
    try {
      const { fields } = await post("personal_get", { target: { kind: "preferences" } });
      if (active !== ticket || turn !== askedPins) return;
      pins = namesIn(fields);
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

  const pinButton = name => can("pins") ?
    `<button type="button" class="link" data-action="shelf-pin" data-value="${esc(name)}" aria-pressed="${pins.includes(name)}">${pins.includes(name) ? "取消固定" : "固定到侧栏"}</button>` : "";

  // News comes in every day, so it is listed by day, and a day can be marked as read at once.
  function days(items, line) {
    const groups = new Map();
    for (const item of items) {
      const day = new Date(item.updated * 1000).setHours(0, 0, 0, 0) / 1000;
      if (!groups.has(day)) groups.set(day, []);
      groups.get(day).push(item);
    }
    return [...groups].map(([day, entries]) => {
      const unread = entries.filter(item => !item.read).length, date = new Date(day * 1000);
      const near = day === midnight() ? "今天" : day === yesterday() ? "昨天" : "";
      const label = date.toLocaleDateString("zh-CN", { ...(date.getFullYear() === new Date().getFullYear() ? {} : { year: "numeric" }), month: "long", day: "numeric" });
      const busy = marking?.day === day;
      return `<section class="shelf-day" aria-label="${esc(label)}"><div class="day-head"><h2>${near ? `${near} ` : ""}<small class="muted">${esc(label)}</small></h2>
        ${busy ? `<span class="muted" role="status">正在标记…</span>` :
          can("markRead") && host.marks() && unread ? `<button type="button" class="link" data-action="shelf-read" data-value="${day}" ${marking ? "disabled" : ""}>标为已读 · ${unread}</button>` : ""}</div>
        ${entries.map(line).join("")}</section>`;
    }).join("");
  }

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
      return entry ? `<div class="series-head">${button(`‹ 全部${name}`, "shelf-series", "", "link")}
        <p><strong>${esc(entry.name)}</strong> <span class="muted">共 ${entry.count} ${unit}</span></p>${pinButton(entry.name)}</div>` : "";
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
    if (page.query) return "";
    if (chosen.category === "报告" && !chosen.source && !chosen.list && canWeek()) return `<div class="series-head"><p class="muted">把本周收录的资料按分类摘录成一篇，不调用模型。</p>
      <button type="button" data-action="shelf-week" ${writing ? "disabled" : ""}>${writing ? "正在整理…" : "生成本周复盘"}</button></div>`;
    if (chosen.source && !seriesOf(chosen.category).length) return can("pins") ? `<div class="series-head"><p><strong>${esc(chosen.source)}</strong></p>${pinButton(chosen.source)}</div>` : "";
    if (!facets || page.loading || page.error || narrowed()) return "";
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
    const line = item => row(item, sharing(item));
    const list = content ?? ((!isToday && chosen.category === "信息" && !page?.query ? days(items, line) : items.map(line).join("")) || none || '<p class="empty muted">没有符合条件的资料。</p>');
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
    // Until something is pinned, the sources with the most texts stand in.
    const sources = pins.length ? pins.map(name => ({ name })) : (facets?.sources ?? []).slice(0, pinnedSources);
    if (sources.length) groups.push([pins.length ? "固定来源" : "常看来源", sources.map(({ name }) => line(name, "shelf-source", name, "", onShelf && !chosen.list && chosen.source === name))]);
    return groups.map(([name, lines]) => `<section><h2>${name}</h2>${lines.join("")}</section>`).join("");
  }

  const title = () => lists[chosen.list] ?? (chosen.source || "书架");
  const collected = () => Object.hasOwn(lists, chosen.list) || chosen.category === "报告" || Boolean(chosen.source);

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
  async function readDay(day) {
    const items = host.items().filter(item => !item.read && new Date(item.updated * 1000).setHours(0, 0, 0, 0) / 1000 === day).slice(0, 100);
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
        if (held && lost()) {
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
    const order = [...categories, "未分类"];
    return `生成时间：${new Date().toLocaleString("zh-CN", { dateStyle: "long", timeStyle: "short" })}。${more ? `本周收录或修改超过 ${items.length} 篇，只统计最近的这些` : `本周共收录或修改 ${items.length} 篇`}，每类列出最近 ${weekRows} 篇。\n\n` +
      [...groups].sort(([a], [b]) => order.indexOf(a) - order.indexOf(b)).map(([name, entries]) => `## ${name} · ${entries.length} 篇\n\n` + entries.slice(0, weekRows).map(item =>
        [`### ${plain([...item.title].slice(0, 160).join("")) || "未命名"}`, plain([...(item.summary ?? "")].slice(0, 300).join("")), plain([item.source, new Date(item.updated * 1000).toLocaleDateString("zh-CN", { month: "long", day: "numeric" })].filter(Boolean).join(" · "))]
          .filter(Boolean).join("\n\n")).join("\n\n")).join("\n\n") + "\n";
  }

  // The person may have gone on to something else in the meantime, such as a note that is not saved yet.
  const place = () => JSON.stringify([chosen, host.place()]);
  function shown(id, message, before) {
    notify(message);
    if (chosen.category !== "报告") return;
    if (!host.idle() || place() !== before) return void host.reread();
    host.load();
    host.openDoc(id);
  }

  async function week() {
    if (!canWeek() || writing) return;
    const active = ticket, before = place(), start = monday(), since = start.getTime() / 1000;
    const pad = number => String(number).padStart(2, "0");
    const title = `本周复盘 ${start.getFullYear()}-${pad(start.getMonth() + 1)}-${pad(start.getDate())}`;
    const held = $("main-list").contains(document.activeElement);
    writing = true;
    redraw();
    try {
      const { items: known } = await post("shelf", { query: title, after: "", today: 0, category: "报告", owned: "mine" });
      if (active !== ticket) return;
      const written = known.find(item => item.kind === "doc" && item.title === title);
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
    const item = host.find(kind, id);
    if (!item || !Object.hasOwn(flags, flag) || saving.has(keyOf(item)) || !host.marks()) return;
    const active = ticket, value = !item[flag];
    const held = $("main-list").contains(document.activeElement);
    saving.add(keyOf(item));
    redraw();
    try {
      await save(item, active, { [flag]: value });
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
      case "shelf-pin": pin(value); return true;
      case "shelf-read": readDay(Number(value)); return true;
      case "shelf-week": week(); return true;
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
    const items = (reader.related?.items ?? []).filter(host.readable).slice(0, 3);
    if (!items.length) return "";
    return `<h2>相关推荐</h2><ul>${items.map(item => `<li><div>
      <button type="button" class="open" data-action="reader-related" data-value="${esc(JSON.stringify([item.kind, item.id]))}">${esc(item.title || "未命名")}</button>
      ${item.summary ? `<p class="excerpt">${esc(item.summary)}</p>` : ""}
      <small class="muted">${[item.category, item.source, Array.isArray(item.words) && item.words.length ? `都提到${item.words.map(word => `「${word}」`).join("")}` : ""].filter(Boolean).map(esc).join(" · ")}</small></div></li>`).join("")}</ul>`;
  }

  // A reader that saved the marks of a material tells the lists about it.
  function note(kind, id, fields) {
    const item = host.find(kind, id);
    if (item) for (const name of ["starred", "later", "read"]) if (name in fields) item[name] = fields[name] === true;
    if (item || brief) { loadFacets(); if (brief) loadBrief(); }
  }

  return {
    available: () => can("filters"), filters, sources: () => (facets?.sources ?? []).map(({ name }) => name), loadFacets, loadBrief, loadPins, render, related, relatedList, side, title, collected, narrowed, today, act, note, choice, choose, find: host.find,
    pick: (name, value) => { if (["source", "owned"].includes(name)) change({ [name]: value }); },
    clear: () => { chosen = blank(); },
    reset: () => { ticket++; chosen = blank(); facets = brief = marking = null; allSeries = pinning = writing = false; pins = []; saving.clear(); }
  };
};
