// Who may read what: sharing one article, members of the workspace, and the member's own Cloud account.
// The service decides every question again. Hiding a control here is only a courtesy.
globalThis.createAccess = host => {
  const { $, esc, button, option, date, notify, post, run } = host;
  const day = 86400;
  const terms = [[3600, "1 小时"], [day, "1 天"], [3 * day, "3 天"], [7 * day, "7 天"]];
  const roles = { owner: "所有者", member: "成员", guest: "访客" };
  const denied = error => [401, 403].includes(error.status);
  const manages = () => host.main(host.capabilities()) && host.capabilities().role === "owner";
  const isTeam = () => host.capabilities()?.service === "team";
  const short = id => id.length > 6 ? `…${id.slice(-6)}` : id;
  const choices = (list, chosen) => list.map(([value, name]) =>
    `<option value="${value}"${value === chosen ? " selected" : ""}>${esc(name)}</option>`).join("");

  const size = bytes => bytes >= 1024 ** 3 ? `${Number((bytes / 1024 ** 3).toFixed(1))} GB` : `${Math.ceil(bytes / 1024 ** 2)} MB`;

  let people = null; // { members, invitations, limit }
  let granted = null; // what one guest may read
  let issued = null; // a code that is shown once

  function copy(text, done, failed) {
    const manual = () => notify(failed, true);
    const clipboard = globalThis.navigator?.clipboard;
    if (!clipboard?.writeText) return manual();
    clipboard.writeText(text).then(() => notify(done), manual);
  }

  // ---- Members

  const listed = (response, valid) => {
    if (!Array.isArray(response?.items) || !response.items.every(valid)) throw host.fail(502, "成员清单格式不匹配");
    return response.items;
  };
  const checked = response => listed(response, item =>
    typeof item?.id === "string" && Object.hasOwn(roles, item.role) && Number.isInteger(item.expires));
  const readMembers = async () => checked(await post("members"));

  async function read() {
    const response = await post("members"), members = checked(response);
    const invitations = listed(await post("invitations"), item => typeof item?.id === "string" && Number.isInteger(item.expires));
    // Only Cloud limits what a member may store.
    people = { members, invitations, limit: Number.isSafeInteger(response.storageLimit) ? response.storageLimit : null };
    // A code that was used or withdrawn has no reason to stay on screen.
    if (issued && !invitations.some(item => item.id === issued.id)) issued = null;
    if (granted && !members.some(item => item.id === granted.id && item.active)) granted = null;
  }

  const enter = () => run(async () => { if (manages()) await read(); });

  function leave() {
    issued = granted = null;
    relayKey = "";
  }

  function change(operation, data, done) {
    return run(async () => {
      if (!host.adopt(await post("capabilities")) || !manages()) return;
      let message = done(await post(operation, data));
      try {
        await read();
      } catch (error) {
        if (denied(error)) throw error;
        message += "名单没有刷新，请点「刷新」核对。";
      }
      notify(message);
    }, async () => {
      // The reply may have been lost after the change was made, so show what the service has now.
      try {
        await read();
        return "名单已刷新，请核对后再操作。";
      } catch {
        return "请点「刷新」核对当前名单。";
      }
    });
  }

  function accept(receipt, title, hint) {
    if (typeof receipt?.id !== "string" || typeof receipt.invitation !== "string") throw host.fail(502, "邀请回执格式不匹配");
    issued = { id: receipt.id, code: receipt.invitation, title, hint };
  }

  const memberState = item => item.deletionState === "pending" ? `已申请注销，${date(item.deletionDueAt)} 前可由本人撤回` :
    item.deletionState === "frozen" ? "已注销冻结" : item.expires ? `访问到 ${date(item.expires)} 为止` : "";

  function memberRow(item, actions) {
    const self = item.id === host.capabilities().member;
    return `<div class="row member-row"><div class="title"><strong>${roles[item.role]}${self ? "（你）" : ""}</strong>
      <small><code>${esc(item.id)}</code>${memberState(item) ? ` · ${esc(memberState(item))}` : ""}</small>
      ${Number.isSafeInteger(item.stored) ? `<small>${item.names?.length ? `广场昵称 ${esc(item.names.join("、"))} · ` : ""}已存 ${size(item.stored)}${
        Number.isSafeInteger(item.storageLimit) ? `，上限 ${size(item.storageLimit)}` : ""}</small>` : ""}</div>
      <div class="actions">${actions}</div></div>
      ${granted?.id === item.id ? renderGranted() : ""}`;
  }

  function renderGranted() {
    const { items, other } = granted;
    return `<div class="panel member-grants" role="status">
      ${items.length ? `<p>你共享给这位访客的文章：</p><ul>${items.map(item =>
        `<li>${esc(item.title)} · 到 ${esc(date(item.expires))}</li>`).join("")}</ul>` : "<p>你没有共享文章给这位访客。</p>"}
      ${other ? `<p class="muted">其他成员另外共享了 ${other} 篇，这里不显示标题。</p>` : ""}
      ${button("收起", "access-granted-close")}</div>`;
  }

  function renderMembers() {
    if (!people) return `<div class="panel empty"><p role="status">还没有读到成员名单。</p>
      <div class="actions">${button("读取名单", "access-refresh")}</div></div>`;
    const { members, invitations, limit } = people;
    const active = members.filter(item => item.active);
    const removed = members.filter(item => !item.active && item.role === "member");
    const ended = members.filter(item => !item.active && item.role === "guest");
    return `${issued ? `<section class="panel issued-code" role="status"><h2>${esc(issued.title)}</h2>
        <p>${esc(issued.hint)}</p><p><code id="access-code">${esc(issued.code)}</code></p>
        <p class="muted">只显示这一次，请只发给本人。</p>
        <div class="actions">${button("复制", "access-copy-code", "", "primary")}${button("隐藏", "access-hide-code")}</div></section>` : ""}
      <section class="panel" aria-labelledby="invite-title"><h2 id="invite-title">邀请</h2>
        <form id="invite-form" class="filters">
          <label>身份 <select name="role">${option("member", "成员")}${option("guest", "访客")}</select></label>
          <label>期限 <select name="seconds">${choices(terms.slice(1), day)}</select></label>
          <button type="submit" class="primary">生成邀请码</button>
        </form>
        <p class="muted">成员有自己的私人空间${isTeam() ? "，也能读共享给整个团队的文章" : ""}，要在期限内加入，加入后不会到期。</p>
        <p class="muted">访客只能读单独共享的文章。期限到了，邀请码和访客账号一起失效。</p>
      </section>
      ${limit === null ? "" : `<section class="panel" aria-labelledby="storage-title"><h2 id="storage-title">存储上限</h2>
        <p>每位成员最多存 ${size(limit)}，单独设过上限的除外。你自己不受限制。</p>
        <p class="muted">到达上限后不能再新增，仍可阅读、改短、归档和撤回。</p>
        <div class="actions">${button("更改", "access-limit")}</div></section>`}
      ${invitations.length ? `<section class="bucket" aria-labelledby="pending-title"><div class="panel"><h2 id="pending-title">还没有使用的邀请</h2></div>
        ${invitations.map(item => `<div class="row"><div class="title"><strong>${item.recovery_member ?
          `恢复成员 ${esc(short(item.recovery_member))}` : `邀请${roles[item.role] ?? ""}`}</strong><small>到 ${esc(date(item.expires))}</small></div>
          <div class="actions">${button("撤回", "access-withdraw", item.id)}</div></div>`).join("")}</section>` : ""}
      <section class="bucket" aria-labelledby="active-title"><div class="panel"><h2 id="active-title">当前成员 · ${active.length} 人</h2>
        <p class="muted">这里只有身份和访问状态，看不到别人的私人资料。请让对方在「我的」复制编号，核对是谁。</p></div>
        ${active.map(item => memberRow(item, item.role === "owner" ? limit === null ? "" : button("昵称归属", "access-name", item.id) :
          (item.role === "guest" ? button("查看授权", "access-granted", item.id) :
            limit === null ? "" : button("存储上限", "access-limit", item.id) + button("昵称归属", "access-name", item.id)) +
          button(item.role === "guest" ? "结束访问" : "移除", "access-revoke", item.id))).join("")}</section>
      ${removed.length ? `<section class="bucket" aria-labelledby="removed-title"><div class="panel"><h2 id="removed-title">已移除的成员</h2>
        <p class="muted">私人资料仍然保留。恢复需要对方提供原来的访问令牌。</p></div>
        ${removed.map(item => memberRow(item, item.expires ? "" : button("恢复", "access-recover", item.id))).join("")}</section>` : ""}
      ${ended.length ? `<details class="bucket saved"><summary>已结束的访客 ${ended.length} 人</summary>
        ${ended.map(item => `<div class="row"><div class="title"><small><code>${esc(item.id)}</code></small></div></div>`).join("")}</details>` : ""}`;
  }

  // The service refuses a stale revision, so a decision about an earlier state never applies to a later one.
  const target = item => ({ id: item.id, ...(Number.isInteger(item.rev) ? { rev: item.rev } : {}) });

  function invite(form) {
    const role = form.querySelector('[name="role"]').value, seconds = Number(form.querySelector('[name="seconds"]').value);
    change("invite", { role, seconds }, receipt => {
      accept(receipt, `${roles[role]}邀请码`, "对方打开这个网址，在「收到了邀请码」里填写。");
      return "已生成邀请码。";
    });
  }

  function revoke(item) {
    const guest = item.role === "guest";
    if (!window.confirm(guest ? `结束访客 ${short(item.id)} 的访问？对方立即不能再打开任何文章。访客不能恢复，只能重新邀请。` :
      `移除成员 ${short(item.id)}？对方立即不能登录，配对的手机也会断开，双方之间的共享会收回，未完成的任务会取消。私人资料会保留，以后可以恢复。`)) return;
    change("revoke", target(item), receipt => {
      if (receipt?.revoked !== true) throw host.fail(502, "移除回执格式不匹配");
      return guest ? "已结束访客的访问。" : "已移除成员，私人资料已保留。";
    });
  }

  // Without a person this is the limit that everybody has.
  function askLimit(person) {
    const now = person ? person.storageOwn ? person.storageLimit : null : people.limit;
    host.modal(person ? `成员 ${short(person.id)} 的存储上限` : "每位成员的存储上限", `<form id="limit-form" data-id="${esc(person?.id ?? "")}">
      <label>上限（GB）<input name="size" type="number" min="0" max="1000000" step="any" value="${now === null ? "" : now / 1024 ** 3}"></label>
      <p class="muted">${person ? `留空则与其他成员相同，现在是 ${size(people.limit)}。` : "留空则恢复默认值。单独设过上限的成员不变。"}低于已存的大小时，资料不会删除，只是不能再新增。</p></form>`,
      button("取消", "close") + '<button type="submit" class="primary" form="limit-form">保存</button>');
  }

  function askName(person) {
    host.modal(person.id === host.capabilities().member ? "把昵称收归自己" : "把昵称判给这位成员", `<form id="name-form" data-id="${esc(person.id)}">
      <p>有人占用或冒用昵称时，可以在这里改正。以后只有成员 ${esc(short(person.id))} 能用这个昵称和相近的昵称。</p>
      <label>昵称<input name="nickname" maxlength="64" required></label>
      <p class="muted">其他人用这个昵称发过的内容不会改动，需要的话请到广场下架。</p></form>`,
      button("取消", "close") + '<button type="submit" class="primary" form="name-form">确认</button>');
  }

  function showGranted(id) {
    run(async () => {
      granted = null;
      const response = await post("guest_access", { id });
      if (!Array.isArray(response.items) || !Number.isInteger(response.other_count)) throw host.fail(502, "访客授权格式不匹配");
      granted = { id, items: response.items, other: response.other_count };
    });
  }

  // ---- Sharing one article, inside the reader

  const shares = reader => host.main(host.capabilities()) && reader?.kind === "doc" && Boolean(reader.data) &&
    reader.data.owner === host.capabilities().member;

  async function openShare(reader) {
    if (!shares(reader)) return;
    const state = reader.share = { loading: true };
    renderShare(reader);
    try {
      const found = await post("sharing", { id: reader.id });
      if (!["private", "team", "member"].includes(found.scope) || !Array.isArray(found.members)) throw host.fail(502, "共享状态格式不匹配");
      // Only the owner of the workspace may see the list. Others name the recipient by number.
      const members = manages() ? (await readMembers()).filter(item => item.active && item.id !== host.capabilities().member &&
        !["pending", "frozen"].includes(item.deletionState)) : null;
      Object.assign(state, { loading: false, found, members });
    } catch (error) {
      if (reader.share !== state || !host.current(reader)) return;
      if (error.status === 401) return host.lost();
      Object.assign(state, { loading: false, error: true });
    }
    if (reader.share === state && host.current(reader)) renderShare(reader);
  }

  function shareState({ scope, members }) {
    if (scope === "private") return "现在只有你自己能读。";
    if (scope === "team") return "现在整个团队都能读，包括以后加入的成员。访客不能读。";
    const waiting = members.filter(item => item.suspended).length;
    return `现在共享给 ${members.length} 人，到 ${date(Math.max(...members.map(item => item.expires)))} 为止。` +
      (waiting ? `其中 ${waiting} 人申请了注销，暂时不能读。更改共享后不再包括他们。` : "");
  }

  function renderShare(reader) {
    const panel = $("reader-share"), state = reader.share;
    if (!panel || !shares(reader) || !state) return;
    if (state.loading) { panel.innerHTML = '<p role="status">正在读取共享状态…</p>'; return; }
    if (state.error) { panel.innerHTML = `<p role="status">没有读到共享状态。</p>${button("重试", "access-share-reload")}`; return; }
    const { found, members } = state;
    const chosen = new Set(found.members.filter(item => !item.suspended).map(item => item.id));
    const scopes = [["private", "只有自己"], ...(isTeam() ? [["team", "整个团队"]] : []), ["member", "指定的人"]];
    panel.innerHTML = `<p role="status" id="share-state">${esc(shareState(found))}</p>
      <form id="reader-share-form">
        <fieldset><legend>谁可以读</legend>${scopes.map(([value, name]) =>
          `<label class="check-line"><input type="radio" name="scope" value="${value}"${value === found.scope ? " checked" : ""}> ${name}</label>`).join("")}</fieldset>
        ${members ? `<fieldset class="share-people"><legend>指定的人</legend>${members.length ? members.map(item =>
          `<label class="check-line"><input type="checkbox" name="person" value="${esc(item.id)}"${chosen.has(item.id) ? " checked" : ""}>
            <span>${roles[item.role]} <code>${esc(item.id)}</code></span></label>`).join("") :
          '<p class="muted">还没有其他人。可以先到「我的 → 成员管理」邀请。</p>'}</fieldset>` :
          `<label class="share-people">指定的人的编号，每行一个。对方可以在「我的」复制自己的编号。
            <textarea name="people" rows="3" spellcheck="false">${esc([...chosen].join("\n"))}</textarea></label>`}
        <label class="share-people">可以读多久 <select name="seconds">${choices(terms, day)}</select></label>
        <p class="muted">共享正文和附件，不包括你的划线、批注和个人状态。每次更改都会替换之前的共享，编辑正文后共享会失效。</p>
        <div class="actions"><button type="submit" class="primary">更改共享</button></div>
      </form>`;
  }

  function chosenPeople(form) {
    const field = form.querySelector('[name="people"]');
    const ids = field ? field.value.split(/[\s,，、;；]+/).filter(Boolean) :
      [...form.querySelectorAll('[name="person"]')].filter(box => box.checked).map(box => box.value);
    return [...new Set(ids)];
  }

  async function share(reader) {
    if (!reader || !host.current(reader) || !shares(reader) || reader.share?.found === undefined) return;
    const form = $("reader-share-form");
    const scope = [...form.querySelectorAll('[name="scope"]')].find(box => box.checked)?.value;
    const members = scope === "member" ? chosenPeople(form) : [];
    const seconds = Number(form.querySelector('[name="seconds"]').value);
    if (!scope) return;
    if (scope === "private" && reader.share.found.scope === "private") {
      // Another window may have shared it since this was read.
      await openShare(reader);
      if (!host.current(reader) || !reader.share?.found) return;
      return reader.share.found.scope === "private" ? notify("现在就只有你自己能读，不需要更改。") :
        notify("共享状态已在别处更改，请核对后重新选择。", true);
    }
    if (scope === "member" && !members.length) return notify("请先选择或填写可以读的人。", true);
    if (members.length > 100) return notify("一次最多共享给 100 人。", true);
    if (members.includes(host.capabilities().member)) return notify("不需要共享给自己，请去掉自己的编号。", true);
    if (!host.settled(reader)) return notify("这篇文章有没保存的批注或个人状态。请先保存或取消，再更改共享。", true);
    const term = terms.find(([value]) => value === seconds)?.[1];
    const title = reader.data.title;
    if (!window.confirm(scope === "private" ? `收回《${title}》的共享？其他人立即不能再打开。对方已经保存的副本收不回来。` :
      scope === "team" ? `把《${title}》共享给整个团队？现在和以后加入的成员都能读正文和附件。` :
        `把《${title}》共享给 ${members.length} 人，${term}后失效？他们能读正文和附件。\n${members.map(short).join("、")}`)) return;
    let held = false, sent = false;
    await run(async () => {
      try {
        if (!host.adopt(await post("capabilities")) || !host.current(reader) || !shares(reader)) return;
        held = await host.hold(reader);
        if (!held) {
          if (host.current(reader)) notify("正在保存阅读进度，请稍后再试。", true);
          return;
        }
        sent = true;
        const receipt = await post("share", { id: reader.id, rev: reader.data.rev, scope,
          ...(scope === "member" ? { members, seconds } : {}) });
        if (!Number.isSafeInteger(receipt.rev) || receipt.scope !== scope) throw host.fail(502, "共享回执格式不匹配");
        reader.saving = held = false;
        await host.reopen(reader, receipt.rev, scope !== "private");
        if (!host.current(reader)) return;
        notify(scope === "private" ? "已收回共享。" : "已更改共享。");
      } finally {
        if (held) reader.saving = false;
      }
    }, error => !sent ? "共享没有更改。" :
      error.status === 400 ? "有编号不存在或已经失效，共享没有更改。" :
      error.status === 409 ? "这篇文章在别处有更改，请关闭后重新打开。" :
      host.offline(error) ? "不确定共享是否已经更改，请关闭后重新打开这篇文章核对。" : "请关闭后重新打开这篇文章核对。");
  }

  // ---- The model that works on this member's episodes

  const picksModel = () => host.main(host.capabilities()) && host.capabilities().memberModels === true;
  const providers = [["openrouter", "OpenRouter"], ["anthropic", "Anthropic"], ["compatible", "其他（兼容 OpenAI 接口）"]];
  const modelProblems = { model_key: "密钥无效。", model_credit: "账户余额不足。", model_limited: "服务商限流，请稍后再试。",
    model_refused: "服务商拒绝了请求，请检查模型名称和地址。", model_answer: "模型的回答不合格，建议换一个模型。", model_down: "服务商连不上，请稍后再试。" };

  function renderModel() {
    if (!picksModel()) return "";
    const terms = host.capabilities().episodeTerms;
    return `<section class="profile-section" aria-labelledby="profile-model">
      <h3 id="profile-model">整理节目的模型</h3>
      <p>${terms?.paidModel === true ? `现在使用 <strong>${esc(terms.model)}</strong>` : "还没有选模型，节目只存文字稿，不翻译也不写小结。"}</p>
      <div class="actions">${button(terms?.paidModel === true ? "更改" : "选择模型", "model-edit")}
        ${terms?.paidModel === true ? button("测试", "model-test") + button("移除", "model-remove") : ""}</div>
    </section>`;
  }

  function editModel() {
    run(async () => {
      const now = await post("model_settings");
      if (typeof now.provider !== "string" || typeof now.model !== "string" || typeof now.base !== "string") throw host.fail(502, "模型设置格式不匹配");
      host.modal("整理节目的模型", `<form id="model-form" autocomplete="off" data-saved="${now.saved ? esc(now.provider + " " + now.base) : ""}">
        <label>服务商 <select name="provider">${choices(providers, now.provider || "openrouter")}</select></label>
        <label>模型名称，按服务商的写法 <input name="model" maxlength="200" required spellcheck="false" value="${esc(now.model)}"></label>
        <label id="model-base">接口地址，以 https:// 开头 <input name="base" maxlength="500" spellcheck="false" value="${esc(now.base)}"></label>
        <label>密钥 <input name="key" type="password" maxlength="1000" autocomplete="off" spellcheck="false"
          placeholder="${now.saved ? "已保存，不改就留空" : ""}"></label>
        <label><span><input type="checkbox" name="automatic"${now.automatic ? " checked" : ""}> 自动加工的节目也用它翻译和写小结</span></label>
        <p class="muted">文字稿会发给这个服务商，费用由服务商向你收取。密钥存在这台服务器上，管理员有办法读到，建议单独建一把并设好限额。</p></form>`,
        button("取消", "close") + '<button type="submit" class="primary" form="model-form">保存</button>');
      showBase();
    });
  }

  function showBase() {
    const form = $("model-form");
    if (form) $("model-base").hidden = form.querySelector('[name="provider"]').value !== "compatible";
  }
  $("dialog").addEventListener("change", showBase);
  $("dialog").addEventListener("submit", event => {
    const form = event.target;
    if (form.id !== "model-form") return;
    event.preventDefault();
    const field = name => form.querySelector(`[name="${name}"]`), text = name => field(name).value.trim();
    const provider = field("provider").value, base = provider === "compatible" ? text("base").replace(/\/+$/, "") : "";
    const model = text("model"), key = text("key"), automatic = field("automatic").checked === true;
    if (!model) return notify("请填写模型名称。", true);
    if (provider === "compatible" && !base) return notify("请填写接口地址。", true);
    if (!key && form.dataset.saved !== `${provider} ${base}`) return notify("请填写这个服务商的密钥。", true);
    run(async () => {
      const saved = await post("model_save", { provider, model, base, automatic, ...(key ? { key } : {}) });
      if (saved.saved !== true || saved.model !== model) throw host.fail(502, "模型设置回执不匹配");
      field("key").value = "";
      $("dialog").close();
      if (host.adopt(await post("capabilities"))) notify("已保存。可以点「测试」确认能用，测试会产生一次很小的调用费用。");
    });
  });

  function testModel() {
    run(async () => {
      const { ok, reason } = await post("model_test");
      notify(ok === true ? "模型可以使用。" : `模型不能使用。${modelProblems[reason] ?? "请检查设置。"}`, ok !== true);
    });
  }

  function removeModel() {
    if (!window.confirm("移除模型和保存的密钥？以后的节目只存文字稿。已经写好的小结不变。")) return;
    run(async () => {
      await post("model_remove");
      if (host.adopt(await post("capabilities"))) notify("已移除模型和密钥。");
    });
  }

  // ---- Computers at home that fetch captions for the server

  let relays = null; // { items, waiting, everybody }
  let relayKey = ""; // shown once

  function renderRelays() {
    if (!picksModel()) return "";
    const row = item => `<li><div class="title"><strong>${esc(item.label)}</strong>
      <small class="muted">${item.seen ? `最近联系 ${esc(date(item.seen))}` : "还没有连上"}</small></div>${button("撤销", "relay-remove", item.id)}</li>`;
    return `<section class="profile-section" aria-labelledby="profile-relays">
      <h3 id="profile-relays">代取字幕的电脑</h3>
      <p class="muted">YouTube 常常拦截云服务器。可以让一台常开的 Mac 代取字幕，取到后推送到这里。</p>
      ${relayKey ? `<div class="pairing-ticket" role="status"><p>在那台 Mac 上运行安装程序，填写这把密钥：</p>
        <p><code id="relay-key">${esc(relayKey)}</code></p><p class="muted">只显示这一次。它只能用来代取，不能读你的资料。</p>
        <div class="actions">${button("复制密钥", "relay-copy", "", "primary")}${button("隐藏", "relay-hide")}</div></div>` : ""}
      ${relays ? `${relays.items.length ? `<ul class="device-list">${relays.items.map(row).join("")}</ul>` : "<p>还没有添加。</p>"}
        ${relays.waiting ? `<p>有 ${Number(relays.waiting)} 期节目在等代取。</p>` : ""}
        ${relays.everybody ? '<p class="muted">你添加的电脑会为所有成员代取。它只看到视频编号，看不到是谁提交的。</p>' : ""}` : ""}
      <div class="actions">${button("添加电脑", "relay-add")}${button(relays ? "刷新" : "查看", "relay-list")}</div>
    </section>`;
  }

  async function readRelays() {
    const found = await post("relays");
    listed(found, item => typeof item?.id === "string" && typeof item.label === "string" && Number.isInteger(item.seen));
    relays = found;
  }

  function addRelay() {
    host.modal("添加代取字幕的电脑", `<form id="relay-form"><label>名称，方便以后辨认 <input name="label" maxlength="100" required placeholder="例如：家里的 Mac mini"></label></form>`,
      button("取消", "close") + '<button type="submit" class="primary" form="relay-form">生成密钥</button>');
  }

  $("dialog").addEventListener("submit", event => {
    if (event.target.id !== "relay-form") return;
    event.preventDefault();
    const label = event.target.querySelector('[name="label"]').value.trim();
    if (!label) return notify("请填写名称。", true);
    run(async () => {
      const added = await post("relay_add", { label });
      if (typeof added.key !== "string") throw host.fail(502, "回执格式不匹配");
      relayKey = added.key;
      $("dialog").close();
      await readRelays();
    });
  });

  function removeRelay(id) {
    const relay = relays?.items.find(item => item.id === id);
    if (!relay || !window.confirm(`撤销「${relay.label}」？它立即不能再领任务。那台 Mac 上的程序会自己停下。`)) return;
    run(async () => {
      await post("relay_remove", { id });
      relayKey = "";
      await readRelays();
      notify("已撤销。");
    });
  }

  // ---- The member's own Cloud account

  const ownsAccount = () => host.capabilities()?.accountSelfService === true;

  function renderAccount() {
    return ownsAccount() ? `<section class="profile-section" aria-labelledby="profile-account">
      <h3 id="profile-account">账号</h3>
      <p class="muted">导出包含你未归档的文章正文，和已完成节目的小结、整理稿与要点。不含附件、音视频、批注和别人共享的内容。最多 1000 份，合计 8 MiB。</p>
      <div class="actions">${host.capabilities().memberStorage === true ? button("查看已用空间", "account-storage") : ""}${button("导出我的资料", "account-export")}${button("申请注销…", "account-delete")}</div>
    </section>` : "";
  }

  const crcTable = Array.from({ length: 256 }, (_, index) => {
    let value = index;
    for (let bit = 0; bit < 8; bit++) value = value & 1 ? value >>> 1 ^ 0xedb88320 : value >>> 1;
    return value >>> 0;
  });
  const crc = bytes => {
    let value = 0xffffffff;
    for (const byte of bytes) value = crcTable[(value ^ byte) & 255] ^ value >>> 8;
    return (value ^ 0xffffffff) >>> 0;
  };

  // The archive holds nothing but the promised, uncompressed files in order. Anything else is not saved.
  function unpacked({ zipBase64, documents, programs }) {
    const damaged = () => host.fail(502, "导出文件不完整");
    if (typeof zipBase64 !== "string" || ![documents, programs].every(count => Number.isInteger(count) && count >= 0)) throw damaged();
    let bytes;
    try { bytes = Uint8Array.from(atob(zipBase64), char => char.charCodeAt(0)); } catch { throw damaged(); }
    const view = new DataView(bytes.buffer), names = [];
    for (const [folder, count] of [["documents", documents], ["programs", programs]]) {
      for (let index = 1; index <= count; index++) names.push(`${folder}/${String(index).padStart(4, "0")}.md`);
    }
    let at = 0;
    try {
      for (const name of names) {
        const size = view.getUint32(at + 18, true), start = at + 30 + name.length;
        const found = String.fromCharCode(...bytes.subarray(at + 30, start));
        if (view.getUint32(at, true) !== 0x04034b50 || view.getUint16(at + 8, true) !== 0 || view.getUint32(at + 22, true) !== size ||
            view.getUint16(at + 26, true) !== name.length || view.getUint16(at + 28, true) !== 0 || found !== name ||
            start + size > bytes.length || crc(bytes.subarray(start, start + size)) !== view.getUint32(at + 14, true)) throw damaged();
        at = start + size;
      }
      const end = bytes.length - 22;
      if (view.getUint32(end, true) !== 0x06054b50 || view.getUint16(end + 10, true) !== names.length ||
          view.getUint32(end + 16, true) !== at) throw damaged();
    } catch { throw damaged(); }
    return bytes;
  }

  function exportAccount() {
    run(async () => {
      if (!host.adopt(await post("capabilities")) || !ownsAccount()) return;
      const archive = await post("account_export");
      const today = new Date(), two = value => String(value).padStart(2, "0");
      host.download(unpacked(archive), `Spark 资料 ${today.getFullYear()}-${two(today.getMonth() + 1)}-${two(today.getDate())}.zip`);
      notify(`已导出 ${archive.documents} 篇文章、${archive.programs} 期节目。文件没有加密，请妥善保存。`);
    }, error => error.status === 413 ? "资料超过 1000 份或 8 MiB，不能一次导出。" : "没有导出。");
  }

  function showStorage() {
    run(async () => {
      const { used, limit } = await post("storage");
      if (![used, limit].every(Number.isSafeInteger)) throw host.fail(502, "空间信息格式不匹配");
      notify(`已用 ${size(used)}，上限 ${size(limit)}。${used >= limit ? "已经不能新增，请把文章改短、去掉图片，或请管理员提高上限。" : ""}`);
    });
  }

  function askDeletion() {
    host.modal("申请注销账号？", `<p>提交后立即停止使用：不能再阅读和编辑，配对的手机也不能读，你共享的文章别人打不开，未完成的任务会取消，保存的模型密钥会删除。</p>
      <p>30 天内可以用同一个访问令牌登录撤回，已取消的任务不会自动重跑。到期后账号冻结，由管理员处理，不会自动删除数据。</p>
      <p>提交后就不能导出资料，需要的话请先导出。${host.unsaved() ? "本页没有保存的内容会清空。" : ""}</p>
      <form id="account-delete-form" autocomplete="off"><label>再次输入访问令牌
        <input id="account-delete-token" type="password" required autocomplete="off" spellcheck="false"></label>
        <div class="actions">${button("取消", "close")}<button type="submit">申请注销</button></div></form>`, "");
  }

  $("dialog").addEventListener("submit", event => {
    const form = event.target;
    if (form.id !== "limit-form" && form.id !== "name-form") return;
    event.preventDefault();
    if (!manages()) return;
    const id = form.dataset.id, finish = text => () => { $("dialog").close(); return text; };
    if (form.id === "name-form") {
      const name = form.querySelector('[name="nickname"]').value.trim();
      if (!name) return notify("请填写昵称。", true);
      return change("nickname_assign", { name, id, confirm: true }, finish("昵称已归这位成员。"));
    }
    const text = form.querySelector('[name="size"]').value.trim(), amount = Number(text);
    if (text && !(amount >= 0 && amount <= 1000000)) return notify("请填写 0 到 1000000 之间的数字，或留空。", true);
    change("storage_limit", { ...(id ? { id } : {}), bytes: text ? Math.round(amount * 1024 ** 3) : null }, finish("已更改存储上限。"));
  });

  $("dialog").addEventListener("submit", event => {
    if (event.target.id !== "account-delete-form") return;
    event.preventDefault();
    const field = $("account-delete-token"), primaryToken = field.value.trim();
    field.value = "";
    if (!host.isToken(primaryToken)) return notify("令牌不正确，没有提交。", true);
    run(async () => {
      const state = await post("account_delete_request", { primaryToken, confirm: true });
      host.suspend(state);
    }, () => "不确定申请是否已经提交，请断开后重新连接核对。");
  });

  // A suspended account has no workspace to show. It can only look at its state and take the request back.
  function suspend({ deletionState, deletionDueAt }) {
    const pending = deletionState === "pending";
    $("suspended").hidden = false;
    $("credentials").hidden = true;
    $("suspended-title").textContent = pending ? "账号正在等待注销" : "账号已冻结";
    $("suspended-text").textContent = pending ? `${date(deletionDueAt)} 之前可以撤回，撤回后资料照常使用。已取消的任务不会自动重跑，共享的期限也照常计算。` :
      "撤回的期限已过。资料没有自动删除，请联系管理员处理。";
    $("suspended-cancel").hidden = !pending;
    $("suspended-title").focus();
  }
  $("suspended-cancel").addEventListener("click", async () => {
    let settled = false;
    await run(async () => {
      try {
        await post("account_delete_cancel");
      } catch (error) {
        if (error.status !== 409) throw error; // Already taken back elsewhere.
      }
      settled = true;
    });
    if (settled) host.reconnect();
  });
  $("suspended-refresh").addEventListener("click", () => host.reconnect());

  $("main-list").addEventListener("submit", event => {
    if (event.target.id !== "invite-form") return;
    event.preventDefault();
    if (manages()) invite(event.target);
  });

  function act(action, value) {
    const person = people?.members.find(item => item.id === value);
    switch (action) {
      case "access-copy-id": copy(host.capabilities().member, "已复制你的编号。", `无法自动复制，请手动选择：${host.capabilities().member}`); return true;
      case "access-refresh": enter(); return true;
      case "access-copy-code": if (issued) copy(issued.code, "已复制。", "无法自动复制，请手动选择上面的码。"); return true;
      case "access-hide-code": issued = null; host.rerender(); return true;
      case "access-withdraw":
        if (window.confirm("撤回这个邀请？还没有使用的码会立即失效。")) change("withdraw", { id: value }, () => "已撤回。");
        return true;
      case "access-revoke": if (person) revoke(person); return true;
      case "access-recover":
        if (person) change("recover_member", target(person), receipt => {
          accept(receipt, "成员恢复码", "5 分钟内有效。对方打开这个网址，在「收到了恢复码」里填写它和原来的访问令牌。");
          return "已生成恢复码。";
        });
        return true;
      case "access-granted": if (person) showGranted(value); return true;
      case "access-granted-close": granted = null; host.rerender(); return true;
      case "access-share-reload": if (host.reading()) openShare(host.reading()); return true;
      case "access-limit": if (people && (person || !value)) askLimit(person); return true;
      case "access-name": if (person) askName(person); return true;
      case "relay-list": if (picksModel()) run(readRelays); return true;
      case "relay-add": if (picksModel()) addRelay(); return true;
      case "relay-remove": removeRelay(value); return true;
      case "relay-copy": copy(relayKey, "已复制密钥。", "无法自动复制，请手动选择上面的密钥。"); return true;
      case "relay-hide": relayKey = ""; host.rerender(); return true;
      case "model-edit": if (picksModel()) editModel(); return true;
      case "model-test": if (picksModel()) testModel(); return true;
      case "model-remove": if (picksModel()) removeModel(); return true;
      case "account-storage": if (ownsAccount()) showStorage(); return true;
      case "account-export": if (ownsAccount()) exportAccount(); return true;
      case "account-delete": if (ownsAccount()) askDeletion(); return true;
      default: return false;
    }
  }

  function reset() {
    people = relays = null;
    leave();
    if ($("suspended").hidden) return;
    $("suspended").hidden = true;
    $("credentials").hidden = false;
  }

  return { secret: () => issued !== null || relayKey !== "", manages, enter, leave, renderMembers, shares, openShare, renderShare, share, renderModel, renderRelays, renderAccount, suspend, act, reset };
};
