// Light or dark, and what the keyboard can do. Both are kept in this browser only.
globalThis.createComfort = host => {
  const { $, esc, button, option, modal } = host;
  const looks = { "": "跟随系统", light: "浅色", dark: "深色" };
  const lookKey = "spark.look", keysKey = "spark.keys";
  // Without storage a choice lasts as long as the page.
  const read = key => { try { return localStorage.getItem(key) ?? ""; } catch { return ""; } };
  const keep = (key, value) => { try { localStorage.setItem(key, value); } catch { /* See above. */ } };

  // Letters typed while an article is still being saved belong to the search that comes next.
  let early = null, sent = false, typedAt = 0;
  const mac = /mac|iphone|ipad/i.test(globalThis.navigator?.platform ?? "");

  let look = "", single = read(keysKey) !== "off";
  function show(value) {
    look = Object.hasOwn(looks, value) ? value : "";
    if (look) document.documentElement.dataset.look = look;
    else delete document.documentElement.dataset.look;
  }
  show(read(lookKey));

  const section = () => `<section class="profile-section" aria-labelledby="profile-comfort">
    <h3 id="profile-comfort">外观与键盘</h3>
    <div class="actions"><label>外观 <select id="look">${Object.entries(looks).map(([value, name]) =>
      option(value, name).replace("<option", value === look ? "<option selected" : "<option")).join("")}</select></label>
      ${colours()}${button("键盘快捷键", "keys-help")}</div>
    <p class="muted">只保存在这个浏览器。</p></section>`;
  // The choice of colours stands beside the title until somebody is connected.
  const colours = () => `<label>配色 <select id="colours">${[...$("theme").options].map(entry =>
    option(entry.getAttribute("value"), entry.textContent).replace("<option", entry.getAttribute("value") === $("theme").value ? "<option selected" : "<option")).join("")}</select></label>`;

  const lists = [
    ["随处可用", [["⌘K 或 Ctrl K", "搜索书架"], ["1 2 3 4", "今天、书架、复盘、我的"], ["/", "搜索书架"]]],
    ["书架和今天", [["J K", "下一篇、上一篇"], ["回车", "打开选中的一篇"], ["S", "加或取消星标"], ["L", "加入或移出稍后再读"], ["N", "收录"], ["?", "打开这张表"]]],
    ["阅读时", [["S", "加或取消星标"], ["L", "加入或移出稍后再读"], ["M", "标为已读或未读"], ["O", "目录"], ["F", "专注"], ["Esc", "退出专注，再按返回列表"]]]
  ];
  // A window that opens while something is running could not be closed again.
  const help = () => host.busy() || modal("键盘快捷键", `${lists.map(([name, rows]) => `<h3>${name}</h3><dl class="keys">${rows.map(([key, what]) =>
    `<div><dt><kbd>${esc(key)}</kbd></dt><dd>${esc(what)}</dd></div>`).join("")}</dl>`).join("")}
    <label class="keys-single"><input id="keys-single" type="checkbox"${single ? " checked" : ""}> 使用单个字母和数字的快捷键</label>
    <p class="muted">在输入框里打字时不起作用。读屏或语音输入容易误触时可以关掉，⌘K、Ctrl K 和 Esc 仍然可用。</p>`);

  document.addEventListener("change", ({ target }) => {
    if (target.id === "look") { show(target.value); keep(lookKey, look); }
    if (target.id === "colours") {
      $("theme").value = target.value;
      $("theme").dispatchEvent(new Event("change", { bubbles: true }));
    }
    if (target.id === "keys-single") { single = target.checked; keep(keysKey, single ? "" : "off"); }
  });

  // A shortcut does what the button on screen does, so it is never more than what the page offers.
  function press(place, selector) {
    // What stands under 更多 works while that is closed.
    const found = [...place.querySelectorAll(selector)].find(el => !el.disabled && !el.hidden && !el.closest("[hidden]:not(#reader-more), [inert]"));
    found?.click();
    return Boolean(found);
  }
  const typing = el => Boolean(el?.closest?.("input:not([type=checkbox]):not([type=range]), textarea, select, [contenteditable]"));

  function move(step) {
    const rows = [...$("main-list").querySelectorAll(".shelf-page .open")];
    const at = rows.findIndex(open => open === document.activeElement || open.closest(".shelf-row")?.contains(document.activeElement));
    const next = rows[at < 0 ? (step > 0 ? 0 : rows.length - 1) : at + step];
    next?.focus();
    next?.scrollIntoView?.({ block: "nearest" });
    return rows.length > 0;
  }

  function inReader(key) {
    const place = $("dialog"), flag = { s: "starred", l: "later", m: "read" }[key];
    if (flag) return press(place, `[data-action="reader-flag"][data-value="${flag}"]`);
    if (key === "o") return press(place, "#reader-outline-toggle") || host.contents();
    return key === "f" && press(place, "#reader-focus");
  }

  function onList(key) {
    const flag = { s: "starred", l: "later" }[key];
    if (flag) {
      const row = document.activeElement?.closest?.(".shelf-row");
      return Boolean(row) && press(row, `[data-action="shelf-flag"][data-value$='"${flag}"]']`);
    }
    if (key === "j" || key === "k") return move(key === "j" ? 1 : -1);
    if (key === "n") return press(document, "#capture");
    if (key === "?" || key === "？") { help(); return true; }
    return false;
  }

  function search() {
    early = "";
    sent = false;
    typedAt = Date.now();
    // Text from an input method would still go into a note, and Enter would press the button with the focus.
    if ($("dialog").open) {
      document.getElementById("dialog-title")?.focus();
      globalThis.getSelection?.()?.removeAllRanges?.();
    }
    const started = host.search(() => {
      const found = { words: early, sent };
      early = null;
      return found;
    });
    if (!started) early = null;
    return started;
  }

  function collect(event) {
    typedAt = Date.now();
    if (event.key === "Enter") sent = true;
    else if (sent) return event.preventDefault();
    else if (event.key.length === 1) early += event.key;
    else if (event.key === "Backspace") early = [...early].slice(0, -1).join("");
    else return;
    event.preventDefault();
  }

  document.addEventListener("keydown", event => {
    if (event.defaultPrevented || event.isComposing || event.keyCode === 229 || !host.connected()) return;
    const page = $("dialog").classList.contains("as-page");
    // A window that asks something has the keyboard for itself.
    if ($("dialog").open && !page) return;
    const key = event.key.length === 1 ? event.key.toLowerCase() : event.key;
    const plain = !event.metaKey && !event.ctrlKey && !event.altKey;
    if (host.leaving()) {
      if (early !== null && (plain || key === "k")) plain ? collect(event) : event.preventDefault();
      return;
    }
    // The article could not be left. The rest of the words must not turn into shortcuts.
    if (early !== null) {
      if (plain && !typing(event.target) && Date.now() - typedAt < 1000) return collect(event);
      early = null;
    }
    // On a Mac, Ctrl K deletes to the end of the line.
    if (key === "k" && event.ctrlKey && mac && typing(event.target)) return;
    if (key === "k" && (event.metaKey !== event.ctrlKey) && !event.altKey && !event.shiftKey) {
      if (!host.busy() && !host.mayLeave() || search()) event.preventDefault();
      return;
    }
    if (!single || event.metaKey || event.ctrlKey || event.altKey || event.repeat && !["j", "k"].includes(key) || typing(event.target)) return;
    const views = { 1: ["today"], 2: ["shelf"], 3: ["lookback", "review"], 4: ["profile"] };
    // A service with the newer 复盘 names it differently.
    const place = Object.hasOwn(views, key) ? views[key].map(name => `[data-value="${name}"]`).join(",") : "";
    const tab = place ? $("navigation").querySelector(place) : null;
    if (!host.busy() && (key === "/" || tab && tab.getAttribute("aria-current") !== "page") && !host.mayLeave()) return event.preventDefault();
    const done = key === "/" ? search() : place ? press($("navigation"), place) :
      $("dialog").open ? inReader(key) : onList(key);
    if (done) event.preventDefault();
  });

  return { section, act: action => { if (action !== "keys-help") return false; help(); return true; } };
};
