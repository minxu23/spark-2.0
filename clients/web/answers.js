// 复盘 with a model: questions about the chosen paragraphs, reports on the shelf, and exports.
// The member's own model answers, and its provider bills the member. So every request is shown before it is sent,
// and the same request is repeated after a lost connection, which the service neither asks nor pays twice.
globalThis.createAnswers = host => {
  const { $, esc, button, modal, notify, post } = host;
  const kinds = { answer: "提问", research: "深入分析", report: "写报告" };
  const problems = {
    model_key: "模型的密钥无效，请到「我的」里检查。", model_credit: "模型服务商的账户余额不足。", model_limited: "模型服务商限流，请稍后再试。",
    model_refused: "模型服务商拒绝了请求，请检查模型名称和地址，或减少选材。", model_answer: "模型的回答不完整，没有采用。可以再试一次，或换一个模型。",
    model_down: "模型没有回应，请稍后再试。", model_slow: "模型太久没有答完，已不再等待。可以减少选材，或换一个模型。", answer_citations: "回答里的出处无法核对，没有采用。可以再试一次，或换一个模型。", stopped: "已停止。",
    terms_changed: "模型已经更换，请再点一次，核对后发送。", not_owner: "选材里有别人共享的内容，不能发给模型。请移除后再问。",
    too_large: "选材或之前的问答太长，请移除一些段落。", answer_running: "还有一个问题正在回答，请等它结束。",
    revision_conflict: "选材的原文已经变化，请核对后再问。", not_found: "选材的原文已不可用，请核对后再问。"
  };
  const patient = 10 * 60 * 1000; // The service remembers a question for longer than this.
  const paid = "已经发出的请求可能产生费用。";

  let question = "", kind = "answer";
  // What the materials are looked for with, when the question itself carries instructions too.
  let about = "";
  let scope = "", topic = "", gathering = false; // where the service looks for paragraphs
  let asking = null;          // { body, review, sent, stopping, trouble, timer }
  const reports = new Map();  // What was saved as a report on this page, by its text and sources.
  let search = null;          // The paragraphs found by keywords.
  let ticket = 0, searched = 0;
  const abandoned = new Map(); // By id, with the turn if this page asked it. Questions given up without a connection. The service may still be working on them.

  const available = () => host.capabilities()?.reviewAnswers === true;
  const model = () => { const terms = host.capabilities()?.episodeTerms; return terms?.paidModel === true && choice() ? terms.model : ""; };
  // Stands for the provider, its address and the model together.
  const choice = () => host.capabilities()?.reviewChoice || "";
  const providers = { openrouter: "OpenRouter", anthropic: "Anthropic", compatible: "你填写的接口地址" };
  const saves = () => host.capabilities()?.reports?.save === true;

  // ---- The conversation

  function turns(content) {
    return content.messages.map((message, index) => `<article class="review-turn" data-role="${message.role}">
      <h3 tabindex="-1">${message.role === "user" ? "我" : "助手"}</h3>
      ${message.role === "user" ? `<p class="review-words">${esc(message.text)}</p>` : `<div class="answer-text">${host.preview(message.text)}</div>`}
      ${message.role === "user" && !message.sourceIndices.length ? "" : `<div class="actions">
        ${message.sourceIndices.map(i => button("原段 " + (i + 1), "review-cite", i)).join("")}
        ${message.role === "assistant" && saves() ? reportButton(host.reportKey(message.text), "answer-report", index) : ""}</div>`}
    </article>`).join("");
  }

  const reportButton = (key, action, value) => reports.get(key)?.rev ? button("打开报告", "report-open", reports.get(key).id) : button("存为报告", action, value);

  function form(count) {
    if (!available()) return "";
    if (asking) return `<div class="answer-wait" role="status"><p><strong>${asking.stopping ? "正在停止…" : "正在回答…"}</strong> ${esc(asking.body.question)}</p>
      <p class="muted">${asking.trouble ? "连接中断，正在重试。同一个问题不会重复计费。" : "可以先去别的页面，回答会留在这里。关闭页面就收不到了。"}</p>
      <div class="actions">${button("停止", "answer-stop", "", "", asking.stopping && !asking.trouble)}</div></div>`;
    if (!count) return "";
    if (!model()) return `<div class="answer-form"><p>选一个自己的模型后，可以对选材提问、写报告。费用由服务商向你收取。</p>
      <div class="actions">${button("选择模型", "answer-model")}</div></div>`;
    return `<div class="answer-form"><label>向 ${esc(model())} 提问 <textarea id="review-question" rows="3" maxlength="4800" placeholder="例如：这几篇对成本的看法有什么不同？"></textarea></label>
      <div class="actions"><label>方式 <select id="review-kind">${Object.entries(kinds).map(([value, name]) =>
        `<option value="${value}"${value === kind ? " selected" : ""}>${name}</option>`).join("")}</select></label>
        ${button("核对并发送", "answer-ask", "", "primary")}</div></div>`;
  }

  // The same on the page that lists every article which would be sent.
  const scopes = { "": "全部资料", recent: "近 30 天", noted: "有笔记的文章" };
  function askForm(count) {
    if (asking) return form(count);
    const talk = host.review().messages.length > 0;
    const pick = (value, name, chosen) => `<option value="${esc(value)}"${value === chosen ? " selected" : ""}>${esc(name)}</option>`;
    return `<section class="ask-box">${talk ? "<h2>继续提问</h2>" : ""}<textarea id="review-question" rows="${talk ? 2 : 3}" maxlength="4800" aria-label="问题" placeholder="${count ? "例如：这几篇对成本的看法有什么不同？" : "向资料库提问"}"></textarea>
      <div><label class="link-choice"><span class="unseen">范围</span><select id="review-scope">${topic ? pick("topic", `主题「${topic}」`, scope) : ""}${Object.entries(scopes).map(([value, name]) => pick(value, name, scope)).join("")}</select></label>
      ${button(gathering ? "正在找资料…" : count ? talk ? "补充资料" : "重新找资料" : "继续", "answer-gather", "", "", gathering)}</div></section>`;
  }
  function sendLine() {
    if (asking || !host.picks().length) return "";
    if (!available()) return '<p class="muted">这个服务没有开启模型提问。可以把选材存为摘录。</p>';
    if (!model()) return `<div class="send-line"><span>选一个自己的模型后，可以发送。费用由服务商向你收取。</span>${button("选择模型", "answer-model")}</div>`;
    const told = history(host.review().messages), size = [...told.map(turn => turn.text), ...host.picks().map(pick => pick.text)].reduce((sum, text) => sum + [...text].length, 0);
    return `<div class="send-line"><span>发送给 ${esc(providers[host.capabilities().episodeTerms.provider] ?? "")} 的 ${esc(model())}，约 ${size} 字${told.length ? `，包括最近 ${told.length} 条问答` : ""}。费用由服务商向你收取。</span>
      <div class="actions"><label class="link-choice"><span class="unseen">方式</span><select id="review-kind">${Object.entries(kinds).map(([value, name]) =>
        `<option value="${value}"${value === kind ? " selected" : ""}>${name}</option>`).join("")}</select></label>${button("发送", "answer-ask", "", "primary", gathering)}</div></div>`;
  }

  async function gather() {
    const words = about || question.trim();
    if (!words) { notify("请先写下问题。", true); return $("review-question")?.focus(); }
    if (gathering || asking) return;
    const turn = ++searched;
    gathering = true;
    host.rerender();
    let found = null;
    try {
      const reply = await post("review_find", { question: [...words].slice(0, 4800).join(""), ...(scope === "topic" ? { tag: topic } : scope ? { scope } : {}) });
      if (turn === searched && Array.isArray(reply?.items)) found = reply.items;
    } catch (error) {
      if (turn !== searched) return;
      if (error.status === 401) return host.lost();
      notify(host.errorText(error), true);
    }
    if (turn !== searched) return;
    gathering = false;
    if (found && !host.gathered(found) && !found.length) notify("没有找到相关资料。换个说法，或按关键词找段落。", true);
    host.rerender();
  }

  // Values that must survive a redraw, and the numbers in the text that lead to a paragraph.
  function drawn(count) {
    if ($("review-question")) $("review-question").value = question;
    for (const text of document.querySelectorAll(".answer-text")) {
      const walker = document.createTreeWalker(text, 4), nodes = [];
      while (walker.nextNode()) nodes.push(walker.currentNode);
      for (const node of nodes) {
        if (!/\[\d{1,3}\]/.test(node.data) || node.parentElement.closest("a, code, pre")) continue;
        const pieces = node.data.split(/(\[\d{1,3}\])/).map(piece => {
          const number = Number(/^\[(\d{1,3})\]$/.exec(piece)?.[1]);
          if (!(number >= 1 && number <= count)) return document.createTextNode(piece);
          const link = document.createElement("button");
          Object.assign(link, { type: "button", className: "citation", textContent: piece });
          Object.assign(link.dataset, { action: "review-cite", value: String(number - 1) });
          link.setAttribute("aria-label", `查看原段 ${number}`);
          return link;
        });
        node.replaceWith(...pieces);
      }
    }
  }

  document.addEventListener("input", ({ target }) => { if (target.id === "review-question") { question = target.value; about = ""; } });
  document.addEventListener("change", ({ target }) => { if (target.id === "review-kind" && Object.hasOwn(kinds, target.value)) kind = target.value; if (target.id === "review-scope") scope = target.value; });

  // ---- Asking

  // The latest turns, as many as the service accepts.
  function history(messages) {
    const kept = [];
    let size = 0;
    for (const { role, text } of [...messages].reverse()) {
      size += [...text].length;
      if (kept.length === 12 || size > 24000) break;
      kept.unshift({ role, text });
    }
    return kept;
  }

  let proposed = null;
  function ask() {
    const words = question.trim() || (kind === "report" ? "根据选材写一份复盘报告。" : "");
    const review = host.review(), sources = host.sources();
    if (host.expiring()) return notify("接力来的会话几分钟后就会清除，来不及等回答。请先清空选材，再点「恢复」打开同一次复盘。", true);
    if (!words) return notify("请先写下问题。", true);
    if (host.size(words) > 400 * 1024) return notify("这次复盘的内容太多，再加一个回答就存不下了。请先存为报告，再新建一次复盘。", true);
    if ([...words].length > 4800) return notify("问题最多 4800 字。", true);
    if (review.messages.length > 198) return notify("这次复盘的问答已达上限，请新建一次。", true);
    const body = { id: crypto.randomUUID(), kind, question: words, history: history(review.messages), sources, choice: choice() };
    proposed = { body, review, model: model() };
    // The page has shown everything already.
    if (host.listed()) return send();
    const size = [words, ...body.history.map(turn => turn.text), ...sources.map(source => source.quote)].reduce((sum, text) => sum + [...text].length, 0);
    modal("发送给模型", `<p>以下内容会发给 ${esc(providers[host.capabilities().episodeTerms.provider] ?? "")} 的 <strong>${esc(model())}</strong>，费用由服务商向你收取。</p>
      <dl class="answer-check"><dt>${kinds[kind]}</dt><dd>${esc(words)}</dd>
        <dt>选材 ${sources.length} 段</dt><dd><ul>${host.picks().map(pick => `<li>${esc(pick.title || "原段")} · ${esc([...pick.text].slice(0, 40).join(""))}${[...pick.text].length > 40 ? "…" : ""}</li>`).join("")}</ul></dd>
        ${body.history.length ? `<dt>之前的问答</dt><dd>最近 ${body.history.length} 条</dd>` : ""}
        <dt>合计</dt><dd>约 ${size} 字</dd></dl>`,
      button("取消", "close") + button("发送", "answer-send", "", "primary"));
  }

  function send() {
    const chosen = proposed;
    proposed = null;
    if ($("dialog").open) $("dialog").close();
    if (!chosen || asking) return;
    if (chosen.review !== host.review() || JSON.stringify(chosen.body.sources) !== JSON.stringify(host.sources()) || chosen.body.choice !== choice()) {
      return notify("选材或模型刚刚变化，请核对后再发送。", true);
    }
    asking = { ...chosen, sent: false, stopping: false, trouble: 0, patience: 0, since: Date.now() };
    host.rerender();
    document.querySelector('[data-action="answer-stop"]')?.focus();
    step(asking);
  }

  const same = (a, b) => JSON.stringify({ ...a, id: "" }) === JSON.stringify({ ...b, id: "" });

  async function step(turn) {
    const current = () => asking === turn;
    if (!turn.sent && turn.unsure && Date.now() - turn.since > patient) {
      // The service may have forgotten the question by now, and would ask it again.
      abandoned.set(turn.body.id, turn);
      return fail(turn, "一直连不上，已不再重试。" + paid);
    }
    let wait = Date.now() - turn.since > 30000 ? 4000 : 1500;
    try {
      const { id } = turn.body;
      if (!turn.sent) for (const [old, before] of abandoned) {
        const last = await post("review_stop", { id: old }).catch(error => { if (error.status !== 404) throw error; });
        if (!current()) return;
        abandoned.delete(old);
        // The same question was answered, and paid for, while nobody could collect it.
        if (before && last?.state === "done" && same(before.body, turn.body)) return finish(turn, last);
        turn.patience = 8;
      }
      if (!current()) return;
      let reply = null;
      if (!turn.sent && turn.stopping) {
        reply = turn.unsure ? await post("review_stop", { id }).catch(error => { if (error.status !== 404) throw error; }) : null;
        if (!current()) return;
        if (!reply) return fail(turn, problems.stopped + (turn.unsure ? paid : ""));
      } else if (!turn.sent) {
        turn.unsure = true;
        reply = await post("review_ask", turn.body);
      }
      if (!current()) {
        // It was given up while it was on its way, so the first word to stop may have come too early.
        if (reply?.state === "running") host.tell("review_stop", { id });
        return;
      }
      turn.sent = true;
      if (turn.stopping && (!reply || reply.state === "running")) reply = await post("review_stop", { id });
      else reply ??= await post("review_answer", { id });
      if (!current()) return;
      if (reply.id !== id || !["running", "done", "failed"].includes(reply.state)) throw host.fail(502, "回答格式不匹配");
      const recovered = turn.trouble > 0;
      turn.trouble = 0;
      if (reply.state === "done") return finish(turn, reply);
      if (reply.state === "failed") return fail(turn, (problems[reply.reason] ?? "没有得到回答。") + (reply.reason === "model_key" ? "" : paid));
      if (recovered) host.rerender();
    } catch (error) {
      if (!current()) return;
      if (error.status === 401) return host.lost();
      if (error.message === "answer_running" && turn.patience-- > 0) {
        // The one before is being stopped at this moment, and this one was not taken.
        turn.unsure = false;
        turn.timer = setTimeout(() => step(turn), wait);
        return;
      }
      if (!host.offline(error)) {
        if (turn.sent && error.status === 404) return fail(turn, "服务器重新启动过，这次回答没有保留。" + paid);
        if (error.message === "answer_running" && error.running) {
          abandoned.set(error.running, null);
          return fail(turn, "上一个问题还在回答，这个问题没有发出。再次发送会先停止上一个，它可能已产生费用。");
        }
        fail(turn, problems[error.message] ?? host.errorText(error));
        if (["revision_conflict", "not_found"].includes(error.message)) host.verify();
        return;
      }
      wait = Math.min(15000, 2000 * 2 ** turn.trouble);
      if (!turn.trouble++) host.rerender();
    }
    turn.timer = setTimeout(() => step(turn), wait);
  }

  function finish(turn, { text, sourceIndices }) {
    const count = turn.body.sources.length;
    if (typeof text !== "string" || !text.trim() || !Array.isArray(sourceIndices) ||
        new Set(sourceIndices).size !== sourceIndices.length || !sourceIndices.every(i => Number.isInteger(i) && i >= 0 && i < count)) {
      return fail(turn, "回答格式不对，没有采用。" + paid);
    }
    asking = null;
    const signed = `${text}\n\n*由 ${turn.model} 根据选材生成，可能有误。*`;
    if (question.trim() === turn.body.question) question = "";
    host.answered([{ id: crypto.randomUUID(), role: "user", text: turn.body.question, sourceIndices: [] },
      { id: crypto.randomUUID(), role: "assistant", text: [...signed].length <= 32000 ? signed : text, sourceIndices }]);
  }

  function fail(turn, message) {
    asking = null;
    if (!question.trim()) question = turn.body.question;
    host.failed(message);
  }

  function stop() {
    if (!asking) return;
    if (asking.trouble) {
      // Nobody answers. Waiting longer is the person's choice.
      const turn = asking;
      clearTimeout(turn.timer);
      abandoned.set(turn.body.id, turn);
      return fail(turn, "已不再等待。" + paid);
    }
    asking.stopping = true;
    host.rerender();
  }

  // The review is gone, so is its question. The service is told, if it can be reached.
  function drop() {
    proposed = null;
    if (gathering) { gathering = false; searched++; }
    if (!asking) return;
    clearTimeout(asking.timer);
    abandoned.set(asking.body.id, asking);
    host.tell("review_stop", { id: asking.body.id });
    asking = null;
  }

  // A dialog that quotes articles must not outlive the right to read them.
  function hide() {
    proposed = writing = search = null;
    if (!$("dialog").querySelector("#report-form, .answer-check, #find-form")) return;
    $("dialog").close();
    $("dialog").replaceChildren();
  }

  // ---- Reports

  // Named as Spark 1.0 names them: a kind of report by its kind and subject, any other answer as a discussion.
  function reportTitle(question) {
    const made = /^([\s\S]*?)。请按「(阅读复盘|剪藏复盘|来龙去脉|观点检验)」写一份报告/.exec(question);
    const short = text => {
      const all = [...text.replace(/\s+/g, " ").trim()];
      return all.slice(0, 30).join("") + (all.length > 30 ? "…" : "");
    };
    return made ? `${made[2] === "来龙去脉" ? "主题来龙去脉" : made[2]}：${short(made[1])}` : `讨论：${short(question)}`;
  }

  const place = pick => `${pick.section === "summary" ? "摘要" : "正文"}第 ${pick.index + 1} 段`;
  const quoted = text => text.split(/\r\n?|\n/)
    // A line such as [1]: … would redefine the numbers of the report.
    .map(line => "> " + line.replace(/^(\s*)\[(?=[^\]]*\]:)/, "$1\\[")).join("\n");
  const evidence = () => host.picks().map((pick, index) => `[${index + 1}] ${pick.title || "原段"} · ${place(pick)}\n\n${quoted(pick.text)}`).join("\n\n");

  let writing = null;
  function draft(text, title) {
    const key = host.reportKey(text);
    let entry = reports.get(key);
    if (!entry) reports.set(key, entry = { id: "report-" + crypto.randomUUID(), rev: 0, pending: null, title,
      body: [text, "## 依据", evidence()].filter(Boolean).join("\n\n") + "\n", sources: host.sources() });
    writing = entry;
    modal("存为报告", `<form id="report-form"><label>标题 <input name="title" maxlength="120" required value="${esc(entry.title)}"></label></form>
      <p class="muted">存到书架的「报告」分类，只有你能看到。报告记得依据的是哪些原段。</p>
      <div class="editor-preview" tabindex="0" role="region" aria-label="报告预览">${host.preview(entry.body)}</div>`,
      button("取消", "close") + '<button type="submit" class="primary" form="report-form">存到书架</button>');
  }

  $("dialog").addEventListener("submit", event => {
    if (event.target.id === "report-form") {
      event.preventDefault();
      const entry = writing, title = event.target.querySelector('[name="title"]').value.trim();
      if (!entry || !title) return notify("请填写标题。", true);
      host.run(() => save(entry, title));
    }
    if (event.target.id === "find-form") {
      event.preventDefault();
      find(event.target.querySelector('[name="words"]').value);
    }
  });

  async function save(entry, title) {
    entry.title = title;
    // Without an answer the first try may have arrived, so it is repeated as it was.
    entry.pending ??= { id: entry.id, base: 0, title, body: entry.body, sources: entry.sources, request: crypto.randomUUID() };
    try {
      const reply = await post("report_save", entry.pending);
      if (reply.id !== entry.id || !Number.isInteger(reply.rev) || reply.rev < 1) throw host.fail(502, "回执格式不匹配");
      entry.rev = reply.rev;
      const saved = entry.pending;
      entry.pending = null;
      if (saved.title !== title) {
        // The first try had arrived after all, with the title of that time.
        entry.pending = { ...saved, base: entry.rev, title, request: crypto.randomUUID() };
        entry.rev = (await post("report_save", entry.pending)).rev;
        entry.pending = null;
      }
    } catch (error) {
      if ([400, 404, 409, 413].includes(error.status)) entry.pending = null;
      if (["revision_conflict", "not_found"].includes(error.message)) {
        for (const [key, value] of reports) if (value === entry) reports.delete(key);
        $("dialog").close();
        host.verify();
        throw host.fail(409, "选材的原文已经变化，报告没有保存");
      }
      throw error;
    }
    $("dialog").close();
    host.added(entry.id);
    notify("报告已存到书架。");
  }

  // ---- Where a report on the shelf took its words from

  async function basis(reader) {
    const list = [];
    let after = 0;
    while (after !== null) {
      const page = await post("report_get", { id: reader.id, ...(after ? { after } : {}) });
      if (!Array.isArray(page.sources) || page.next !== null && !(page.next > after)) throw host.fail(502, "报告格式不匹配");
      list.push(...page.sources);
      after = page.next;
    }
    return list;
  }

  const states = { moved: "原段换了位置", changed: "原文已经改动", unavailable: "原文已不可用" };
  function basisPanel(reader) {
    const { sources, problem } = reader.basis ?? {};
    const row = source => `<li>${source.title ? `<strong>${esc(source.title)}</strong>` : ""}${states[source.state] ? ` <small class="muted">${states[source.state]}</small>` : ""}
      ${typeof source.quote === "string" ? `<blockquote class="review-quote">${esc(source.quote)}</blockquote>` : ""}
      ${Number.isInteger(source.paragraph) ? button("看原文", "report-source", reader.basis.sources.indexOf(source)) : ""}</li>`;
    return `<h3>依据</h3>${problem ? `<p role="status">${esc(problem)}</p>${button("重试", "report-basis")}`
      : !sources ? '<p role="status">正在读取…</p>' : sources.length ? `<ol class="report-basis">${sources.map(row).join("")}</ol>` : "<p>这份报告没有记下依据的原段。</p>"}`;
  }

  async function loadBasis(reader) {
    if (reader.basis?.loading) return;
    const basisOf = reader.basis = { loading: true };
    const settled = () => host.reading() === reader && reader.basis === basisOf && Boolean(reader.data);
    try {
      basisOf.sources = await basis(reader);
    } catch (error) {
      if (error.status === 401) return settled() && host.lost();
      basisOf.problem = host.errorText(error);
    }
    basisOf.loading = false;
    if (settled() && $("reader-basis")) $("reader-basis").innerHTML = basisPanel(reader);
  }

  // ---- Paragraphs by keywords, without any model

  function openFind() {
    search = null;
    modal("按关键词找段落", `<form id="find-form"><label>关键词，用空格分开 <input name="words" maxlength="200" required placeholder="例如：成本 降价"></label>
      <p class="muted">在你能看到的资料里找原文，不调用模型。</p></form><div id="find-results" aria-live="polite"></div>`,
      button("关闭", "close") + '<button type="submit" class="primary" form="find-form">查找</button>');
  }

  async function find(text) {
    const words = [...new Set(text.toLowerCase().split(/[\s,，、;；]+/).filter(Boolean))].slice(0, 5);
    if (!words.length) return notify("请填写关键词。", true);
    const own = search = { ticket: ++ticket, found: [] };
    const current = () => search === own && $("find-results");
    const show = html => { $("find-results").innerHTML = html; };
    notify();
    show('<p role="status">正在查找…</p>');
    try {
      const lists = await Promise.all(words.map(word => post("shelf", { query: word, after: "", today: 0 })));
      if (!current()) return;
      const items = new Map();
      // The best hits of every word, not only of the first.
      for (let rank = 0; rank < 20 && items.size < 10; rank++) {
        // Reports repeat the paragraphs they quote.
        for (const { items: hits } of lists) if (hits?.[rank]?.category !== "报告" && hits?.[rank] && items.size < 10) items.set(hits[rank].kind + " " + hits[rank].id, hits[rank]);
      }
      const texts = await Promise.all([...items.values()].map(({ kind, id }) => post("reader", { kind, id }).catch(error => {
        if ([403, 404].includes(error.status)) return null;
        throw error;
      })));
      if (!current()) return;
      const chosen = new Set(host.picks().map(pick => [pick.kind, pick.id, pick.section, pick.index].join(" ")));
      for (const data of texts.filter(Boolean)) {
        const hits = host.paragraphs(data.body).map((quote, index) => ({ quote, index, score: words.filter(word => quote.toLowerCase().includes(word)).length }))
          .filter(({ quote, index, score }) => score && quote.length <= 12000 && !chosen.has([data.kind, data.id, "body", index].join(" ")));
        own.found.push(...hits.sort((a, b) => b.score - a.score || a.index - b.index).slice(0, 4).map(hit => ({ ...hit, data })));
      }
      own.found = own.found.sort((a, b) => b.score - a.score).slice(0, 20);
      show(own.found.length ? `<ul class="find-list">${own.found.map(({ quote, data }, index) => `<li><label><input type="checkbox" data-found="${index}">
        <div><strong>${esc(data.title || "资料")}</strong>${available() && data.owner !== host.capabilities().member ? ' <small class="muted">别人共享，不能发给模型</small>' : ""}
        ${host.quote({ words: quote, fold: false })}</div></label></li>`).join("")}</ul>
        <div class="actions">${button("加入所选", "find-add", "", "primary")}</div>` : "<p>没有找到。换个说法试试。</p>");
    } catch (error) {
      if (!current()) return;
      if (error.status === 401) return host.lost();
      show("");
      notify(host.errorText(error), true);
    }
  }

  function addFound() {
    const rows = [...$("dialog").querySelectorAll("[data-found]")].filter(box => box.checked).map(box => search?.found[Number(box.dataset.found)]).filter(Boolean);
    if (!rows.length) return notify("请先勾选段落。", true);
    const added = host.pick(rows.map(({ quote, index, data }) => ({ kind: data.kind, id: data.id, rev: data.rev, section: "body", index, text: quote, title: data.title })));
    if (added) {
      $("dialog").close();
      ($("review-question") ?? $("workspace-title")).focus();
    }
    if (added) notify(added < rows.length ? `选材最多 ${host.most()} 段，加入了 ${added} 段。` : `已加入 ${added} 段。`);
  }

  // ---- Files

  function exportReview() {
    const { title, messages, draft: notes } = host.review();
    host.save(title, [`# ${title}`, ...messages.map(message => `## ${message.role === "user" ? "我" : "助手"}\n\n${message.text}`),
      ...(notes?.trim() ? ["## 草稿", notes] : []), ...(host.picks().length ? ["## 选材", evidence()] : [])].join("\n\n") + "\n");
  }

  function act(action, value) {
    switch (action) {
      case "answer-ask": ask(); return true;
      case "answer-gather": gather(); return true;
      case "answer-send": send(); return true;
      case "answer-stop": stop(); return true;
      case "answer-model": host.chooseModel(); return true;
      case "answer-report": {
        const { messages } = host.review(), message = messages[Number(value)];
        const before = messages[Number(value) - 1];
        if (message) draft(message.text, reportTitle(before?.role === "user" ? before.text : host.review().title));
        return true;
      }
      case "excerpt-report": draft("", host.review().title); return true;
      case "report-open": host.open(value); return true;
      case "report-basis": {
        const reader = host.reading();
        if (reader?.data) { reader.basis = null; $("reader-basis").innerHTML = basisPanel(reader); loadBasis(reader); }
        return true;
      }
      case "report-source": {
        const reader = host.reading(), source = reader?.basis?.sources?.[Number(value)];
        if (source && Number.isInteger(source.paragraph)) host.cite(source, reader);
        return true;
      }
      case "find-open": openFind(); return true;
      case "find-add": addFound(); return true;
      case "review-export": exportReview(); return true;
      default: return false;
    }
  }

  return {
    act, form, askForm, sendLine, gather, turns,
    begin(words, where, tag, sought) { if (words) question = words; topic = tag; scope = tag ? "topic" : where; about = sought ?? ""; },
     drawn, drop, hide,
    found: () => search && $("find-results") ? search.found.filter(({ data }) => data.kind === "doc").map(({ data }) => data.id) : [], basisPanel, loadBasis,
    excerpt: () => saves() ? reportButton(host.reportKey(""), "excerpt-report") : "",
    asking: () => Boolean(asking), written: () => Boolean(question.trim()),
    isReport: reader => reader.kind === "doc" && reader.data?.labels?.category === "报告" && Boolean(host.capabilities()?.reports),
    gone(ids) { for (const [key, { id }] of reports) if (ids.has(id)) reports.delete(key); },
    reset() { clearTimeout(asking?.timer); asking = proposed = null; question = scope = topic = about = ""; kind = "answer"; gathering = false; ticket++; searched++; reports.clear(); abandoned.clear(); writing = search = null; }
  };
};
