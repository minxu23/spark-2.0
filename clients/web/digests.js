// 大会总结, 节目总结 and 专题汇总 of one source. The member's own model writes them and its provider bills the member,
// so what is sent, the model and the estimate are shown before anything starts.
globalThis.createDigests = host => {
  const { $, esc, button, modal, notify, post, run, readingButton, date } = host;
  const kinds = { meeting: "大会总结", show: "节目总结", topic: "专题汇总" };
  const states = { queued: "排队中", running: "正在写", failed: "没有写成", done: "已写好" };
  const problems = {
    summary_kept: "现有的节目总结您划过线、批注、改过，或加了星标、标签、稍后读、读后感，没有再写一份。请先把它另存或删掉，再重新生成。",
    nothing_new: "上次总结之后没有新的单集。需要时可以「全部重写」。", nothing_to_summarize: "这个来源还没有带小结的内容，请先整理单集。",
    material_changed: "选中的内容有变化，请重新勾选。至少选两期。", model_unavailable: "还没有可用的模型，请到「我的 → 整理节目的模型」里选择。",
    terms_changed: "内容或模型在确认期间变了，请核对后再确认一次。", too_many_articles: "已经有几份总结在排队，请等它们写完。",
    storage_limit: "存储空间已满，没有开始。", model_key: "模型的密钥无效，请到「我的」里检查。", model_credit: "模型服务商的账户余额不足。",
    model_limited: "模型服务商限流，请稍后再试。", model_refused: "模型服务商拒绝了请求。", model_answer: "模型的回答不完整，没有采用。",
    model_down: "模型没有回应，请稍后再试。", model_slow: "模型太久没有答完，已不再等待。"
  };
  const most = 60;
  // What is open: { category, source, list, picked, topic, plan, request }.
  let open = null, timer = 0;

  const available = () => host.capabilities()?.digests === true;
  const words = error => problems[error] ?? `没有写成（${error}）。`;
  const here = view => view === open && $("dialog").open && Boolean($("dialog").querySelector("[data-digests]"));
  const failed = error => Object.hasOwn(problems, error.message) ? problems[error.message] : "";

  // A refusal of this kind is said in words; anything else goes the usual way.
  async function ask(work) {
    await run(async () => {
      try { await work(); } catch (error) {
        if (!failed(error)) throw error;
        notify(failed(error), true);
      }
    });
  }

  const read = async view => { view.list = await post("digests", { category: view.category, source: view.source }); };

  function show() {
    const view = open;
    view.confirming = false;
    view.drawn = JSON.stringify(view.list);
    const { pages, tasks, items, topics, listed } = view.list;
    const main = view.category === "会议" ? "meeting" : "show";
    const has = pages.some(page => page.kind === main);
    const busyTask = kind => tasks.some(task => task.kind === kind && (task.state === "queued" || task.state === "running"));
    const generate = (label, kind, full) => button(label, "digest-plan", JSON.stringify([kind, full]), full ? "" : "primary", busyTask(kind));
    modal(view.source, `<div data-digests>
      <p class="muted">共 ${listed} ${view.category === "会议" ? "篇" : "期"}，其中 ${items.length} ${view.category === "会议" ? "篇" : "期"}有小结，可以写进总结。总结是述评，不算单集。</p>
      ${pages.length ? `<h3>已经写好的</h3>${pages.map(page => `<div class="row"><div class="title"><strong>${esc(page.title)}</strong>
        <small>${kinds[page.kind] ?? ""} · ${esc(date(page.updated))}</small></div>${readingButton("doc", page.id)}</div>`).join("")}` : ""}
      ${tasks.some(task => task.state !== "done") ? `<h3>进行中</h3>${tasks.filter(task => task.state !== "done").map(task => `<div class="row"><div class="title">
        <strong>${kinds[task.kind]}${task.topic ? `：${esc(task.topic)}` : ""}</strong>
        <small>${states[task.state] ?? ""}${task.progress ? ` · ${esc(task.progress)}` : ""}</small>
        ${task.error ? `<small class="error">${esc(words(task.error))}</small>` : ""}</div>
        ${button(task.state === "failed" ? "移除" : "停止", "digest-cancel", task.id)}</div>`).join("")}` : ""}
      <div class="actions">${generate(has ? `更新${kinds[main]}` : `写${kinds[main]}`, main, main === "meeting" && has)}
        ${main === "show" && has ? generate("全部重写", "show", true) : ""}</div>
      ${items.length > 1 ? `<details ${view.picked.size ? "open" : ""}><summary>专题汇总：挑几期写一篇</summary>
        ${topics.length ? `<p>节目总结里的主线：${topics.map((topic, index) => button(topic.name, "digest-topic", String(index), "link")).join(" ")}</p>` : ""}
        <label>专题名（可以不填，由模型起名）<input id="digest-topic" maxlength="80" value="${esc(view.topic)}"></label>
        <div class="digest-list">${items.map(item => `<label class="automation-choice"><input type="checkbox" data-digest-item="${esc(item.ref)}" ${view.picked.has(item.ref) ? "checked" : ""}>
          ${item.day ? `${esc(item.day)} · ` : ""}${esc(item.title)}</label>`).join("")}</div>
        <div class="actions">${button("写专题汇总", "digest-plan", JSON.stringify(["topic", false]), "primary", busyTask("topic"))}</div></details>` : ""}
    </div>`);
    follow(view);
  }

  // While something is being written, the list is read again. What is chosen stays.
  function follow(view) {
    clearTimeout(timer);
    if (!view.list.tasks.some(task => task.state === "queued" || task.state === "running")) return;
    timer = setTimeout(async () => {
      if (!here(view) || view.confirming) return;
      try { await read(view); } catch (error) { if (error.status === 401) host.lost(); else follow(view); return; }
      // Nothing is drawn over a confirmation, nor where nothing changed, and what is chosen is taken along.
      if (!here(view) || view.confirming) return;
      if (JSON.stringify(view.list) === view.drawn) follow(view);
      else { keep(); show(); }
    }, 5000);
  }

  const reload = () => ask(async () => {
    const view = open;
    await read(view);
    if (view === open) show();
  });

  function start(category, source) {
    open = { category, source, list: null, picked: new Set(), topic: "", request: null, plan: null };
    return reload();
  }

  function keep() {
    const name = $("digest-topic");
    if (name) open.topic = name.value.trim();
    const boxes = $("dialog").querySelectorAll("[data-digest-item]");
    if (boxes.length) open.picked = new Set([...boxes].filter(box => box.checked).map(box => box.dataset.digestItem));
  }

  function plan(kind, full) {
    const view = open;
    keep();
    if (kind === "topic" && (view.picked.size < 2 || view.picked.size > most)) {
      notify(`请勾选 2 到 ${most} 期。`, true);
      return;
    }
    const request = { category: view.category, source: view.source, kind,
      ...(kind === "topic" ? { topic: view.topic, items: view.list.items.map(item => item.ref).filter(ref => view.picked.has(ref)) } : {}),
      ...(full && kind === "show" ? { full: true } : {}) };
    return ask(async () => {
      const offer = await post("digest_plan", request);
      if (view !== open) return;
      view.request = request;
      view.plan = offer.plan;
      confirm(view, offer);
    });
  }

  const count = value => Number(value).toLocaleString("en-US");
  function confirm(view, offer) {
    const kind = view.request.kind;
    view.confirming = true;
    clearTimeout(timer);
    modal(`确认写${kinds[kind]}`, `<div data-digests><p>${esc(view.source)}</p>
      <ul><li>模型：${esc(offer.model)}（费用由您的模型账户支付）</li>
        <li>发送 ${offer.sent} ${view.category === "会议" ? "篇" : "期"}的标题和小结，不含您的划线、批注和笔记${offer.update ? "，在现有总结上更新" : ""}</li>
        <li>调用 ${offer.calls} 次，格式不对时最多 ${offer.mostCalls} 次</li>
        <li>约 ${count(offer.inputTokens)} 输入、${count(offer.outputTokens)} 输出 token</li>
        <li>${offer.usd === undefined ? "这个模型没有记录价格，费用按服务商账单" : `估计 $${offer.usd}，最多 $${offer.mostUsd}`}</li></ul>
      ${offer.replaces ? "<p>写好后替换现有的一份，旧稿进废纸篓。</p>" : ""}</div>`,
      button("返回", "digest-back") + button("确认生成", "digest-start", "", "primary"));
  }

  function act(action, value) {
    if (action === "digests") {
      if (available()) start(...JSON.parse(value));
      return true;
    }
    if (!action.startsWith("digest-")) return false;
    if (!open) return true;
    const view = open;
    if (action === "digest-plan") plan(...JSON.parse(value));
    else if (action === "digest-back") show();
    else if (action === "digest-start") ask(async () => {
      try {
        await post("digest_start", { ...view.request, plan: view.plan });
      } catch (error) {
        if (error.message !== "terms_changed") throw error;
        const offer = await post("digest_plan", view.request);
        view.plan = offer.plan;
        confirm(view, offer);
        throw error;
      }
      await read(view);
      if (view === open) show();
    });
    else if (action === "digest-cancel") ask(async () => {
      keep();
      await post("digest_cancel", { id: value });
      await read(view);
      if (view === open) show();
    });
    else if (action === "digest-topic") {
      keep();
      const theme = view.list.topics[Number(value)];
      if (theme) { view.topic = theme.name; view.picked = new Set(theme.items.slice(0, most)); show(); }
    }
    return true;
  }

  return { act };
};
