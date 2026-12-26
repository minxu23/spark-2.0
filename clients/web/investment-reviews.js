// Independent reviews, committee memos, who sees a material, and what earlier decisions taught.
// Loaded before investment.js, which passes in its own helpers.
globalThis.createInvestmentReviews = page => {
  "use strict";
  const { $, esc, button, select, field, input, heading, nothing, chip, add, word, words, label, person, current, record, versions } = page;
  Object.assign(words, {
    role: { industry: "行业", technology: "技术", customer: "客户", finance: "财务", strategy: "战略协同", risk: "风险", challenger: "反方" },
    stands: { yes: "仍然成立", partly: "部分成立", no: "不再成立" }, process: { sound: "到位", flawed: "有疏漏" },
    stance: { support: "支持", conditional: "附条件支持", oppose: "反对", undecided: "暂不能判断" },
    point: { reason: "理由", failure: "失败路径", indicator: "预警指标", mitigation: "缓释措施", residual: "剩余风险", question: "无法回答的问题" },
    reply: { accept: "接受", partly: "部分接受", reject: "不接受" },
    opinion: { draft: "草稿", submitted: "已提交" }
  });
  Object.assign(page.types, { round: "评审轮次", opinion: "评审意见", memo: "决策材料" });
  Object.assign(page.fieldNames, {
    reviewers: "评审人", cancelled: "取消原因", points: "意见", stance: "结论", role: "角色", to: "针对的意见", point: "第几条", reply: "回应",
    memo: "决策材料", lesson: "经验", renews: "重新论证的决议", afresh: "如果今天第一次看", request: "决策请求", amount: "金额及用途", strategy: "战略依据", worst: "最坏情景", plan: "执行计划", summary: "摘要", viewers: "可见范围"
  });
  Object.assign(page.reasons, {
    round_sealed: "这一轮还没有开启，现在不能回应。", round_closed: "这一轮已经开启或取消，不能再提交。", duplicate_opinion: "你已经在这一轮写过意见。",
    not_reviewer: "你不是这一轮的评审人。", material_restricted: "里面用到了你无权查看的材料，不能修改。", append_only: "已提交的内容不能修改。"
  });
  page.forms.decision.push(
    ["stands", "当时的理由现在还成立吗", "stands?", "", draft => draft.kind === "outcome" && renewing()],
    ["process", "当时的过程", "process?", "只看当时能知道的信息和该做的核实，不看结果好坏", draft => draft.kind === "outcome" && renewing()],
    ["memo", "依据的决策材料", "memo#", "", draft => draft.kind === "resolution" && capable() && current("memo").length > 0],
    ["cause", "和预想不同的主要原因", "cause?", "结果符合预想时不填", draft => draft.kind === "outcome" && capable()],
    ["lesson", "以后可以沿用的经验", "text", "会出现在「跨项目复盘」里", draft => draft.kind === "outcome" && capable()]);
  page.forms.memo = [["title", "标题", "line", "例如：第二版，补充了客户访谈"], ["request", "决策请求", "text", "请决策人决定什么"], ["amount", "金额及用途", "text"],
    ["option", "建议的方案", "option#"], ["strategy", "战略依据", "text"], ["worst", "最坏情景", "text", "会损失多少，能不能承受"], ["plan", "执行计划", "text"],
    ["summary", "摘要", "text", "反对意见会另外逐字列出，不需要在这里概括"]];

  const unseen = "存在你无权查看的材料";
  const capable = () => page.capabilities()?.investment?.review === true;
  // Older services refuse these fields.
  const renewing = () => page.capabilities()?.investment?.renewal === true;
  const project = () => page.project();
  /** Said in place of what rests on a material that can't be read. Someone who doesn't see every material can't tell which it is. */
  /** Said in place of a figure that rests on a material this person may not see. */
  const withheld = "依据的材料你无权查看";
  const gone = () => project().restricted ? "材料已撤回，或你无权查看" : "材料已撤回";
  const title = id => project().materials.find(item => item.id === id)?.title ?? unseen;
  const state = round => project().reviews?.[round.id] ?? { state: "sealed", submitted: 0, total: round.data.reviewers.length };
  const muted = opinion => (opinion.data.materials ?? []).some(id => !page.readable(id));
  const live = () => !page.past() && project().info.state === "active" && !project().info.readonly;
  const role = round => live() ? round.data.reviewers.find(item => item.member === page.me())?.role : undefined;
  const mine = round => current("opinion").find(item => item.data.round === round.id && !item.data.to && !item.data.model && item.author === page.me());

  /** Evidence as it was when something cited it, so that a later change doesn't alter what was meant. */
  const citedAs = (id, seq) => versions("evidence", id).findLast(item => item.data && item.seq < seq);
  const place = position => JSON.stringify(Object.entries(position).sort());
  function changedSince(evidence) {
    const latest = versions("evidence", evidence.id).at(-1);
    return !latest.data ? "引用后已删除" : latest.data.material !== evidence.data.material || place(latest.data.position) !== place(evidence.data.position) ? "引用后改过" : "";
  }

  // Reviews

  /** Written by someone who was asked to object. */
  const challenges = opinion => opinion.data.role === "challenger";

  function renderReviews() {
    const lead = page.editable() && project().info.access === "lead", rounds = current("round").reverse(), memos = current("memo").reverse();
    return `${heading("独立评审", lead ? button("发起评审", "inv-round") : "")}
      ${rounds.map(renderRound).join("") || nothing("每个人先各自写下意见，所有人提交或截止之后才互相公开，避免后写的人受影响。")}
      ${project().info.kind === "enterprise" ? heading("决策材料", page.editable() ? button("提交材料", "inv-memo-write") : "") + (memos.map(item => `<div class="inv-item inv-line">
        <span><strong>${esc(item.data.title)}</strong><br><small>${esc(`${page.moment(item.at)} · ${person(item.author)}`)}</small></span>
        <div class="actions">${button("查看", "inv-memo", item.id)}</div></div>`).join("") || nothing("提交时会带上当时的方案、假设、测算、阻断项和全部反对意见。提交后不能修改，下一版会列出和上一版的差异。")) : ""}`;
  }

  function renderRound(round) {
    const now = state(round), own = mine(round), submitted = own?.data.state === "submitted", past = page.past();
    const opinions = current("opinion").filter(item => item.data.round === round.id && item.data.state === "submitted");
    const status = past ? "" : chip(now.state === "cancelled" ? "已取消" : now.state === "open" ? "已开启" : `已提交 ${now.submitted} / ${now.total}`);
    const actions = [
      !past && now.state === "sealed" && role(round) && !submitted ? button(own ? "继续写意见" : "写意见", "inv-opinion", round.id, "primary") : "",
      now.state === "sealed" && page.editable() && project().info.access === "lead" ? button("取消评审", "inv-round-cancel", round.id) : ""
    ].join("");
    return `<article class="inv-item"><div class="inv-line"><strong>${esc(round.data.question)}</strong>${status}</div>
      <p class="muted">${esc(`截止 ${round.data.due} · ${round.data.reviewers.map(item => `${person(item.member)}（${word("role", item.role)}）`).join("、")}`)}</p>
      ${round.data.materials.length ? `<p class="muted">材料：${round.data.materials.map(id => page.readable(id) ? button(title(id), "inv-material", id, "inv-link") : esc(project().materials.some(item => item.id === id) ? title(id) + "（已撤回）" : unseen)).join(" ")}</p>` : ""}
      ${round.data.cancelled ? `<p>取消原因：${esc(round.data.cancelled)}</p>` : ""}
      ${!past && now.state === "sealed" ? `<p class="muted">意见会在所有人提交后，或过了截止日期后公开。在那之前，负责人也只能看到人数。</p>${submitted ? renderOpinion(own, [], false) : ""}` : ""}
      ${actions ? `<div class="actions">${actions}</div>` : ""}
      ${past || now.state === "open" ? `${now.tally && !past ? renderTally(now) : ""}
        ${own && !submitted && !past ? `<p class="warning">你的草稿没有在截止前提交，只有你能看到。</p>${renderOpinion(own, [], false)}` : ""}
        ${opinions.filter(item => !item.data.to).sort((a, b) => challenges(a) - challenges(b)).map(item => renderOpinion(item, opinions.filter(reply => reply.data.to === item.id), !past && (page.editable() || Boolean(role(round))))).join("")}` : ""}</article>`;
  }

  /** Counts, never a verdict. People and models are kept apart. */
  function renderTally({ tally, total }) {
    const [objected, asked] = tally.challenged ?? [0, 0], voters = total - asked;
    const line = index => Object.entries(tally.stances).filter(([, counts]) => counts[index]).map(([name, counts]) => `${word("stance", name)} ${counts[index]}`).join("　");
    return `<div class="inv-tally"><p>评审人 ${tally.people} / ${voters}　${line(0)}</p>${asked ? `<p>反方 ${objected} / ${asked}，由评审发起时指定，不计入上面的人数</p>` : ""}${tally.models ? `<p>模型 ${tally.models}　${line(1)}</p>` : ""}
      <p class="muted">引用证据 ${tally.evidence} 条，来自 ${tally.sources} 个独立来源</p>${tally.late?.length ? `<p class="muted">另有 ${tally.late.length} 份模型意见在开启后补充，没有计入。</p>` : ""}${tally.people < voters ? `<p>有 ${voters - tally.people} 人没有在截止前提交。</p>` : ""}${objected < asked ? "<p>指定的反方没有在截止前提交，这一轮缺少专门的反对意见。</p>" : ""}</div>`;
  }

  function renderPoint(point, opinion, index, plain = false) {
    const cited = (point.evidence ?? []).map(id => {
      const evidence = citedAs(id, opinion.seq);
      if (!evidence) return '<span class="muted">证据已删除</span>';
      const changed = changedSince(evidence), known = project().materials.some(item => item.id === evidence.data.material);
      // The passage of that moment, not the one the evidence points at now.
      const link = page.readable(evidence.data.material) ? button(title(evidence.data.material), "inv-cited", `${id}|${evidence.rev}`, "inv-link") : `<span class="muted">${known ? `${esc(title(evidence.data.material))}（原文已撤回）` : unseen}</span>`;
      const materials = record("round", opinion.data.round)?.data.materials ?? [];
      return link + [changed, known && !opinion.data.to && materials.length && !materials.includes(evidence.data.material) && "不在本轮材料内"].filter(Boolean).map(text => ` <span class="muted">（${text}）</span>`).join("");
    });
    if (point.material) cited.push(page.readable(point.material) ? button(title(point.material), "inv-point", `${opinion.id}|${index}`, "inv-link") : `<span class="muted">${gone()}</span>`);
    return `<p class="inv-prose">${plain ? "" : `<span class="muted">${esc(word("point", point.kind))}</span>　`}${esc(point.text)}</p>${cited.length ? `<p class="inv-cited"><span class="muted">依据</span>${cited.join(" ")}</p>` : ""}`;
  }

  function renderOpinion(opinion, replies, answering) {
    const { data } = opinion;
    return `<section class="inv-opinion"><div class="inv-line"><strong>${esc(word("role", data.role))}</strong>${data.stance ? chip(word("stance", data.stance), data.stance === "oppose") : ""}
      ${data.state === "draft" ? chip("草稿") : ""}${project().reviews?.[data.round]?.tally?.late?.includes(opinion.id) ? chip("开启后补充") : ""}<small class="muted">${esc([data.model ? "模型 " + data.model : person(opinion.author), data.cost && "这次调用 " + data.cost, page.moment(opinion.at)].filter(Boolean).join(" · "))}</small></div>
      ${muted(opinion) ? `<p class="muted">${gone()}，模型根据它写的意见不再显示。</p>` : data.points.map((point, index) => `${renderPoint(point, opinion, index)}
        ${replies.filter(reply => reply.data.point === index).map(reply => `<div class="inv-reply"><p class="muted">回应：${esc(`${word("reply", reply.data.reply)}　${person(reply.author)}`)}</p>
          ${reply.data.points.map((answer, place) => renderPoint(answer, reply, place, true)).join("")}</div>`).join("")}
        ${answering ? button("回应这一条", "inv-reply", `${opinion.id}|${index}`, "inv-small") : ""}`).join("")}</section>`;
  }

  function roundForm() {
    const people = project().members.filter(item => item.active), files = project().materials.filter(item => !item.withdrawn && item.readable !== false), id = page.newID("r");
    const due = new Date(Date.parse(project().today + "T00:00:00Z") + 7 * 86400000).toISOString().slice(0, 10), zone = project().info.data.timezone;
    page.dialog("发起独立评审", `<p>问题、材料、评审人和截止日期在发起后不能修改，只能取消重来。</p>
      <label>请大家回答的问题<textarea name="question" rows="2" required>${esc(project().info.data.question)}</textarea></label>
      <fieldset><legend>评审人和角色</legend>${people.map(item => `<label>${esc(person(item.member))}<select data-reviewer="${esc(item.member)}"><option value="">不参加</option>
        ${Object.entries(words.role).filter(([value]) => value !== "challenger" || renewing() && people.length > 1).map(([value, name]) => `<option value="${value}">${name}</option>`).join("")}</select></label>`).join("")}${people.length > 1 ? `<small>只能查看项目的参与人也可以当评审人。${renewing() ? "「反方」专门找反对的理由，意见单独列出，不计入支持和反对的人数。" : ""}</small>` : ""}</fieldset>
      <label>截止日期<input type="date" name="due" required min="${esc(project().today)}" value="${due}"><small>这一天结束后自动公开，按项目时区 ${esc(zone)} 计算。</small></label>
      <fieldset><legend>供评审的材料</legend>${files.map(item => `<label class="inv-flag"><input type="checkbox" data-file="${esc(item.id)}"><span>${esc(item.title)}</span></label>`).join("") || "<p>项目里还没有材料。</p>"}
        <p id="inv-blind" class="inv-alert" role="status"></p></fieldset>`, "发起", () => {
      const reviewers = chosen();
      if (!reviewers.length) return page.notify("请至少选择一位评审人。", true);
      if (reviewers.every(item => item.role === "challenger")) return page.notify("除了反方，还要有一位评审人写自己的结论。", true);
      write([{ type: "round", id, base: 0, data: { question: input("question"), materials: picked("file"), reviewers, due: input("due"), timezone: zone } }], "已发起评审。");
    });
    const chosen = () => [...$("inv-form").querySelectorAll("[data-reviewer]")].filter(item => item.value).map(item => ({ member: item.dataset.reviewer, role: item.value }));
    // Someone who can't read a material can still be asked, so this warns instead of refusing.
    $("inv-form").addEventListener("change", () => {
      const blind = chosen().filter(({ member }) => picked("file").some(key => {
        const item = project().materials.find(entry => entry.id === key);
        return item.viewers?.length && !item.viewers.includes(member) && item.owner !== member && project().info.lead !== member;
      }));
      $("inv-blind").textContent = blind.length ? `${blind.map(item => person(item.member)).join("、")}看不到其中的部分材料。` : "";
    });
  }

  const picked = name => [...$("inv-form").querySelectorAll(`[data-${name}]`)].filter(item => item.checked).map(item => item.dataset[name]);
  const write = (changes, message) => page.perform(async () => {
    await page.send("write", { id: project().id, changes });
    page.done(message);
    await page.refresh();
  });

  function cancelForm(id) {
    const round = record("round", id);
    page.dialog("取消评审", `<h3>${esc(round.data.question)}</h3><p>已经提交的意见不会公开，也不能再提交。取消后不能恢复，需要时可以重新发起。</p>
      <label>取消原因<input name="cancelled" required maxlength="1000" autocomplete="off"><small>所有参与人都会看到。</small></label>`, "取消评审", () =>
      write([{ type: "round", id, base: round.rev, data: { ...round.data, cancelled: input("cancelled") } }], "评审已取消。"));
  }

  const evidenceBoxes = (chosen = []) => {
    const items = current("evidence");
    return `<details${chosen.length ? " open" : ""}><summary>引用证据</summary>${items.map(item => `<label class="inv-flag"><input type="checkbox" data-cite="${esc(item.id)}"${chosen.includes(item.id) ? " checked" : ""}>
      <span>${esc(label(page.key(item)))}<small>${esc([page.positionText(item.data.position), item.data.subject, item.data.note].filter(Boolean).join(" · "))}</small></span></label>`).join("") || "<p>项目里还没有证据。可以先从材料里摘录。</p>"}</details>`;
  };
  const cited = scope => [...scope.querySelectorAll("[data-cite]")].filter(item => item.checked).map(item => item.dataset.cite);

  const pointRow = (point = { kind: "reason", text: "" }) => `<fieldset data-point><legend>一条意见</legend><label>类型<select data-part="kind">${Object.entries(words.point).map(([value, name]) =>
    `<option value="${value}"${value === point.kind ? " selected" : ""}>${name}</option>`).join("")}</select></label>
    <label>内容<textarea data-part="text" rows="3" maxlength="2000">${esc(point.text)}</textarea></label>${evidenceBoxes(point.evidence)}</fieldset>`;

  function opinionForm(id) {
    const round = record("round", id), own = mine(round), key = own?.id ?? page.newID("o");
    let base = own?.rev ?? 0, kind = "submitted";
    // A risk review is asked for these four. Leaving one empty is possible.
    const objects = role(round) === "challenger";
    const risks = role(round) === "risk" ? ["failure", "indicator", "mitigation", "residual"].map(kind => ({ kind, text: "" })) : [undefined];
    if (own?.data.state === "submitted" || state(round).state !== "sealed") return page.notify(page.reasons.round_closed, true);
    page.dialog("写评审意见", `<h3>${esc(round.data.question)}</h3><p>你的角色是「${esc(word("role", role(round)))}」。提交后不能修改。所有人提交或截止之后，其他人才能看到。</p>
      ${objects ? "<p>请找出最有力的反对理由，并尽量引用证据。这是指定的任务，不代表你本人的结论，也不计入支持和反对的人数。</p>" : ""}
      ${round.data.materials.length ? `<p class="muted">供评审的材料：${esc(round.data.materials.map(title).join("、"))}</p>` : ""}
      ${objects ? "" : `<label>结论${select("stance", [["", "请选择"], ...Object.entries(words.stance)], own?.data.stance)}</label>`}
      <div id="inv-points">${(own?.data.points ?? (objects ? [{ kind: "failure", text: "" }] : risks)).map(point => pointRow(point)).join("")}</div>
      <div class="actions">${button("再加一条", "inv-point-add")}<button type="submit" value="draft">存为草稿</button></div>`, "提交", () => {
      // The next submission starts from the main button again, also while this one is on its way.
      const sent = kind;
      const points = [...$("inv-form").querySelectorAll("[data-point]")].map(row => {
        const evidence = cited(row);
        return { kind: row.querySelector('[data-part="kind"]').value, text: row.querySelector('[data-part="text"]').value.trim(), ...(evidence.length ? { evidence } : {}) };
      }).filter(point => point.text), stance = input("stance");
      if (!points.length) return page.notify("请至少写一条意见。", true);
      if (sent === "submitted" && !stance && !objects) return page.notify("请选择结论。", true);
      const missing = risks[0] ? risks.filter(item => !points.some(point => point.kind === item.kind)).map(item => word("point", item.kind)) : [];
      if (sent === "submitted" && missing.length && $("inv-form").dataset.asked !== "yes") {
        $("inv-form").dataset.asked = "yes";
        return page.notify(`风险评审通常还要写：${missing.join("、")}。确实没有的话，再点一次「提交」。`, true);
      }
      const data = { round: id, state: sent, role: role(round), points, ...(stance ? { stance } : {}) };
      page.perform(async () => {
        await page.send("write", { id: project().id, changes: [{ type: "opinion", id: key, base, data }] });
        page.done(sent === "draft" ? "草稿已保存，只有你能看到。" : "意见已提交。");
        await page.refresh();
      }, async problem => {
        if (problem.message !== "revision_conflict") return "";
        await page.refresh();
        base = record("opinion", key)?.rev ?? base;
        return "草稿刚在别处改过。再次保存会用这里的内容。";
      });
    });
    // The click comes before the submission, and the next one starts from the main button again.
    $("inv-form").addEventListener("click", event => { if (event.target.type === "submit") kind = "draft"; });
    $("inv-form").addEventListener("submit", () => { kind = "submitted"; });
  }

  function replyForm(value) {
    const [id, place] = value.split("|"), opinion = record("opinion", id), point = opinion.data.points[Number(place)], key = page.newID("o");
    page.dialog("回应这一条意见", `<blockquote class="review-quote">${esc(`${word("point", point.kind)}：${point.text}`)}</blockquote>
      <label>回应${select("reply", Object.entries(words.reply), "accept")}</label><label>说明<textarea name="text" rows="3" required maxlength="2000"></textarea></label>${evidenceBoxes()}
      <p class="muted">回应必须引用至少一条证据。保存后不能修改，原来的意见也会保留。</p>`, "保存", () => {
      const evidence = cited($("inv-form"));
      if (!evidence.length) return page.notify("请引用至少一条证据。", true);
      write([{ type: "opinion", id: key, base: 0, data: { round: opinion.data.round, state: "submitted", to: id, point: Number(place), reply: input("reply"),
        points: [{ kind: "reason", text: input("text"), evidence }] } }], "已保存。");
    });
  }

  // Committee memos

  function memoForm() {
    const last = current("memo").at(-1), sealed = current("round").filter(item => state(item).state === "sealed").length, blocking = project().blocking.length;
    // The next version starts from the last one, so only what changed has to be written.
    const { snapshot, ...start } = last?.data ?? {};
    if (start.option && !record("option", start.option)) delete start.option;
    page.edit("memo", null, start, "提交决策材料");
    $("inv-conflict").innerHTML = `<p>保存时会记下当时的方案、假设、测算、前提条件和未关闭的问题，并逐字列出已经公开的反对意见。提交后不能修改。</p>
      ${blocking ? `<p class="inv-alert">还有 ${blocking} 项阻断没有关闭，会在材料里列出。</p>` : ""}${sealed ? `<p class="inv-alert">有 ${sealed} 轮评审还没有开启，里面的意见不会列入。</p>` : ""}`;
  }

  /** The memo as sections of plain text, for the page and for a Markdown file. The Mac client uses the same headings. */
  function memoSections(memo, person = page.person, options = {}) {
    const parts = project().memos?.[memo.id], { data } = memo, result = [];
    const add = (name, lines, empty = "") => { const kept = lines.filter(Boolean); if (kept.length || empty) result.push([name, kept.length ? kept : [empty]]); };
    const kept = name => (parts?.[name] ?? []).map(([type, id, rev]) => versions(type, id).find(item => item.rev === rev)).filter(item => item?.data);
    const pinned = new Map((data.snapshot?.records ?? []).map(([type, id, rev]) => [`${type}:${id}`, rev]));
    const frozen = (type, id) => versions(type, id).find(item => item.rev === pinned.get(`${type}:${id}`) && item.data);
    const replies = kept("replies"), used = new Set();
    const hidden = new Set(options.hidden ?? []);
    /** Where a statement comes from, so that a decision can be traced to its sources. */
    const basis = (point, item) => {
      const places = (point.evidence ?? []).map(id => citedAs(id, item.seq)).filter(Boolean).map(({ data }) => data);
      if (point.material) places.push(point);
      const lines = places.map(({ material, position }) => {
        if (page.readable(material)) used.add(material);
        return page.readable(material) ? `《${title(material)}》${page.positionText(position)}` : project().materials.some(entry => entry.id === material) ? `《${title(material)}》（原文已撤回）` : unseen;
      });
      return lines.length ? `\n　依据：${lines.join("；")}` : "";
    };
    add("摘要", [data.summary]);
    add("决策请求", [data.request, data.amount && "金额及用途：" + data.amount]);
    add("方案对比", kept("options").map(item => (item.id === data.option ? "【建议】" : "") + item.data.name + (item.data.baseline && item.data.name !== "维持现状或暂缓" ? "（维持现状或暂缓）" : "")
      + page.forms.option.filter(([name]) => !["name", "baseline"].includes(name) && item.data[name]).map(([name, text]) => `\n${text}：${item.data[name]}`).join("")), "尚未记录");
    add("战略依据", [data.strategy], "尚未填写");
    add("成败设想", kept("outlooks").map(item => page.outlookLines(item, frozen, data.snapshot?.subjects).join("\n")), parts?.outlooks ? "尚未填写" : "");
    add("关键假设", kept("assumptions").map(item => `「${word("status", item.data.status)}」${item.data.statement}`), "尚未记录");
    add("财务结果", kept("valuations").map(item => page.figures(item)), "没有测算");
    add("最坏情景", [data.worst], parts?.outlooks?.length ? "见上面的「成败设想」" : "尚未填写");
    add("前提条件和阻断项", kept("prerequisites").map(({ data }) => `${data.text}（${data.kind !== "manual" ? "按数值或证据判断" : data.met ? "已确认满足" : "尚未确认满足"}${data.blocking ? "，未满足时阻断决议" : ""}）`), "没有前提条件");
    add("未关闭的问题", kept("gaps").map(({ data }) => data.question + (data.blocking ? "（阻断决议）" : "") + (data.due ? `　期限 ${data.due}` : "")), "没有");
    add("执行计划", [data.plan], "尚未填写");
    add("投入计划", kept("tranches").map(item => page.trancheLine(item, frozen)));
    // Word for word. A summary can't stand in for it.
    const written = item => `${word("role", item.data.role)}　${item.data.model ? "模型 " + item.data.model : person(item.author)}${challenges(item) ? "" : "：" + word("stance", item.data.stance)}\n`
      + (muted(item) ? gone() : hidden.has(item.id) ? "依据的材料不允许导出" : item.data.points.map((point, index) => [`${word("point", point.kind)}：${point.text}${basis(point, item)}`, ...replies.filter(reply => reply.data.to === item.id && reply.data.point === index)
        .map(reply => `　回应（${word("reply", reply.data.reply)}，${person(reply.author)}）：${reply.data.points[0].text}${basis(reply.data.points[0], reply)}`)].join("\n")).join("\n"));
    add("反对意见和无法回答的问题", kept("dissent").filter(item => !challenges(item)).map(written), "没有收到反对意见");
    const asked = kept("dissent").filter(challenges).map(written);
    add("指定反方的意见", asked.length ? ["由评审发起时指定的人专门提出，不代表本人的结论。", ...asked] : []);
    add("还没有收齐的评审", (parts?.waiting ?? []).map(id => `${label("round:" + id)}：提交这份材料时还没有开启，里面的意见没有列入。`));
    add("取消的评审", (parts?.cancelled ?? []).map(id => {
      const now = state({ id, data: { reviewers: [] } });
      return `${label("round:" + id)}：${record("round", id)?.data.cancelled ?? ""}。取消前有 ${now.submitted} 人提交过意见，内容没有公开。`;
    }));
    add("引用的材料", [...used].map(id => project().materials.find(item => item.id === id)).map(item =>
      [item.title, item.published && "发布于 " + item.published.slice(0, 10), "放入于 " + page.day(item.added), "版本 " + item.digest.slice(0, 8), item.origin].filter(Boolean).join("　")));
    if (parts?.changes) {
      const { fields, records, added, removed } = parts.changes, names = Object.fromEntries(page.forms.memo.map(([name, text]) => [name, text]));
      add("和上一版相比", [fields.length && "改写了：" + fields.map(name => names[name]).join("、"),
        ...records.map(([type, id, from, to]) => `${from === 0 ? "新增" : to === 0 ? "不再包含" : "改动"}${page.types[type]}：${label(`${type}:${id}`)}`),
        added.length && "新增材料：" + added.map(title).join("、"), removed.length && "不再包含材料：" + removed.map(title).join("、")], "内容没有变化");
    }
    return result;
  }

  function showMemo(id) {
    const memo = record("memo", id);
    page.modal(memo.data.title, `<p class="muted">${esc(`${page.moment(memo.at)} · ${person(memo.author)}`)}。内容来自提交那一刻的记录，后来的修改不会改变它。</p>
      <div class="inv-memo">${memoSections(memo).map(([name, lines]) => `<h3>${esc(name)}</h3>${lines.map(line => `<p class="inv-prose">${esc(line)}</p>`).join("")}`).join("")}</div>
      <div class="actions">${button("存为 Markdown", "inv-memo-save", id)}</div>`);
  }

  /** The service checks access again and notes the export. */
  function saveMemo(id) {
    page.dialog("存为文件", `<p>文件会离开 Spark，之后撤回材料或收回权限都影响不到它。请只发给可以看到这些内容的人。</p>`, "保存文件", () => page.perform(async () => {
      const { hidden } = await page.post("investment_memo_export", { id: project().id, memo: id });
      writeMemo(id, hidden);
      page.done("已保存。");
    }));
  }

  function writeMemo(id, hidden) {
    // Others read the file, so「我」would not tell them who wrote it.
    const person = member => project().members.find(item => item.member === member)?.name || page.person(member).replace(/^我$/, `成员 ${member.slice(0, 8)}`);
    const memo = record("memo", id), head = `# ${memo.data.title}\n\n${project().info.data.name}　·　${person(memo.author)}　·　${page.day(memo.at)}`;
    const text = [head, ...memoSections(memo, person, { hidden }).map(([name, lines]) => `## ${name}\n\n${lines.map(line => "- " + line.replaceAll("\n", "\n  ")).join("\n")}`)].join("\n\n") + "\n";
    page.download(new TextEncoder().encode(text), page.fileStem(memo.data.title, new Date(memo.at * 1000)) + ".md", "text/markdown;charset=utf-8");
  }

  // Who sees a material. The lead and the person who put it in always do.

  const limits = () => capable() && page.capabilities().service === "team" && project()?.info.kind !== "security";

  function audience(viewers) {
    if (!limits()) return "";
    const others = project().members.filter(item => item.active && item.member !== page.me() && item.access !== "lead");
    return `<fieldset><legend>谁能看到</legend><label class="inv-flag"><input type="checkbox" name="limited"${viewers?.length ? " checked" : ""}><span>只让部分参与人看到
      <small>负责人始终能看到。其他人只会看到「${unseen}」，用到它的数值和文字也不显示。已经看过或导出的内容无法收回。</small></span></label>
      ${others.map(item => `<label class="inv-flag"><input type="checkbox" data-viewer="${esc(item.member)}"${viewers?.includes(item.member) ? " checked" : ""}><span>${esc(person(item.member))}</span></label>`).join("")}</fieldset>`;
  }

  /** Empty means everyone. Left out where it doesn't apply. */
  const viewers = () => limits() ? { viewers: field("limited").checked ? [page.me(), ...picked("viewer")] : [] } : {};
  const audienceText = item => item.viewers?.length ? "只有部分参与人能看到：" + item.viewers.map(person).join("、") : "";

  // Decisions: who answers for them, and deciding again as if for the first time

  const renderDuties = ({ id, data }) => {
    const people = [data.proposer && "提出人 " + person(data.proposer), data.owner && "担责人 " + person(data.owner)].filter(Boolean);
    const earlier = data.renews && record("decision", data.renews);
    return `${people.length ? `<p class="muted">${esc(people.join(" · "))}</p>` : ""}${earlier ? `<p>${button(`重新论证了 ${dated(earlier)} 的决议`, "inv-renewed", id, "inv-link")}</p><p class="inv-prose">${esc("如果今天第一次看：" + data.afresh)}</p>` : ""}`;
  };
  const dated = item => item.data.date ?? page.day(item.at);

  const lookedBack = data => [data.stands && "当时的理由：" + word("stands", data.stands), data.process && "当时的过程：" + word("process", data.process),
    data.nextReview && "下次回看：" + data.nextReview].filter(Boolean).map(line => "\n" + line).join("");

  /** Shown before the result is written, so that it is judged by what was known then. */
  function reasoned(id) {
    const { data } = record("decision", id), corrections = current("decision").filter(item => item.data.kind === "correction" && item.data.about === id);
    return `<blockquote class="review-quote inv-prose">${esc(`${dated(record("decision", id))}　${data.conclusion ? word("conclusion", data.conclusion) : data.action ? word("action", data.action) : word("decision", data.kind)}\n当时的理由：${data.reason}`)}</blockquote>${corrections.map(item => `<p class="inv-prose"><span class="muted">后来更正：</span>${esc(item.data.reason)}</p>`).join("")}
      ${data.memo && record("memo", data.memo) ? `<p class="muted">${esc("依据的决策材料：" + record("memo", data.memo).data.title)}</p>` : ""}`;
  }

  // What a decision rests on. Changes of who does what by when say nothing about whether it still holds.
  const assumed = ["thesis", "condition", "observation", "calculation", "outlook", "option"];
  const routine = new Set(["owner", "due", "nextReview", "reason", "signal", "note", "correction", "feed"]);

  /** What became different between a decision and a later one, or today. */
  function changedAfter(decision, later) {
    const kept = item => new Map(item.data.snapshot.records.filter(([type]) => assumed.includes(type)).map(([type, id, rev]) => [`${type}:${id}`, versions(type, id).find(entry => entry.rev === rev)]));
    const before = kept(decision), after = later ? kept(later) : new Map(assumed.flatMap(type => current(type).map(item => [page.key(item), item]))), lines = [];
    for (const [name, old] of before) {
      if (!old?.data) continue;
      const now = after.get(name), title = `${page.types[old.type]}「${label(name, old.data)}」`;
      if (!now?.data) { lines.push(title + "：后来删除"); continue; }
      const found = now.rev === old.rev ? [] : page.differences(now, old).filter(([field]) => !routine.has(field)).map(([, line]) => line);
      if (found.length) lines.push([title, ...found].join("\n　"));
      else if (old.type === "calculation" && JSON.stringify(old.data.result) !== JSON.stringify(now.data.result)) lines.push(title + "：用到的数值变了");
    }
    const added = assumed.map(type => [type, [...after].filter(([name, item]) => item?.type === type && !before.has(name)).length]).filter(([, count]) => count);
    if (added.length) lines.push("后来新增：" + added.map(([type, count]) => `${page.types[type]} ${count}`).join("、"));
    return lines;
  }

  const renderChanged = lines => `<h3>上次的依据后来有哪些变化</h3>${lines.map(line => `<p class="inv-prose">${esc(line)}</p>`).join("") || nothing("没有变化。")}`;

  /** The own answer comes first and the earlier reasons after it. */
  function renewForm(id) {
    page.dialog("重新论证", `<p>先写自己的看法，再看上次的理由和后来的变化。上次的决议不会改动，它的复核提醒也照旧。</p>
      <label>如果今天第一次看，还会这样决定吗？为什么？<textarea name="afresh" rows="5" required maxlength="4000"></textarea></label>`, "继续", () => {
      const afresh = input("afresh"), earlier = record("decision", id);
      if (!afresh) return page.notify("请先写自己的看法。", true);
      page.edit("decision", null, { kind: "resolution", conclusion: "deferred", renews: id, afresh }, "重新论证");
      $("inv-conflict").innerHTML = `<p class="inv-prose">${esc("如果今天第一次看：" + afresh)}</p><h3>上次的决议</h3>${reasoned(id)}${renderChanged(changedAfter(earlier))}`;
    });
  }

  function showRenewed(id) {
    const decision = record("decision", id), earlier = record("decision", decision.data.renews);
    page.modal("重新论证", `<p class="inv-prose">${esc("如果今天第一次看：" + decision.data.afresh)}</p><h3>上次的决议</h3>${reasoned(earlier.id)}${renderChanged(changedAfter(earlier, decision))}`);
  }

  // Across projects

  function renderPassed({ record: { data, at }, project: item, corrections, memo, outcome, next, due }) {
    const day = data.date ?? new Intl.DateTimeFormat("en-CA", { timeZone: item.timezone }).format(new Date(at * 1000));
    return `<article class="inv-item"><div class="inv-line"><span><strong>${esc(item.name)}</strong>　<span class="muted">${esc(`${day} · ${word("conclusion", data.conclusion)}${item.state === "archived" ? " · 已归档" : ""}`)}</span></span>
      ${due ? chip("该回看了", true) : ""}<div class="actions">${button("打开项目", "inv-open", item.id)}</div></div>
      <p class="inv-prose">${esc("当时的理由：" + data.reason)}</p>${corrections.map(entry => `<p class="inv-prose"><span class="muted">后来更正：</span>${esc(entry.reason)}</p>`).join("")}
      ${memo ? `<p class="muted">${esc("依据的决策材料：" + memo)}</p>` : ""}${outcome ? `<p class="inv-later">${esc("最近一次回看：" + outcome.data.reason + lookedBack({ ...outcome.data, nextReview: "" }))}</p>` : ""}
      <p class="muted">${next ? `${due ? "应在" : "下次在"} ${esc(next)} 回看` : outcome ? "已回看，没有定下次日期" : "没有定回看日期"}${due && item.state === "archived" ? "。项目已归档，先恢复才能记录" : ""}</p></article>`;
  }

  function showLessons() {
    page.perform(async () => {
      const found = [], passed = [];
      let after = "";
      do {
        const next = await page.post("investment_lessons", { after });
        for (const item of next.items) {
          found.push(...item.found.map(entry => ({ ...entry, project: item })));
          if (item.passed) passed.push({ ...item.passed, project: item });
        }
        after = next.next;
      } while (after);
      found.sort((a, b) => b.record.at - a.record.at);
      const day = item => new Intl.DateTimeFormat("en-CA", { timeZone: item.project.timezone }).format(new Date(item.record.at * 1000));
      // The ones to look at now come first, and those without a day last.
      passed.sort((a, b) => b.due - a.due || (a.next || "9999").localeCompare(b.next || "9999") || b.record.at - a.record.at);
      page.modal("跨项目复盘", `${passed.length ? `<h3>没有推进的项目　${passed.length}</h3><p class="muted">最近一次决议是否决或暂缓的项目。到期后回答：当时的理由现在还成立吗？</p>${passed.map(renderPassed).join("")}` : ""}
        <p class="muted">决策后来的结果，以及预算和实际的偏差，按原因归在一起。资产记录只在 Mac 上填写和查看，数据不离开那台电脑。</p>
        ${[...Object.keys(words.cause), undefined].map(cause => {
          const items = found.filter(item => item.record.data.cause === cause);
          return items.length ? `<h3>${esc(cause ? word("cause", cause) : "没有写明原因")}　${items.length}</h3>${items.map(item => `<article class="inv-item">
            <p class="muted">${esc(`${item.project.name} · ${day(item)}`)}</p>${item.about ? `<p class="muted">${item.record.type === "variance" ? "偏差" : "当时"}：${esc(item.about)}${item.record.type === "variance" ? "　" + esc(page.periodName(item.record.data.period)) : ""}</p>` : ""}
            <p class="inv-prose">${esc(item.record.data.reason)}</p>${item.record.data.lesson ? `<p class="inv-prose"><strong>经验：${esc(item.record.data.lesson)}</strong></p>` : ""}${(item.corrections ?? []).map(entry => `<p class="inv-prose"><span class="muted">后来更正：</span>${esc(entry.reason)}</p>`).join("")}</article>`).join("")}` : "";
        }).join("") || nothing("在项目里记录决策的结果，或说明预算和实际的偏差，这里会按原因归在一起。")}`);
    });
  }

  // Lists and history

  const brief = latest => [["评审与决策材料", latest.filter(item => item.data && (["round", "memo"].includes(item.type) || item.type === "opinion" && item.data.state === "submitted")).map(item =>
    (item.type === "round" ? item.data.cancelled ? "已取消的评审：" : "评审：" : item.type === "memo" ? "提交了决策材料：" : "") + label(page.key(item)))]];

  function describe(type, name, value, data = {}) {
    if (type === "round" && name === "reviewers") return value.map(item => `${person(item.member)}（${word("role", item.role)}）`).join("、");
    if (name === "materials") return value.map(title).join("、");
    if (type !== "opinion") return null;
    if (name === "points") return (data.materials ?? []).some(id => !page.readable(id)) ? gone() : value.map(point => `${word("point", point.kind)}：${point.text}`).join("；");
    if (name === "point") return String(value + 1);
    if (name === "round") return label("round:" + value);
    if (name === "to") return label("opinion:" + value);
    return { role: words.role, stance: words.stance, reply: words.reply, state: words.opinion }[name]?.[value] ?? null;
  }

  /** The name of an opinion. It has no title of its own. */
  const opinionName = data => data.to ? `对「${label("opinion:" + data.to)}」的回应` : `${word("role", data.role)}意见${data.model ? "（模型）" : ""}`;

  const actions = {
    "inv-round": roundForm, "inv-round-cancel": cancelForm, "inv-opinion": opinionForm, "inv-reply": replyForm,
    "inv-point-add": () => { if ($("inv-points").children.length < 20) $("inv-points").insertAdjacentHTML("beforeend", pointRow({ kind: "failure", text: "" })); },
    "inv-point": value => {
      const [id, index] = value.split("|"), point = record("opinion", id).data.points[Number(index)];
      page.showMaterial(point.material, { evidence: { data: { material: point.material, position: point.position } } });
    },
    "inv-cited": value => {
      const [id, rev] = value.split("|"), evidence = versions("evidence", id).find(item => item.rev === Number(rev));
      page.showMaterial(evidence.data.material, { evidence });
    },
    "inv-memo-write": memoForm, "inv-memo": showMemo, "inv-memo-save": saveMemo, "inv-lessons": showLessons, "inv-renew": renewForm, "inv-renewed": showRenewed
  };
  return { lookedBack, reasoned, renderDuties, renewing, actions, audience, audienceText, brief, capable, describe, gone, opinionName, renderReviews, unseen, viewers, withheld };
};
