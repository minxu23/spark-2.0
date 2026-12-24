// 收录 and 整理: links, quick notes, editing an own article, its category and source, and the bin.
// Unsaved text lives in this page only. Closing a form keeps it, ending the session drops it.
globalThis.createEditor = host => {
  const { $, esc, button, option, modal, notify, post, run } = host;
  const categories = ["信息", "播客", "会议", "论文", "剪藏", "随手记", "简报", "报告"];
  const longest = 2 * 1024 * 1024;
  const refusals = {
    attachment_limit: "附件超过上限。", storage_limit: "你的存储空间已满。请腾出空间，或请管理员提高上限。",
    not_owner: "只能修改自己的文章。", not_found: "文章已不可用。"
  };

  let note = null;              // The one quick note being written.
  const edits = new Map();      // One draft per article, by its id.
  let open = null;              // The draft whose form is on screen.
  let bin = null, ticket = 0;

  const labels = () => host.capabilities()?.library?.labels === true;
  const blankNote = () => ({ id: "note-" + crypto.randomUUID(), base: 0, title: "", body: "", category: "随手记", pending: null });
  const changed = draft => draft.pending !== null || (draft === note ? Boolean(draft.title.trim() || draft.body.trim())
    : draft.title !== draft.saved.title || draft.body !== draft.saved.body);
  const unsaved = () => Boolean(note && changed(note)) || [...edits.values()].some(changed);

  // ---- Saving

  const contentOf = ({ id, title, body, category }) => ({ id, title, body, ...(category !== undefined && labels() ? { category } : {}) });

  async function put(draft) {
    try {
      const reply = await post("put", draft.pending);
      if (reply.id !== draft.id || reply.rev !== draft.pending.base + 1) throw new Error("invalid receipt");
      draft.base = reply.rev;
      draft.pending = null;
    } catch (error) {
      // Without an answer the text may have arrived. The same request is sent again before any other.
      if (!host.offline(error)) draft.pending = null;
      throw error;
    }
  }
  async function store(draft, content) {
    if (draft.pending) {
      const { base, request, ...sent } = draft.pending;
      await put(draft);
      if (JSON.stringify(sent) === JSON.stringify(content)) return;
    }
    draft.pending = { ...content, base: draft.base, request: crypto.randomUUID() };
    await put(draft);
  }

  // ---- 收录

  function tabs(current) {
    const names = [...(host.canClip() ? [["link", "网页链接"]] : []), ["note", "随手记"], ...(host.canImport() ? [["file", "导入文稿"]] : [])];
    return `<div class="actions editor-tabs" role="group" aria-label="收录方式">${names.map(([key, name]) =>
      `<button type="button" data-action="capture" data-value="${key}" aria-pressed="${key === current}">${name}</button>`).join("")}</div>`;
  }

  function capture(tab = "") {
    const chosen = tab || (note && changed(note) ? "note" : host.canClip() ? "link" : "note");
    if (chosen === "file") return host.importFile();
    if (chosen === "link") return linkForm();
    noteForm();
  }

  function linkForm() {
    modal("收录", `${tabs("link")}<form id="clip-form">
      <label>链接<textarea name="urls" rows="5" placeholder="每行一个 HTTPS 地址" required></textarea></label>
      </form><p>网页会立即抓取正文，存到你的书架。节目要先确认模型和费用。不会建立订阅。</p>`,
      button("取消", "close") + '<button class="primary" form="clip-form">收录</button>');
    $("clip-form").addEventListener("submit", event => {
      event.preventDefault();
      host.clip(new FormData(event.currentTarget).get("urls").split(/\r?\n/).map(value => value.trim()).filter(Boolean));
    });
  }

  const categoryChoice = (value, none = false) => `<label>分类<select name="category">${none ? option("", "未分类") : ""}${categories.map(name =>
    option(name, name).replace("<option", name === value ? "<option selected" : "<option")).join("")}</select></label>`;

  // Every keystroke goes to the draft, so a closed form loses nothing.
  function follow(form, draft) {
    open = draft;
    const take = () => {
      for (const name of ["title", "body", "category"]) {
        const field = form.querySelector(`[name="${name}"]`);
        if (field) draft[name] = field.value;
      }
    };
    form.addEventListener("input", take);
    form.addEventListener("change", take);
  }
  const show = (form, draft) => {
    form.querySelector('[name="title"]').value = draft.title;
    form.querySelector('[name="body"]').value = draft.body;
  };

  function noteForm() {
    note ??= blankNote();
    modal("收录", `${tabs("note")}<form id="note-form" class="editor">
      <label>标题（可以不写）<input name="title" maxlength="200"></label>
      <label>内容<textarea name="body" rows="10" placeholder="支持 Markdown" required></textarea></label>
      ${labels() ? categoryChoice(note.category) : ""}</form>`,
      button("取消", "close") + (changed(note) ? button("清空", "note-discard") : "") + '<button class="primary" form="note-form">保存到书架</button>');
    const form = $("note-form");
    show(form, note);
    follow(form, note);
    form.querySelector('[name="body"]').focus();
    form.addEventListener("submit", event => {
      event.preventDefault();
      saveNote();
    });
  }

  function saveNote() {
    const draft = note;
    const body = draft.body.trim();
    if (!body) return notify("请先写内容。", true);
    if (tooLong(body)) return;
    const first = body.split("\n").find(line => line.trim()).replace(/^[#>\s*+-]+/, "").trim();
    const title = draft.title.trim() || ([...first].length > 40 ? [...first].slice(0, 40).join("") + "…" : first) || "随手记";
    // A heading that became the title is not shown twice.
    const rest = body.replace(/^#{1,6}\s[^\n]*\n+/, "");
    const text = !draft.title.trim() && first === title && rest.trim() && rest !== body ? rest : body;
    run(async () => {
      await store(draft, contentOf({ ...draft, title, body: text }));
      note = null;
      $("dialog").close();
      host.added();
      notify("已保存到书架。");
    }, explain);
  }

  const tooLong = body => {
    if (new TextEncoder().encode(body).length <= longest) return false;
    notify("正文超过 2 MB，请拆成几篇。", true);
    return true;
  };
  const explain = error => {
    if (host.offline(error)) return "内容还在这里，可以再次保存，不会重复。";
    return refusals[error.message] ? ` ${refusals[error.message]}` : "";
  };

  // ---- Editing an own article

  function edit(id) {
    if (edits.has(id) && changed(edits.get(id))) return editForm(edits.get(id));
    edits.delete(id); // Nothing was written, so the latest text is read.
    const active = ticket;
    run(async () => {
      const doc = await post("read", { id });
      if (active !== ticket) return;
      if (doc.id !== id || typeof doc.body !== "string" || !Number.isInteger(doc.rev)) throw new Error("invalid document");
      if (doc.owner !== host.capabilities().member || doc.archived) return notify("只能修改自己书架上的文章。", true);
      const draft = { id, base: doc.rev, title: doc.title, body: doc.body, shared: doc.shared === true, pending: null,
        saved: { title: doc.title, body: doc.body } };
      edits.set(id, draft);
      editForm(draft);
    });
  }

  function editForm(draft, { conflict = false } = {}) {
    modal("编辑文章", `${conflict ? `<div class="warning"><p>这篇文章在别处改过，还没有保存你的修改。</p>
        <div class="actions">${button("放弃我的修改，读取最新版", "edit-reload", draft.id)}${button("用我的版本覆盖", "edit-overwrite", draft.id)}</div></div>` : ""}
      <div class="actions editor-tabs" role="group" aria-label="编辑方式">${["编辑", "预览"].map((name, index) =>
        `<button type="button" data-action="edit-preview" data-value="${index || ""}" aria-pressed="${!index}">${name}</button>`).join("")}</div>
      <form id="edit-form" class="editor">
        <label>标题<input name="title" maxlength="500" required></label>
        <label>正文（Markdown）<textarea name="body" rows="20" required></textarea></label></form>
      <div id="edit-preview" class="editor-preview" tabindex="0" hidden></div>
      <p>${draft.shared ? "保存后会停止共享，需要时请重新共享。" : ""}改过的段落上的划线会列为「待核对」。</p>`,
      button("稍后再改", "edit-close", draft.id) + button("放弃修改", "edit-discard", draft.id) + '<button class="primary" form="edit-form">保存</button>');
    const form = $("edit-form");
    show(form, draft);
    follow(form, draft);
    form.addEventListener("submit", event => {
      event.preventDefault();
      saveEdit(draft);
    });
  }

  function preview(on) {
    if (!open || !$("edit-form")) return;
    $("edit-form").hidden = on;
    $("edit-preview").hidden = !on;
    // Pictures stay as their names here. The article shows them.
    if (on) $("edit-preview").innerHTML = host.preview(open.body);
    for (const control of $("dialog").querySelectorAll('[data-action="edit-preview"]')) control.setAttribute("aria-pressed", String(Boolean(control.dataset.value) === on));
  }

  function saveEdit(draft) {
    const title = draft.title.trim();
    if (!title || !draft.body.trim()) return notify("标题和正文都不能为空。", true);
    if (tooLong(draft.body)) return;
    if (!changed(draft)) return leaveEdit(draft.id);
    run(async () => {
      try {
        await store(draft, contentOf({ id: draft.id, title, body: draft.body }));
      } catch (error) {
        if (error.message !== "revision_conflict") throw error;
        editForm(draft, { conflict: true });
        return;
      }
      edits.delete(draft.id);
      $("dialog").close();
      host.added(draft.id);
      notify("已保存。");
      host.reopen(draft.id);
    }, explain);
  }

  function overwrite(draft) {
    run(async () => {
      const versions = await post("versions", { ids: [draft.id] });
      if (!Number.isInteger(versions[draft.id])) return notify("文章已不可用或在废纸篓里。你的修改还在这里，可以复制出来。", true);
      draft.base = versions[draft.id];
      saveLater(draft);
    });
  }
  // The running step has to end before the next one starts.
  const saveLater = draft => setTimeout(() => { if (edits.get(draft.id) === draft) saveEdit(draft); });

  function leaveEdit(id) {
    if (edits.has(id) && !changed(edits.get(id))) edits.delete(id);
    $("dialog").close();
    host.reopen(id);
  }

  // ---- Category and source

  function labelForm(id, { category, source }) {
    modal("分类与来源", `<form id="label-form">${categoryChoice(category, true)}
      <label>来源<input name="source" maxlength="200" list="label-sources"></label>
      <datalist id="label-sources">${host.sources().map(name => `<option value="${esc(name)}"></option>`).join("")}</datalist></form>
      <p>只改书架上的归类，不影响正文、划线和共享。</p>`,
      button("取消", "label-close", id) + '<button class="primary" form="label-form">保存</button>');
    const form = $("label-form");
    form.querySelector('[name="source"]').value = source;
    form.addEventListener("submit", event => {
      event.preventDefault();
      const chosen = { category: form.querySelector('[name="category"]').value, source: form.querySelector('[name="source"]').value.trim() };
      run(async () => {
        await post("label", { id, ...chosen });
        $("dialog").close();
        host.added(id);
        notify("分类已更新。");
        host.reopen(id);
      }, explain);
    });
  }

  // ---- The bin

  function askArchive({ id, title, rev, shared }) {
    modal("移到废纸篓", `<p>「${esc(title)}」会从书架和所有设备上消失，可以随时从废纸篓恢复。</p>
      ${edits.has(id) && changed(edits.get(id)) ? '<p class="error">这篇文章有未保存的修改，会一起丢掉。</p>' : ""}
      ${shared ? "<p>共享会立即停止，恢复后需要重新共享。</p>" : ""}`,
      button("取消", "label-close", id) + button("移到废纸篓", "archive-confirm", JSON.stringify([id, rev]), "primary"));
  }
  function archive(id, rev) {
    run(async () => {
      await post("archive", { id, rev });
      edits.delete(id);
      $("dialog").close();
      host.removed(id);
      bin = null;
      notify("已移到废纸篓。");
    }, explain);
  }

  async function loadBin() {
    const active = ++ticket;
    bin = { items: [], loading: true, error: "" };
    host.rerender();
    try {
      const items = [];
      for (let after = ""; after !== null;) {
        const page = await post("pull", { after });
        if (active !== ticket) return;
        if (!Array.isArray(page?.items) || (page.next !== null && (typeof page.next !== "string" || page.next <= after))) throw new Error("invalid page");
        items.push(...page.items.filter(item => item.archived === true && item.owner === host.capabilities().member));
        after = page.next;
      }
      bin = { items, loading: false, error: "" };
    } catch (error) {
      if (active !== ticket) return;
      if (error.status === 401) return host.lost();
      bin = { items: [], loading: false, error: host.errorText(error) };
    }
    host.rerender();
  }
  function restore(id) {
    const item = bin?.items.find(entry => entry.id === id);
    if (!item) return;
    run(async () => {
      await post("restore", { id, rev: item.rev });
      bin.items = bin.items.filter(entry => entry !== item);
      host.restored(id);
      notify("已恢复到书架。");
    }, explain);
  }
  function renderBin() {
    if (!bin || bin.loading) return '<p class="empty muted" role="status">正在读取废纸篓…</p>';
    if (bin.error) return `<div class="empty"><p role="status">${esc(bin.error)}</p><div class="actions">${button("重试", "bin-reload")}</div></div>`;
    return `<p class="muted">这里只有文章。废纸篓里的内容仍占用存储空间。</p><section class="bucket reading-list" aria-labelledby="workspace-title">${bin.items.map(item =>
      `<div class="row"><div class="title"><h3>${esc(item.title || "未命名")}</h3></div>${button("恢复", "bin-restore", item.id)}</div>`).join("") ||
      '<p class="empty muted">废纸篓是空的。</p>'}</section>`;
  }

  function act(action, value) {
    const draft = edits.get(value);
    switch (action) {
      case "capture": capture(value); return true;
      case "note-discard": note = null; noteForm(); return true;
      case "edit-preview": preview(Boolean(value)); return true;
      case "edit-close": leaveEdit(value); return true;
      case "edit-discard":
        if (draft && changed(draft) && !window.confirm("放弃对这篇文章的修改？")) return true;
        edits.delete(value); leaveEdit(value); return true;
      case "edit-reload": edits.delete(value); edit(value); return true;
      case "edit-overwrite": if (draft) overwrite(draft); return true;
      case "label-close": $("dialog").close(); host.reopen(value); return true;
      case "archive-confirm": archive(...JSON.parse(value)); return true;
      case "bin-reload": loadBin(); return true;
      case "bin-restore": restore(value); return true;
      default: return false;
    }
  }

  // Sharing raises the revision and leaves the text as it was, so a kept draft goes on from there.
  function shared(id, from, to, on) {
    const draft = edits.get(id);
    if (!draft || draft.pending || draft.base !== from) return;
    draft.base = to;
    draft.shared = on;
  }

  return {
    shared, act, capture, edit, labelForm, askArchive, loadBin, renderBin, unsaved, labels,
    drafted: id => edits.has(id) && changed(edits.get(id)),
    available: () => host.canImport(),
    reset: () => { ticket++; note = open = bin = null; edits.clear(); }
  };
};
