// Valuations, expectations beside results, plans, promises, investigations, lists of companies,
// what could go right and wrong, who was interviewed, and subjects side by side.
// Loaded before investment.js, which passes in its own helpers.
globalThis.createInvestmentAnalysis = page => {
  "use strict";
  const { $, esc, button, select, control, field, input, heading, nothing, chip, menu, add, word, words } = page;
  Object.assign(words, {
    promise: { open: "跟踪中", kept: "已兑现", missed: "未兑现", revised: "已调整", dropped: "已放弃" },
    cause: { information: "信息不足", judgement: "判断有误", execution: "执行偏差", external: "外部变化" },
    method: { cashflow: "项目现金流", dcf: "现金流折现", multiple: "可比倍数" },
    terminal: { growth: "永续增长", multiple: "退出倍数" },
    basis: { equity: "扣除净负债后价值的倍数", enterprise: "企业价值倍数" },
    investigation: { draft: "草稿", approved: "已批准", running: "运行中", paused: "已暂停", completed: "已完成", stopped: "已停止" },
    step: { pending: "等待", running: "进行中", done: "完成", failed: "没有完成", skipped: "已跳过" },
    finding: { fact: "事实", counter: "反证", inference: "推断", unknown: "未知项", next: "后续行动" },
    guidance: { below: "低于指引", above: "高于指引", within: "在指引内" },
    informant: { customer: "已买的客户", prospect: "没买的客户", former: "前员工", peer: "同行", expert: "专家", company: "公司自己" },
    tranche: { planned: "计划中", reserved: "已预留", committed: "已承诺", paid: "已投出", cancelled: "已取消" },
    standing: { watch: "关注中", focus: "重点", paused: "暂缓", excluded: "已排除" }
  });
  Object.assign(page.types, { preview: "发布前预期", promise: "管理层承诺", variance: "偏差说明", calculation: "测算", investigation: "调查", finding: "调查结果", outlook: "成败设想", tranche: "投入计划" });
  Object.assign(page.fieldNames, {
    topic: "主题", speaker: "谁说的", cause: "主要原因", action: "措施", items: "指标和预期", low: "指引下限", high: "指引上限", expected: "我的预期", guidance: "公司的说法",
    method: "方法", currency: "币种", year: "基准年", option: "对应方案", terminal: "终值", basis: "倍数的口径", inputs: "填写的数值", peers: "可比公司", multiple: "倍数",
    scenarios: "情景", changes: "情景", sensitivity: "敏感性", rows: "敏感性取值", columns: "敏感性取值", note: "备注", steps: "步骤", limits: "上限", entity: "对象",
    round: "轮次", elapsed: "用时（秒）", step: "步骤", investigation: "调查", used: "已采用", feed: "数据来源", observation: "引用的数值", secrets: "保密词",
    strength: "最突出的强项", upside: "做成了会怎样", premises: "要同时成立的判断", downside: "最坏会怎样", calculation: "测算", subject: "对象", subjects: "研究对象", informant: "访谈来源", override: "提前投出的理由"
  });
  Object.assign(page.reasons, {
    external_off: "项目设置里没有允许外部查询。", secret_in_query: "查询内容含有项目的保密词，没有保存。", plan_locked: "计划批准后不能修改，请另建一次调查。",
    investigation_state: "调查的状态刚有变化，请重新打开项目。", investigation_running: "这次调查正在一台 Mac 上运行，请等它结束，或在那台 Mac 上暂停。",
    conditions_open: "还有条件没有确认满足。仍要标为已投出时，请写明理由。", tranche_paid: "已投出的一期不能删除。记错时请改为已取消，并写明更正原因。",
    source_closed: "这个来源的条款不允许把内容交给模型。", subject_in_use: "还有指标或成败设想属于这个对象，不能移除。请先把它们改到别的对象，或删除它们。"
  });
  /** Older services refuse these fields, so nothing offers them there. */
  const paired = () => page.capabilities()?.investment?.outlook === true;
  page.forms.metric.splice(-1, 0, ["subject", "属于哪个对象", "subject?", "选择后会出现在「对象对照」里", paired]);
  page.forms.evidence.splice(1, 0, ["informant", "访谈来源", "informant?", "来自访谈时填写。没买的客户和前员工常常说得最直接", paired]);
  page.forms.outlook = [["title", "标题", "line", "例如：独立发展的情形"], ["subject", "对象", "subject?"], ["option", "对应方案", "option#", "", () => page.project().info.kind === "enterprise"],
    ["strength", "最突出的强项", "text", "只写一项。没有突出的强项，也请写明"], ["upside", "做成了会怎样", "text", "能有多大，凭什么这样估计"],
    ["premises", "要同时成立的判断", "thesis[]"], ["downside", "最坏会怎样", "text", "会损失多少，能不能承受"], ["calculation", "依据的测算", "calculation#"], ["note", "备注", "text"]];
  Object.assign(page.forms, {
    promise: [["topic", "主题", "line", "例如：毛利率"], ["statement", "承诺的内容", "text", "写明做到什么、到什么时候"], ["speaker", "谁说的", "line", "例如：首席财务官，第二季度说明会"],
      ["due", "兑现期限", "date", "到期后会出现在日历里"], ["status", "状态", "promise"], ["reason", "这样判断的依据", "text", "", draft => draft.status !== "open"]],
    variance: [["metric", "指标", "metric*"], ["period", "期间", "period*"], ["cause", "主要原因", "cause"], ["reason", "说明", "text"], ["owner", "负责人", "member"],
      ["action", "措施", "text"], ["due", "期限", "date"]]
  });
  const paid = draft => draft.status === "paid";
  page.forms.tranche = [["name", "名称", "line", "例如：第一期，设备采购"], ["amount", "金额", "line", "只填数字，写全额，例如 30000000"], ["currency", "币种", "line", "例如 CNY"], ["status", "状态", "tranche"],
    ["conditions", "要先满足的条件", "prerequisite[]"], ["due", "预计投出日", "date", "到这一天会提醒"], ["paidOn", "实际投出日", "date", "", paid],
    ["override", "条件没有满足仍投出的理由", "text", "", draft => paid(draft) && (draft.override || unmet(draft).length > 0)],
    ["correction", "更正原因", "text", "改动已投出的金额、币种、日期或状态时必须填写", (_, old) => old && paid(old.data)], ["note", "备注", "text"]];
  for (const group of ["promise", "cause", "tranche"]) page.requiredChoices.add(group);

  // The same as contracts/schemas/investment/starters.json. A test compares the two.
  const starters = [
    { name: "营业收入", unit: "亿元", money: true, span: "single" }, { name: "毛利率", unit: "%", money: false, span: "single" },
    { name: "净利润", unit: "亿元", money: true, span: "single" }, { name: "经营活动现金流", unit: "亿元", money: true, span: "single" },
    { name: "资本开支", unit: "亿元", money: true, span: "single" }, { name: "研发费用率", unit: "%", money: false, span: "single" },
    { name: "存货周转天数", unit: "天", money: false, span: "single" }, { name: "资产负债率", unit: "%", money: false, span: "instant" }
  ];
  // What to write down so that a number means the same to everyone. Also from starters.json.
  const definitions = [
    { words: ["签约额", "订单额", "新签"], hint: "签下的合同总额，不等于收入。收入要在交付之后分期确认，两者分成两个指标。" },
    { words: ["ARR", "MRR", "年度经常性", "月度经常性", "经常性收入"], hint: "只算会自动续下去的订阅收入。一次性费用、实施费和还没生效的合同不算。" },
    { words: ["累计"], hint: "累计数只会上升，看不出放慢。请另记每一期新增的数。" },
    { words: ["获客成本", "CAC"], hint: "写明是否包含自然流量带来的客户。把免费来的客户算进去，付费渠道的成本会显得偏低。" },
    { words: ["活跃用户", "DAU", "MAU", "日活", "月活"], hint: "写明做了什么才算活跃，按天、周还是月计算。只是打开过和真正用过差别很大。" },
    { words: ["流失率", "留存率", "续约率"], hint: "写明按客户数还是按金额，按月还是按年。扩容带来的收入会掩盖流失。" },
    { words: ["GMV", "成交额", "交易额"], hint: "平台上的成交总额，不是公司的收入。收入只是其中抽成的部分。" },
    { words: ["毛利"], hint: "写明成本里包括什么。客服、云服务和支付手续费不计入，毛利率会偏高。" },
    { words: ["市场规模", "TAM", "市场空间"], hint: "写明按客户数乘以价格算，还是引用机构的总数。只算真正可能购买的客户。" },
    { words: ["LTV", "客户终身价值", "生命周期价值"], hint: "用毛利而不是收入计算，并写明假设客户会留多久。" },
    { words: ["增长率", "增速", "同比", "环比"], hint: "写明和哪一期比。基数很小时，百分比会显得很高，请同时记录绝对数。" },
    { words: ["现金消耗", "烧钱", "可用月数"], hint: "写明是否扣除了收入，有没有计入一次性的融资或付款。" }
  ];
  /** Hints for a metric that goes by a name people define in different ways. */
  const defined = name => definitions.filter(item => item.words.some(word => name.toLowerCase().includes(word.toLowerCase()))).map(item => item.hint);
  const currencies = { CNY: "元", HKD: "港元", USD: "美元" }, markets = { 内地: "CNY", 香港: "HKD", 美国: "USD" };
  const regions = { A股: "内地", 港股: "香港", 美股: "美国" }, region = market => regions[market] ?? market;

  function starterChanges(currency, existing = new Set()) {
    return starters.filter(item => !existing.has(item.name)).map(item => {
      const money = item.money && currencies[currency];
      return { type: "metric", id: page.newID("m"), base: 0, data: { name: item.name, scope: "consolidated", span: item.span,
        unit: money ? "亿" + money : item.unit, ...(money ? { currency } : {}) } };
    });
  }

  /** The cells of one line. A line from a spreadsheet is split at its tabs only, and quotes keep commas together. */
  function split(line) {
    const marks = line.includes("\t") ? "\t" : ",，;；", cells = [""];
    let quoted = false;
    for (const letter of line) {
      if (letter === '"') quoted = !quoted;
      else if (marks.includes(letter) && !quoted) cells.push("");
      else if (letter !== "\uFEFF") cells[cells.length - 1] += letter;
    }
    return cells.map(cell => cell.trim());
  }

  /** Lines of「名称，代码，市场，币种」. Lines that can't be used are named, not dropped in silence. */
  function companies(text) {
    const found = [], problems = [], seen = new Set();
    for (const [index, raw] of text.split(/\r\n|\r|\n/).entries()) {
      const cells = split(raw);
      if (!cells.some(Boolean)) continue;
      if (!found.length && !problems.length && ["名称", "公司", "公司名称", "name"].includes(cells[0].toLowerCase())) continue;
      const [name, code = "", place = "", unit = ""] = cells, market = place.replaceAll(" ", ""), currency = unit ? unit.toUpperCase() : markets[region(market)] ?? "";
      if (!name || name.length > 120 || code.length > 40 || market.length > 40) { problems.push(`第 ${index + 1} 行没有名称，或内容太长。`); continue; }
      if (currency && !/^[A-Z]{3}$/.test(currency)) { problems.push(`第 ${index + 1} 行的币种不是三个字母的代码。名称里有逗号时，请给名称加上引号。`); continue; }
      if (cells.slice(4).some(Boolean)) { problems.push(`第 ${index + 1} 行超过四列。`); continue; }
      const key = [name, code, market].join("|");
      if (seen.has(key)) continue;
      if (found.length === 50) { problems.push(`一次最多 50 家，第 ${index + 1} 行以后没有读取。`); break; }
      found.push(Object.fromEntries(Object.entries({ name, code, market, currency }).filter(([, value]) => value)));
      seen.add(key);
    }
    return { found, problems };
  }

  // Words for figures

  const short = (value, places = 2) => {
    if (!/^-?\d+(\.\d+)?$/.test(value ?? "")) return value ?? "";
    // Digits are cut as text, so a long amount never passes through binary floating point.
    const [whole, rest = ""] = value.replace("-", "").split("."), scale = 10n ** BigInt(places);
    let number = BigInt(whole + rest.padEnd(places + 1, "0").slice(0, places + 1));
    number = (number + 5n) / 10n;
    const tail = String(number % scale).padStart(places, "0").replace(/0+$/, "");
    const text = (number / scale).toLocaleString("en-US") + (tail ? "." + tail : "");
    return value.startsWith("-") && text !== "0" ? "-" + text : text;
  };
  const metric = id => page.record("metric", id);
  /** A deleted metric keeps its name. */
  const metricName = id => page.label("metric:" + id) || "指标";
  /** The metric as an approved plan was measured, or as it last was. */
  function planMetric(row) {
    const approval = row.approved && page.current("decision").findLast(entry => ["approved", "conditional"].includes(entry.data.conclusion));
    const kept = approval && approval.data.snapshot?.records.find(([type, id]) => type === "metric" && id === row.metric);
    const all = page.versions("metric", row.metric);
    return (kept && all.find(entry => entry.rev === kept[2])) ?? all.findLast(entry => entry.data) ?? null;
  }

  function change(difference, id, own = metric(id)) {
    if (!difference?.change) return "";
    const signed = text => text.startsWith("-") ? "−" + text.slice(1) : text === "0" ? "0" : "+" + text;
    return own?.data.unit === "%" ? `${signed(short(difference.change))} 个百分点`
      : signed(short(difference.change)) + (difference.ratio === undefined ? "" : `（${signed(short(difference.ratio))}%）`);
  }

  const known = (cell, id, own = metric(id)) => cell.value !== undefined ? page.amount(cell.value, own)
    : cell.state === "unconfirmed" ? "未确认" : word("cell", cell.state);

  const results = {
    npv: "净现值", irr: "内部回报率", payback: "回收期", discountedPayback: "折现回收期", flows: "预测期现值", terminal: "终值现值", enterprise: "企业价值",
    terminalShare: "终值占企业价值", equity: "扣除净负债后的价值", perShare: "每份价值", multipleLow: "可比倍数（最低）", multipleMedian: "可比倍数（中位）", multipleHigh: "可比倍数（最高）",
    equityLow: "扣除净负债后的价值（按最低）", equityMedian: "扣除净负债后的价值（按中位）", equityHigh: "扣除净负债后的价值（按最高）", perShareLow: "每份价值（按最低）",
    perShareMedian: "每份价值（按中位）", perShareHigh: "每份价值（按最高）"
  };
  const flow = key => /^flow-(\d+)$/.exec(key)?.[1];
  const inputName = (key, method) => flow(key) !== undefined ? (flow(key) === "0" ? "期初现金流" : `第 ${flow(key)} 年现金流`)
    : { rate: "折现率", growth: "永续增长率", scale: "现金流系数", base: method === "dcf" ? "末年基数" : "公司自己的基数", multiple: "退出倍数", debt: "净负债", shares: "份数" }[key] ?? key;

  /** One value along the edge of a sensitivity table. */
  const edge = (key, value) => value + (["rate", "growth", "scale"].includes(key) ? "%" : key === "multiple" ? " 倍" : "");

  function result(key, value, unit) {
    if (Array.isArray(value)) return value.map(item => short(item) + "%").join("、");
    const text = short(value);
    if (key.endsWith("ayback")) return text + " 年";
    if (key === "terminalShare") return text + "%";
    return key.startsWith("multiple") ? text + " 倍" : key.startsWith("perShare") ? text : `${text} ${unit}`;
  }

  function problem(text, method) {
    const [code, key = ""] = text.split(":"), name = key && inputName(key, method);
    return {
      missing: `缺少${name}，没有当作零。`, undisclosed: `${name}引用的数值未披露。`, incomparable: `${name}引用的数值不可比。`, absent: `${name}引用的数值缺失。`,
      unconfirmed: `${name}引用的数值还没有确认。`, withdrawn: `${name}依据的材料已撤回，或你无权查看。`, irr_none: "现金流没有由负转正或由正转负，算不出内部回报率。",
      irr_range: "内部回报率不在 −90% 到 1000% 之间，没有给出。", irr_multiple: "现金流不止一次变号，有多个内部回报率，不能只看其中一个。",
      not_recovered: `${key === "payback" ? "" : "折现后"}在预测期内没有收回投入。`, growth_too_high: "永续增长率不低于折现率，终值没有意义。",
      terminal_not_positive: "末年数值不是正数，不能用来推算终值。", base_not_positive: "基数不是正数，这种倍数不适用。",
      shares_not_positive: "份数不是正数，没有计算每份价值。", too_large: `${results[key] ?? ""}超出可以显示的范围。`
    }[code] ?? text;
  }

  // Lists inside a record, for the history and the comparison of two versions

  function item(type, value, method) {
    if (type === "investigation") return `${value.question}（${word("step", value.state)}）`;
    if (value.metric) return [metricName(value.metric), value.low && "下限 " + value.low, value.high && "上限 " + value.high, value.expected && "预期 " + value.expected, value.guidance, value.question].filter(Boolean).join(" ");
    if (value.changes) return `${value.name}（${value.changes.map(entry => item(type, entry, method)).join("，")}）`;
    if (value.multiple) return `${value.name} ${value.multiple} 倍`;
    if (!value.key) return value.name ?? "";
    return `${inputName(value.key, method)} ${value.value !== undefined ? edge(value.key, value.value) : (value.observation ? page.label("observation:" + value.observation) : "没有填写")}`;
  }

  /** Text for a field only these records have, or null. */
  function describe(type, name, value, data = {}) {
    if (Array.isArray(value) && value.some(entry => entry && typeof entry === "object")) return value.map(entry => item(type, entry, data.method)).join("；");
    if (name === "feed") return `SEC ${value.tag}，${value.filed ?? ""} 申报`;
    if (name === "limits") return `${value.rounds} 轮，${value.minutes} 分钟，$${value.cost}`;
    if (name === "sensitivity") return ["row", "column"].map(side => `${inputName(value[side], data.method)} ${value[side + "s"].map(entry => edge(value[side], entry)).join("、")}`).join("，");
    if (name === "option") return page.label("option:" + value);
    if (name === "investigation") return page.label("investigation:" + value);
    if (type === "finding" && name === "step") return page.record("investigation", data.investigation)?.data.steps.find(step => step.key === value)?.question ?? "已不在计划里";
    if (["method", "terminal", "basis"].includes(name) && type === "calculation") return word(name, value);
    if (type === "investigation" && name === "state") return word("investigation", value);
    if (type === "finding" && name === "kind") return word("finding", value);
    return null;
  }

  // Metrics tab

  const feedText = (feed, cik) => {
    const text = `SEC ${[feed.form, feed.filed].filter(Boolean).join("，")}`;
    const url = cik && feed.accession ? `https://www.sec.gov/Archives/edgar/data/${Number(cik)}/${feed.accession.replaceAll("-", "")}/${feed.accession}-index.htm` : "";
    return url ? page.link(url, text) : esc(text);
  };

  function renderPreviews(data) {
    const items = page.current("preview").sort((a, b) => b.data.period.end.localeCompare(a.data.period.end));
    return heading("预期对照", page.editable() && page.current("metric").length ? button("写下预期", "inv-preview") : "") + (items.map(entry => {
      const rows = data.previews[entry.id] ?? [], { period, note, title } = entry.data;
      const cell = (value, id) => esc(known(value, id)) + (value.change ? `<br><small>实际 ${esc(change(value, id))}</small>` : "")
        + (value.revised ? `<br><small class="inv-alert">公司后来更新为 ${esc(page.amount(value.revised, metric(id)))}</small>` : "");
      const guide = ({ low, high, metric: id }) => {
        const amount = value => page.amount(value, metric(id));
        return low && high ? (low === high ? amount(low) : `${low} 到 ${amount(high)}`) : low ? "不低于 " + amount(low) : high ? "不高于 " + amount(high) : "—";
      };
      return `<article class="inv-item"><div class="inv-line"><strong>${esc(title)}</strong><span class="muted">${esc(`${page.periodName(period)}　保存于 ${page.moment(entry.at)}`)}</span>${menu(entry)}</div>
        ${note ? `<p class="inv-prose">${esc(note)}</p>` : ""}
        ${rows.some(row => row.late) ? '<p class="inv-alert">这份预期是在录入实际数值之后写的，不能当作事前的判断。</p>' : ""}
        <div class="inv-scroll"><table><thead><tr>${["指标", "去年同期", "上一期", "公司指引", "我的预期", "实际"].map(name => `<th>${name}</th>`).join("")}</tr></thead><tbody>
        ${rows.map((row, index) => { const own = entry.data.items[index]; return `<tr><th scope="row">${esc(metricName(row.metric))}</th><td>${cell(row.yearAgo, row.metric)}</td><td>${cell(row.previous, row.metric)}</td>
          <td>${esc(guide(own))}${row.guidance ? `<br><small>实际${word("guidance", row.guidance)}</small>` : ""}</td>
          <td>${own.expected ? esc(page.amount(own.expected, metric(row.metric))) : "—"}${row.expected ? `<br><small>实际 ${esc(change(row.expected, row.metric))}</small>` : ""}</td>
          <td><strong>${esc(known(row.actual, row.metric))}</strong></td></tr>`; }).join("")}</tbody></table></div>
        ${entry.data.items.map(own => [own.question && `<p>要看的问题（${esc(metricName(own.metric))}）：${esc(own.question)}</p>`, own.guidance && `<p>公司的说法（${esc(metricName(own.metric))}）：${esc(own.guidance)}</p>`].filter(Boolean).join("")).join("")}</article>`;
    }).join("") || nothing("数据发布前写下指引、自己的预期和要看的问题。保存后不能改，实际数值录入后自动对照。"));
  }

  function renderPromises() {
    const order = entry => (entry.data.status === "open" ? "0" : "1") + (entry.data.due ?? "9");
    return heading("管理层承诺", add("promise", "记录承诺")) + (page.current("promise").sort((a, b) => order(a).localeCompare(order(b))).map(entry => `<article class="inv-item"><div class="inv-line">
      <strong>${esc(entry.data.topic)}</strong>${chip(word("promise", entry.data.status), entry.data.status === "missed")}${menu(entry)}</div><p class="inv-prose">${esc(entry.data.statement)}</p>
      <p class="muted">${esc([entry.data.speaker, entry.data.due && "兑现期限 " + entry.data.due].filter(Boolean).join(" · "))}</p>
      ${entry.data.reason ? `<p>依据：${esc(entry.data.reason)}</p>` : ""}${page.evidenceList(entry)}</article>`).join("") || nothing("记下管理层说过要做到的事，到期后对照结果。"));
  }

  function renderPlan({ plan }) {
    const enterprise = page.project().info.kind === "enterprise";
    if (!plan.length && !enterprise) return "";
    return heading("计划与实际") + (!plan.length ? nothing("录入类别为「预测」的数值后，这里会和实际数值对照。") : `
      ${enterprise ? nothing(plan.some(row => row.approved) ? "标有「批准时」的计划取自最近一次通过的决议，之后改动预测不影响对照。" : "还没有通过的决议，暂时和当前的预测对照。") : ""}
      <div class="inv-scroll"><table><thead><tr><th>指标</th><th>期间</th><th>计划</th><th>实际</th><th>差异</th><th>说明</th></tr></thead><tbody>${plan.map((row, index) => {
        const reason = page.record("variance", row.variance), own = planMetric(row);
        return `<tr><th scope="row">${esc(own ? page.label(page.key(own)) : "指标")}</th><td>${esc(page.periodName(row.period))}</td><td>${row.approved ? "批准时 " : ""}${esc(known(row.plan, row.metric, own))}</td>
          <td>${esc(known(row.actual, row.metric, own))}</td><td>${esc(change(row.difference, row.metric, own))}</td>
          <td class="inv-note">${reason ? esc(`${word("cause", reason.data.cause)}：${reason.data.reason}${reason.data.action ? "　措施：" + reason.data.action : ""}${reason.data.due ? "　期限 " + reason.data.due : ""}`) + menu(reason)
            : page.editable() && row.difference && row.difference.change !== "0" ? button("说明偏差", "inv-variance", String(index), "inv-small") : ""}</td></tr>`;
      }).join("")}</tbody></table></div>`);
  }

  function renderResult({ result: found, method, unit, sensitivity }) {
    const keys = Object.keys(results).filter(key => found.cases.some(entry => entry.values[key] !== undefined)), many = found.cases.length > 1;
    const share = Number(found.cases[0]?.values.terminalShare ?? 0);
    return `${keys.length ? `<div class="inv-scroll"><table>${many ? `<thead><tr><th></th>${found.cases.map(entry => `<th>${esc(entry.name)}</th>`).join("")}</tr></thead>` : ""}<tbody>
        ${keys.map(key => `<tr><th scope="row">${results[key]}</th>${found.cases.map(entry => `<td class="inv-number">${entry.values[key] === undefined ? "—" : esc(result(key, entry.values[key], unit))}</td>`).join("")}</tr>`).join("")}</tbody></table></div>` : ""}
      ${found.cases.flatMap(entry => entry.problems.map(text => `<p class="inv-alert">${esc((many ? entry.name + "：" : "") + problem(text, method))}</p>`)).join("")}
      ${share > 75 ? '<p class="inv-alert">企业价值的四分之三以上来自终值，结果主要取决于终值的假设。</p>' : ""}
      ${sensitivity && found.grid ? `<div class="inv-scroll"><table><caption>${esc(`${results[found.measure]}的敏感性：纵向为${inputName(sensitivity.row, method)}，横向为${inputName(sensitivity.column, method)}`)}</caption>
        <thead><tr><th></th>${sensitivity.columns.map(value => `<th>${esc(edge(sensitivity.column, value))}</th>`).join("")}</tr></thead><tbody>${found.grid.map((row, index) => `<tr><th scope="row">${esc(edge(sensitivity.row, sensitivity.rows[index]))}</th>
          ${row.map(value => `<td class="inv-number">${value === "" ? "不适用" : esc(short(value))}</td>`).join("")}</tr>`).join("")}</tbody></table></div>` : ""}
      <p class="muted">${method === "multiple" ? "倍数由你填写，请在备注里写明来源和日期。" : "各年现金流按年末发生计算。结果只反映填写的假设。"}</p>`;
  }

  function renderCalculations(data) {
    const sealed = entry => data.sealed.some(([id, rev]) => id === entry.id && rev === entry.rev), actions = page.editable() ? button("新建测算", "inv-calculation") : "";
    return heading("测算", actions) + (page.current("calculation").reverse().map(entry => {
      const closed = sealed(entry), old = data.outdated.includes(entry.id), { name, method, unit, currency, option, note } = entry.data;
      return `<article class="inv-item"><div class="inv-line"><strong>${esc(name)}</strong><span class="muted">${esc([word("method", method), unit, currency, option && page.label("option:" + option)].filter(Boolean).join(" · "))}</span>${menu(entry)}</div>
        ${closed ? nothing(`${page.gone()}，用到它的结果不再显示。`) : renderResult(entry.data)}
        ${closed || old ? `<div class="inv-line"><span class="inv-alert">${closed ? "可以改用其他数值后重新计算。" : "引用的数值或计算方法后来有变化，上面是当时的结果。"}</span>${page.editable() ? button("重新计算", "inv-recalculate", entry.id, "inv-small") : ""}</div>` : ""}
        ${note ? `<p class="inv-prose">${esc(note)}</p>` : ""}</article>`;
    }).join("") || nothing("可以算净现值、内部回报率、现金流折现和可比倍数。只用填写或引用的数值，缺一项就说明缺什么，不当作零。"));
  }

  function renderMetrics() {
    const data = page.project().analysis;
    if (!data) return "";
    if (page.past()) return nothing("预期对照、计划与实际和测算只显示现在的结果。");
    return renderPreviews(data) + renderPromises() + renderPlan(data) + renderCalculations(data);
  }

  // Judgement tab: read only, because an investigation needs the models set up on the Mac

  function renderInvestigations() {
    if (!page.project().analysis) return "";
    const items = page.current("investigation").reverse();
    return heading("调查") + nothing("可在 Mac 上新建和运行，这里可以查看计划和结果。") + items.map(entry => {
      const { question, state, steps, limits, cost, elapsed, model, reason } = entry.data, done = steps.filter(step => ["done", "skipped"].includes(step.state)).length;
      const found = page.current("finding").filter(finding => finding.data.investigation === entry.id);
      const source = step => step.query ? "SEC " + (step.query.split("#")[1] ? `最近一份 ${step.query.split("#")[1]}` : step.query.split("/").at(-1).replace(".json", ""))
        : "材料：" + (step.materials ?? []).map(id => page.label("material:" + id)).join("、");
      return `<article class="inv-item"><div class="inv-line"><strong>${esc(question)}</strong>${chip(word("investigation", state), state === "paused")}${button("历史", "inv-history", page.key(entry), "inv-small")}</div>
        <p class="muted">${esc(`完成 ${done} / ${steps.length} 步 · 用时 ${Math.floor(elapsed / 60)} 分钟，最多 ${limits.minutes} 分钟 · 费用 $${cost}，最多 $${limits.cost} · ${model}`)}</p>
        ${reason ? `<p class="inv-alert">${state === "stopped" ? "已停止" : "已暂停"}：${esc(reason)}</p>` : ""}
        <details><summary>步骤</summary><ol class="inv-brief">${steps.map(step => `<li>${esc(step.question)}　<span class="muted">${esc([word("step", step.state), source(step), step.note].filter(Boolean).join(" · "))}</span></li>`).join("")}</ol></details>
        ${Object.entries(words.finding).map(([kind, name]) => {
          const group = found.filter(finding => finding.data.kind === kind);
          return group.length ? `<h3>${name}</h3><ul class="inv-brief">${group.map(finding => {
            const { material, position, text, used } = finding.data, open = !page.sealed(finding);
            return `<li>${open ? esc(text) : `<span class="muted">${page.gone()}</span>`}${open && material ? ` ${button(page.label("material:" + material), "inv-finding", finding.id, "inv-link")}<span class="muted">${esc(page.positionText(position))}</span>` : ""}${used ? ' <span class="muted">已采用</span>' : ""}</li>`;
          }).join("")}</ul>` : "";
        }).join("")}
        ${found.length ? '<p class="muted">以上内容由模型整理，引文和数字已和材料逐字核对，推断没有核实。</p>' : ""}</article>`;
    }).join("");
  }

  /** Lines for the summary of changes, as text. */
  function brief(latest) {
    const live = latest.filter(entry => entry.data), name = entry => page.label(page.key(entry));
    return [["预期与承诺", live.flatMap(entry => entry.type === "preview" ? ["写下预期：" + name(entry)] : entry.type === "promise" ? [`${entry.data.topic}：${entry.data.statement}（${word("promise", entry.data.status)}）`]
      : entry.type === "variance" ? ["说明了" + name(entry)] : [])],
    ["测算与调查", live.flatMap(entry => entry.type === "calculation" ? ["测算：" + name(entry)] : entry.type === "investigation" ? [`调查：${name(entry)}（${word("investigation", entry.data.state)}）`] : [])]];
  }

  // Forms

  /** Saves one record. The id stays the same while the form is open, so a retry never makes a second one. */
  function save(change, conflict) {
    page.perform(async () => {
      await page.send("write", { id: page.project().id, changes: [change] });
      page.done("已保存。");
      await page.refresh();
    }, async problem => {
      if (problem.message !== "revision_conflict" || !conflict) return "";
      await page.refresh();
      const latest = page.versions(change.type, change.id).at(-1);
      return latest ? conflict(latest) : "";
    });
  }

  const line = (name, title, value = "", hint = "", more = "") => `<label>${esc(title)}<input name="${name}" value="${esc(value)}" autocomplete="off" placeholder="${esc(hint)}"${more}></label>`;

  function previewForm() {
    const id = page.newID("p"), metrics = page.current("metric"), choices = [["", "请选择指标"], ...metrics.map(entry => [entry.id, `${page.label(page.key(entry))}（${entry.data.unit}）`])];
    const row = index => `<fieldset data-row="${index}"><legend>指标 ${index + 1}</legend><label>指标${select(`metric-${index}`, choices, "")}</label><div class="inv-inline">
      ${line(`low-${index}`, "指引下限")}${line(`high-${index}`, "指引上限")}${line(`expected-${index}`, "我的预期")}</div>
      ${line(`guidance-${index}`, "公司的说法", "", "例如：毛利率大致持平")}${line(`question-${index}`, "要看的问题", "", "例如：降价影响有多大？")}</fieldset>`;
    let count = 1;
    page.dialog("写下预期", `<p>保存后不能修改，并记下当时项目里的全部数值。写错时可以另存一份，两份都会留下。</p>${line("title", "标题", "", "例如：第三季度财报", ' required maxlength="200"')}
      ${control(["period", "期间", "period*"], {})}<label>预计发布日期<input type="date" name="date"></label><div id="inv-rows">${row(0)}</div>
      <div>${button("再加一个指标", "inv-row")}</div><label>备注<textarea name="note" rows="2"></textarea></label>`, "保存", () => {
      const items = Array.from({ length: count }, (_, index) => Object.fromEntries(["metric", "low", "high", "expected", "guidance", "question"].map(name => [name, input(`${name}-${index}`)]).filter(([, value]) => value)))
        .filter(entry => Object.keys(entry).length);
      if (!items.length || items.some(entry => !entry.metric)) return page.notify("请为每一行选择指标。", true);
      const data = page.collect("preview", { title: input("title"), items }, [["period", "期间", "period*"], ["date", "", "date"], ["note", "", "text"]]);
      save({ type: "preview", id, base: 0, data });
    });
    addRow = () => { if (count < 30) $("inv-rows").insertAdjacentHTML("beforeend", row(count++)); };
  }
  let addRow = () => {};

  const parameters = (method, terminal) => method === "cashflow" ? ["rate"] : method === "multiple" ? ["base", "debt", "shares"]
    : ["rate", ...(terminal === "growth" ? ["growth"] : terminal === "multiple" ? ["base", "multiple"] : []), "debt", "shares"];

  function calculationForm(entry = null) {
    const id = entry?.id ?? page.newID("v"), { result: _, ...old } = entry?.data ?? { name: "", unit: "亿元", inputs: [], currency: page.project().info.data.subjects?.[0]?.currency };
    const enterprise = page.project().info.kind === "enterprise", options = page.current("option"), given = new Map(old.inputs.map(value => [value.key, value]));
    // Scenarios that point at recorded figures can't be written as text, so they stay as they are.
    let base = entry?.rev ?? 0;
    const fixed = old.scenarios?.some(scenario => scenario.changes.some(value => value.observation));
    const start = { method: old.method ?? (enterprise ? "cashflow" : "dcf"), terminal: entry ? old.terminal ?? "" : "growth", years: Math.max(...old.inputs.map(value => Number(flow(value.key) ?? 0)), entry ? 1 : 5) };
    page.dialog(entry ? "修改测算" : "新建测算", `<div class="inv-inline"><label>方法${select("method", Object.entries(words.method), start.method)}</label>${line("name", "名称", old.name, "例如：封装产线", ' required maxlength="120"')}
      ${line("unit", "金额单位", old.unit, "例如：亿元", " required")}${line("currency", "币种", old.currency ?? "", "例如 CNY", ' maxlength="3"')}</div>
      ${enterprise && options.length ? `<label>对应方案${select("option", [["", "不指定"], ...options.map(value => [value.id, value.data.name])], old.option)}</label>` : ""}
      <div class="inv-inline"><label data-method="dcf">终值${select("terminal", [["", "不计终值"], ...Object.entries(words.terminal)], start.terminal)}</label>
        <label data-method="cashflow dcf">预测到第几年<input type="number" name="years" min="0" max="30" value="${start.years}"></label>
        <label data-method="multiple">倍数的口径${select("basis", Object.entries(words.basis), old.basis)}</label></div>
      <p class="muted" data-method="cashflow">投入填负数，收回填正数。确实没有现金流的一年填 0。</p><p class="muted" data-method="dcf">填写每年的自由现金流。确实没有的一年填 0。</p>
      <div id="inv-inputs"></div>
      <p class="muted" data-method="dcf multiple">份数的单位要和金额对应，例如金额用亿元，份数就用亿份。</p>
      <label data-method="multiple">可比公司<textarea name="peers" rows="3" placeholder="甲公司，18.5，2026-12-20 数据">${esc((old.peers ?? []).map(peer => [peer.name, peer.multiple, peer.note].filter(Boolean).join("，")).join("\n"))}</textarea><small>每行一家：名称，倍数，来源和日期</small></label>
      ${fixed ? '<p class="muted">情景引用了项目里的数值，请在 Mac 上修改。这里保存时保持不变。</p>' : `<label>情景<textarea name="scenarios" rows="2" placeholder="审慎：现金流系数=85，折现率=12">${esc((old.scenarios ?? []).map(scenario =>
        `${scenario.name}：${scenario.changes.map(value => `${inputName(value.key, old.method)}=${value.value ?? ""}`).join("，")}`).join("\n"))}</textarea><small>每行一个，只写改动的部分。现金流系数 100 表示不变。</small></label>`}
      <fieldset data-method="cashflow dcf"><legend>敏感性（可不填）</legend><div class="inv-inline"><label>纵向<select name="row"></select></label>${line("rows", "纵向取值", old.sensitivity?.rows.join(", "), "8, 10, 12")}
        <label>横向<select name="column"></select></label>${line("columns", "横向取值", old.sensitivity?.columns.join(", "), "80, 100, 120")}</div></fieldset>
      <label>备注<textarea name="note" rows="2">${esc(old.note)}</textarea><small>假设的依据、汇率和日期</small></label>
      <p class="muted">保存后由服务计算。缺少的数值会列出来，不当作零。</p>`, "保存", () => {
      const method = input("method"), { flows, all } = layout(), data = { name: input("name"), method, unit: input("unit"), inputs: [] };
      for (const name of ["currency", "note", "option"]) if (input(name)) data[name] = input(name);
      if (method === "dcf" && input("terminal")) data.terminal = input("terminal");
      if (method === "multiple") data.basis = input("basis");
      for (const key of all) {
        const value = input("value-" + key), observation = input("figure-" + key), note = given.get(key)?.note;
        if (value || observation || flows.includes(key)) data.inputs.push({ key, ...(observation ? { observation } : value ? { value } : {}), ...(note ? { note } : {}) });
      }
      const scale = given.get("scale");
      if (scale && method !== "multiple") data.inputs.push(scale);
      const lines = name => input(name).split("\n").map(text => text.trim()).filter(Boolean), plain = text => text.replace(/\s/g, "");
      if (method === "multiple") data.peers = lines("peers").map(text => {
        const [name, multiple = "", ...note] = text.split(/[,，]/).map(part => part.trim());
        return { name, multiple, ...(note.join("，") ? { note: note.join("，") } : {}) };
      });
      if (fixed) data.scenarios = old.scenarios;
      else if (lines("scenarios").length) {
        data.scenarios = [];
        const names = new Map([...all, ...(method === "multiple" ? [] : ["scale"])].map(key => [plain(inputName(key, method)), key]));
        for (const text of lines("scenarios")) {
          const at = text.search(/[:：]/), changes = text.slice(at + 1).split(/[,，]/).map(part => part.split(/[=＝]/).map(value => value.trim())).map(([name, value]) => ({ key: names.get(plain(name)), value }));
          if (at < 1 || changes.some(value => !value.key || !value.value)) return page.notify(`情景「${text.slice(0, 30)}」没有写成「名称：项目=数值」，或项目不在上面。`, true);
          data.scenarios.push({ name: text.slice(0, at).trim(), changes });
        }
      }
      const numbers = name => input(name).split(/[\s,，、]+/).filter(Boolean);
      if (method !== "multiple" && (numbers("rows").length || numbers("columns").length)) data.sensitivity = { row: input("row"), rows: numbers("rows"), column: input("column"), columns: numbers("columns") };
      save({ type: "calculation", id, base, data }, latest => {
        base = latest.rev;
        return `${page.person(latest.author)} 在 ${page.moment(latest.at)} ${latest.data ? "保存了另一版" : "删除了它"}。再次保存会以你的内容为准，对方那一版仍留在历史里。`;
      });
    });
    const layout = () => {
      const method = input("method"), years = Math.min(30, Math.max(0, Number(input("years")) || 0)), first = method === "dcf" ? 1 : 0;
      const flows = method === "multiple" ? [] : Array.from({ length: Math.max(first, years) - first + 1 }, (_, index) => `flow-${index + first}`);
      // A multiple of the equity value never takes net debt off.
      const unused = method === "multiple" && input("basis") === "equity" ? "debt" : "";
      return { flows, all: [...flows, ...parameters(method, input("terminal")).filter(key => key !== unused)] };
    };
    const show = () => {
      const method = input("method"), { all } = layout();
      for (const block of $("inv-form").querySelectorAll("[data-method]")) block.hidden = !block.dataset.method.split(" ").includes(method);
      // What was typed stays when a row comes back.
      for (const box of $("inv-inputs").querySelectorAll("[data-input]")) {
        const key = box.dataset.input, value = input("value-" + key), observation = input("figure-" + key), note = given.get(key)?.note;
        given.set(key, { key, ...(observation ? { observation } : value ? { value } : {}), ...(note ? { note } : {}) });
      }
      const figures = page.current("observation").filter(item => item.data.value !== undefined && !page.locked(item));
      $("inv-inputs").innerHTML = all.map(key => {
        const value = given.get(key) ?? {}, percent = ["rate", "growth"].includes(key), name = inputName(key, method) + (percent ? "（%）" : key === "multiple" ? "（倍）" : "");
        const fitting = percent || key === "multiple" ? [] : figures.filter(item => {
          const own = metric(item.data.metric)?.data;
          return item.id === value.observation || key === "shares" || own?.unit === input("unit") && (own?.currency ?? "") === input("currency");
        });
        return `<div class="inv-inline" data-input="${key}">${line("value-" + key, name, value.value ?? "")}${fitting.length ? `<label>或引用数值${select("figure-" + key, [["", "手工填写"], ...fitting.map(item =>
          [item.id, `${page.label("observation:" + item.id)} ${word("observation", item.data.kind)} ${page.figure(item)}`])], value.observation)}</label>` : ""}</div>`;
      }).join("");
      for (const [side, start] of [["row", "rate"], ["column", "scale"]]) {
        const chosen = input(side) || old.sensitivity?.[side] || start;
        field(side).innerHTML = [...all, "scale"].map(key => `<option value="${key}"${key === chosen ? " selected" : ""}>${esc(inputName(key, method))}</option>`).join("");
      }
    };
    $("inv-form").addEventListener("change", event => { if (["method", "terminal", "basis", "years", "unit", "currency"].includes(event.target.name)) show(); });
    show();
  }

  function recalculate(id) {
    const entry = page.record("calculation", id), { result: _, ...data } = entry.data;
    page.perform(async () => {
      await page.send("write", { id: page.project().id, changes: [{ type: "calculation", id, base: entry.rev, data }] });
      await page.refresh();
      page.notify("已重新计算。");
    });
  }

  function startersForm() {
    const named = paired() ? subjects() : [], first = page.project().info.data.subjects?.[0]?.currency ?? "";
    /** The ones that this subject, or the project as a whole, doesn't have yet. */
    const missing = id => starterChanges(id ? subjects().find(item => item.id === id).currency ?? "" : first,
      new Set(page.current("metric").filter(entry => (entry.data.subject ?? "") === id).map(entry => entry.data.name)))
      .map(change => id ? { ...change, data: { ...change.data, subject: id } } : change);
    const choices = () => ready.map((change, index) => `<label class="inv-flag"><input type="checkbox" data-starter="${index}" checked><span>${esc(`${change.data.name}（${change.data.unit}，${word("span", change.data.span)}）`)}</span></label>`).join("") || nothing("常用指标都已经在项目里。");
    const start = named.find(item => missing(item.id).length)?.id ?? "";
    let ready = missing(start);
    if (!ready.length) return page.notify("常用指标都已经在项目里。");
    page.dialog("加入常用指标", `<p>只建立指标，不填数值。单位和口径之后可以修改。</p>${named.length ? `<label>对象${select("starterSubject", [["", "不指定"], ...named.map(item => [item.id, item.name])], start)}</label>` : ""}<div id="inv-picks">${choices()}</div>`, "加入", () => {
      const changes = ready.filter((_, index) => $("inv-form").querySelector(`[data-starter="${index}"]`).checked);
      if (!changes.length) return page.done();
      page.perform(async () => { await page.send("write", { id: page.project().id, changes }); page.done(`已加入 ${changes.length} 个指标。`); await page.refresh(); });
    });
    field("starterSubject")?.addEventListener("change", event => {
      ready = missing(event.target.value);
      $("inv-picks").innerHTML = choices();
    });
  }

  // What could go right and wrong

  /** The subjects that a record can name. Older ones get their number when they are next saved in the dialog below. */
  const subjects = () => (page.project().info.data.subjects ?? []).filter(item => item.id);
  const subjectName = id => subjects().find(item => item.id === id)?.name ?? "已移除的对象";

  /** One outlook as lines of plain text. A memo passes in the versions of the records it was submitted with. */
  function outlookLines({ data }, find = (type, id) => page.record(type, id), named = []) {
    const name = (type, id) => { const found = find(type, id); return found ? found.data.name ?? `「${found.data.statement}」（${word("status", found.data.status)}）` : "已删除的记录"; };
    return [data.title + (data.subject ? `（${named.find(([id]) => id === data.subject)?.[1] ?? subjectName(data.subject)}）` : ""), data.strength && "最突出的强项：" + data.strength, "做成了会怎样：" + data.upside,
      data.premises?.length && "要同时成立：" + data.premises.map(id => name("thesis", id)).join("、"), "最坏会怎样：" + data.downside,
      data.calculation && "依据的测算：" + name("calculation", data.calculation), data.option && "对应方案：" + name("option", data.option), data.note && "备注：" + data.note].filter(Boolean);
  }

  function renderOutlooks() {
    if (!paired()) return "";
    return heading("成败设想", add("outlook", "新增设想")) + (page.current("outlook").map(item => {
      const [title, ...lines] = outlookLines(item);
      return `<article class="inv-item"><div class="inv-line"><strong>${esc(title)}</strong>${menu(item)}</div>${lines.map(line => `<p class="inv-prose">${esc(line)}</p>`).join("")}</article>`;
    }).join("") || nothing("还没有写。把做成了能有多大和最坏会怎样写在一起，免得只看到其中一面。"));
  }

  /** How many talks there were with each kind of person. Several passages from one talk count once. */
  function renderInformants() {
    const talks = page.current("evidence").filter(item => page.readable(item.data.material)), kinds = Object.keys(words.informant);
    const interview = item => page.material(item.data.material)?.category === "interview";
    if (!paired() || !talks.some(item => item.data.informant || interview(item))) return "";
    const count = found => new Set(found.map(({ data }) => JSON.stringify([data.material, data.subject ?? ""]))).size;
    const unknown = count(talks.filter(item => !item.data.informant && interview(item)));
    return `<p class="muted">${esc("访谈来源　" + [...kinds.map(kind => `${words.informant[kind]} ${count(talks.filter(item => item.data.informant === kind))}`), ...(unknown ? [`未注明 ${unknown}`] : [])].join(" · "))}</p>`;
  }

  // Money in stages. It is recorded here and never moved.

  const funded = () => page.capabilities()?.investment?.funding === true;
  const stages = ["planned", "reserved", "committed", "paid"];
  /** Conditions that nobody has confirmed yet, or that lost their evidence. */
  const unmet = data => (data.conditions ?? []).filter(id => page.project().conditions[id]?.fulfilled !== true);
  const ready = item => item?.data.conditions?.length > 0 && !unmet(item.data).length;
  const cash = (value, currency) => `${short(value, 4)} ${currency}`;

  /** One stage as a line of plain text. A memo passes in the versions of the records it was submitted with. */
  function trancheLine({ data }, find = (type, id) => page.record(type, id)) {
    return [data.name, cash(data.amount, data.currency), word("tranche", data.status), paid(data) ? "投出于 " + data.paidOn : data.due && "预计 " + data.due,
      data.conditions?.length && "条件：" + data.conditions.map(id => find("condition", id)?.data.text ?? "已删除的条件").join("、"), data.override && "条件没有满足仍投出的理由：" + data.override].filter(Boolean).join("　");
  }

  /** Sums decimal texts exactly. */
  function plus(a, b) {
    const places = Math.max(...[a, b].map(text => text.split(".")[1]?.length ?? 0));
    const units = text => { const [whole, rest = ""] = text.split("."); return BigInt(whole + rest.padEnd(places, "0")); };
    const sum = String(units(a) + units(b)).padStart(places + 1, "0");
    return places ? `${sum.slice(0, -places)}.${sum.slice(-places)}`.replace(/\.?0+$/, "") : sum;
  }

  const moneyTable = rows => `<div class="inv-scroll"><table><thead><tr><th>币种</th>${stages.map(name => `<th>${word("tranche", name)}</th>`).join("")}</tr></thead><tbody>
    ${rows.map(row => `<tr><th scope="row">${esc(row.currency)}</th>${stages.map(name => `<td class="inv-number">${esc(short(row[name], 4))}</td>`).join("")}</tr>`).join("")}</tbody></table></div>`;

  function renderTranches() {
    if (!funded() || page.project().info.kind !== "enterprise") return "";
    const items = page.current("tranche").sort((a, b) => (a.data.paidOn ?? a.data.due ?? "9999").localeCompare(b.data.paidOn ?? b.data.due ?? "9999") || a.seq - b.seq);
    const totals = page.past() ? [] : page.project().funding ?? [];
    return heading("投入计划", add("tranche", "新增一期")) + (items.length ? `${totals.length ? moneyTable(totals) : ""}${items.map(item => {
      const { data } = item, waiting = page.past() ? [] : unmet(data), open = !["paid", "cancelled"].includes(data.status);
      return `<article class="inv-item"><div class="inv-line"><strong>${esc(data.name)}</strong><span class="inv-number">${esc(cash(data.amount, data.currency))}</span>${chip(word("tranche", data.status))}
        ${open && data.conditions?.length && !page.past() ? chip(waiting.length ? `还有 ${waiting.length} 项条件没有满足` : "条件已满足") : ""}${menu(item)}</div>
        <p class="muted">${esc([paid(data) ? "投出于 " + data.paidOn : data.due && "预计 " + data.due, data.correction && "更正：" + data.correction].filter(Boolean).join(" · "))}</p>
        ${(data.conditions ?? []).map(id => `<p class="muted">条件：${esc(page.label("condition:" + id))}${page.past() ? "" : waiting.includes(id) ? "（未确认满足）" : "（已满足）"}</p>`).join("")}
        ${data.override ? `<p class="inv-prose">${esc("条件没有满足仍投出的理由：" + data.override)}</p>` : ""}${data.note ? `<p class="inv-prose">${esc(data.note)}</p>` : ""}</article>`;
    }).join("")}<p class="muted">项目的全部参与人都能看到金额。这里只做记录，条件满足时会提醒，不会付款。不同币种不相加。</p>`
      : nothing("还没有分期。把投入分成几期，写明金额和每期要先满足的条件。"));
  }

  function showFunding() {
    page.perform(async () => {
      const items = [], totals = new Map();
      let after = "";
      do {
        const next = await page.post("investment_funding", { after });
        items.push(...next.items);
        after = next.next;
      } while (after);
      for (const row of items.flatMap(item => item.funding)) {
        const sum = totals.get(row.currency) ?? { currency: row.currency, ...Object.fromEntries(stages.map(name => [name, "0"])) };
        for (const name of stages) sum[name] = plus(sum[name], row[name]);
        totals.set(row.currency, sum);
      }
      page.modal("投入汇总", `<p class="muted">只包含你参与的方案建议项目，别人看到的合计可能不同。不同币种不相加，也不折算。已归档的项目只计已承诺和已投出。</p>
        ${items.length ? `<h3>合计</h3>${moneyTable([...totals.values()].sort((a, b) => a.currency < b.currency ? -1 : 1))}${items.map(item => `<article class="inv-item"><div class="inv-line"><strong>${esc(item.name)}</strong>
          ${item.state === "archived" ? chip("已归档") : ""}<div class="actions">${button("打开项目", "inv-open", item.id)}</div></div>${moneyTable(item.funding)}</article>`).join("")}`
          : nothing("还没有项目写了投入计划。在方案建议项目的「判断与证据」里新增。")}`);
    });
  }

  // Subjects side by side

  const plain = name => name.normalize("NFKC").trim().toLowerCase();
  const traits = { period: "期间", end: "截止日", scope: "口径", span: "期间口径", unit: "单位", currency: "币种" };

  /** Confirmed results of a metric on the basis it says it has, latest first. */
  function confirmed(metric) {
    const found = page.current("observation").filter(({ data }) => data.metric === metric.id && data.kind === "actual" && data.confirmed
      && (data.scope ?? metric.data.scope) === metric.data.scope && (data.span ?? metric.data.span) === metric.data.span);
    return found.sort((a, b) => b.data.period.end.localeCompare(a.data.period.end) || b.seq - a.seq);
  }

  /** Metrics of the same name in one row, in the latest period for which every subject has a figure, or else each in its own latest.
   *  Tells what differs between their figures and never ranks them. */
  function comparison(people = subjects()) {
    const rows = new Map();
    for (const metric of page.current("metric").filter(item => people.some(({ id }) => id === item.data.subject))) {
      const name = plain(metric.data.name), row = rows.get(name) ?? { name: metric.data.name, cells: [] };
      row.cells.push({ metric, found: confirmed(metric), traits: { scope: word("scope", metric.data.scope), span: word("span", metric.data.span),
        unit: metric.data.unit, currency: metric.data.currency ?? "" } });
      rows.set(name, row);
    }
    const named = ({ data }) => page.periodName(data.period);
    return [...rows.values()].map(row => {
      const filled = row.cells.filter(cell => cell.found.length), owners = new Map(), told = item => item.data.value !== undefined && !page.locked(item);
      for (const cell of filled) owners.set(cell.metric.data.subject, [...owners.get(cell.metric.data.subject) ?? [], ...cell.found.filter(told)]);
      const all = [...owners.values()].filter(items => items.length);
      const shared = all.flat().sort((a, b) => b.data.period.end.localeCompare(a.data.period.end)).find(item => all.every(items => items.some(other => named(other) === named(item))));
      for (const cell of filled) {
        cell.observation = (shared && cell.found.find(item => told(item) && named(item) === named(shared))) ?? cell.found.find(told) ?? cell.found[0];
        Object.assign(cell.traits, { period: named(cell.observation), end: cell.observation.data.period.end });
        const [last] = cell.found;
        if (last !== cell.observation) cell.newer = named(last) + (last.data.missing && !page.locked(last) ? word("missing", last.data.missing) : "");
      }
      const known = row.cells.filter(cell => cell.observation);
      const differ = Object.keys(traits).filter(name => new Set(known.map(cell => cell.traits[name])).size > 1);
      return { ...row, differ: differ.includes("period") ? differ.filter(name => name !== "end") : differ,
        twins: known.some((cell, index) => known.slice(index + 1).some(other => other.metric.data.subject === cell.metric.data.subject && Object.keys(traits).every(name => other.traits[name] === cell.traits[name])
          && other.observation.data.value !== cell.observation.data.value)) };
    });
  }

  function renderComparison() {
    if (!paired()) return "";
    const people = subjects(), all = page.project().info.data.subjects ?? [], lead = page.editable() && page.project().info.access === "lead";
    const loose = page.current("metric").filter(item => !item.data.subject).length;
    const head = heading("对象对照", (lead ? button("管理对象", "inv-subjects") : "") + (page.editable() && people.length && loose ? button("指定指标的对象", "inv-subject-assign") : ""));
    if (people.length < 2) return head + nothing(all.length < 2 ? "有两个以上的研究对象时，可以在这里并排比较。" + (lead ? "" : "对象由负责人添加。") : lead ? "请打开「管理对象」保存一次，就可以开始对照。" : "请负责人打开「管理对象」保存一次，就可以开始对照。");
    const outlooks = page.current("outlook"), own = id => outlooks.filter(item => item.data.subject === id).sort((a, b) => b.seq - a.seq);
    const words = (title, name) => outlooks.some(item => item.data[name] && people.some(({ id }) => id === item.data.subject)) ? `<tr><th scope="row">${title}</th>${people.map(({ id }) => {
      const found = own(id), chosen = found.find(item => item.data[name]), more = found.length > 1 ? `<br><small>取自最近写了这一项的一份「${esc(chosen?.data.title)}」，共 ${found.length} 份</small>` : "";
      return `<td class="inv-note">${chosen ? esc(chosen.data[name]) + more : '<span class="muted">没有写</span>'}</td>`;
    }).join("")}</tr>` : "";
    const cell = ({ observation, newer, traits: own }, differ) => {
      if (!observation) return '<span class="muted">没有已确认的数值</span>';
      const value = page.locked(observation) ? `<span class="muted">${page.withheld}</span>` : esc(page.figure(observation));
      return `${value}<br><small>${esc([own.period, ...["end", "scope", "span", "currency"].filter(name => differ.includes(name)).map(name => name === "end" ? "截至 " + own.end : own[name] || "未写币种"), newer && "更新的一期：" + newer].filter(Boolean).join(" · "))}</small>`;
    };
    const rows = comparison(people);
    return `${head}<div class="inv-scroll"><table><thead><tr><th>对比项</th>${people.map(item => `<th>${esc(item.name)}</th>`).join("")}</tr></thead><tbody>
      ${people.some(item => item.standing) ? `<tr><th scope="row">进展</th>${people.map(item => `<td>${esc(word("standing", item.standing) || "—")}</td>`).join("")}</tr>` : ""}
      ${words("最突出的强项", "strength")}${words("做成了会怎样", "upside")}${words("最坏会怎样", "downside")}
      ${rows.map(row => `<tr><th scope="row">${esc(row.name)}${row.differ.length ? `<br><small class="inv-alert">${esc(row.differ.map(name => traits[name]).join("、"))}不同，不能直接比较</small>` : ""}${row.twins ? '<br><small class="inv-alert">同一对象有两个同名同口径的指标，数值不同，请核对</small>' : ""}</th>${people.map(({ id }) =>
        `<td class="inv-number">${row.cells.filter(item => item.metric.data.subject === id).map(item => cell(item, row.differ)).join("<br>") || '<span class="muted">—</span>'}</td>`).join("")}</tr>`).join("")}</tbody></table></div>
      ${nothing(rows.length ? "只列已确认的实际数值，优先取各方都有的最近一期，不排名。名称相同的指标排在一行。" : "还没有属于这些对象的指标。新增指标时选择对象，或把已有的指标指定给对象。")}`;
  }

  const limit = 20;
  /** Edits all subjects. Each keeps its number, so a new name takes its metrics along. */
  function subjectsForm() {
    const info = page.project().info, kept = new Map();
    const row = item => {
      const id = item.id ?? page.newID("s"), cell = (name, title, size) => `<label>${title}<input name="${name}" value="${esc(item[name])}" maxlength="${size}" autocomplete="off"></label>`;
      kept.set(id, item);
      return `<fieldset data-subject="${esc(id)}"><legend>对象</legend><div class="inv-inline">${cell("name", "名称", 120)}<label>进展${select("standing", [["", "不填"], ...Object.entries(words.standing)], item.standing)}</label>
        ${cell("market", "市场", 40)}${cell("code", "代码", 40)}${cell("currency", "币种", 3)}</div></fieldset>`;
    };
    page.dialog("管理对象", `<p>改名不影响已有的指标和设想。要移除一个对象，请清空它的名称。</p><div id="inv-subject-rows">${[...info.data.subjects ?? [], {}].map(row).join("")}</div>
      <div class="actions">${button("再加一个", "inv-subject-row")}</div>`, "保存", () => {
      const next = [...$("inv-form").querySelectorAll("[data-subject]")].map(block => {
        const id = block.dataset.subject, before = kept.get(id), item = { ...before, id };
        for (const name of ["name", "standing", "market", "code", "currency"]) {
          const value = block.querySelector(`[name="${name}"]`).value.trim();
          if (value) item[name] = value; else delete item[name];
        }
        if (!page.sameCompany(before, item)) delete item.cik;
        return item;
      });
      const nameless = next.find(item => !item.name && !kept.get(item.id).name && ["standing", "market", "code", "currency"].some(name => item[name]));
      if (nameless) return page.notify("有一个对象没有名称。", true);
      const found = next.filter(item => item.name), { subjects: _, ...rest } = info.data;
      if (found.length > limit) return page.notify(`一个项目最多 ${limit} 个对象。`, true);
      if (new Set(found.map(item => plain(item.name))).size < found.length) return page.notify("有两个对象的名称相同。", true);
      page.perform(async () => {
        await page.send("project_save", { id: page.project().id, rev: info.seq, data: found.length ? { ...rest, subjects: found } : rest });
        page.done("已保存。");
        await page.refresh();
      });
    });
    page.subjectRow = () => {
      if ($("inv-form").querySelectorAll("[data-subject]").length >= limit) return page.notify(`一个项目最多 ${limit} 个对象。`, true);
      $("inv-subject-rows").insertAdjacentHTML("beforeend", row({}));
      $("inv-subject-rows").lastElementChild.querySelector("input").focus();
    };
  }

  function assignForm() {
    // One write takes 20 changes.
    const all = page.current("metric").filter(item => !item.data.subject), loose = all.slice(0, 20), choices = [["", "不指定"], ...subjects().map(item => [item.id, item.name])];
    page.dialog("指定指标的对象", (all.length > loose.length ? `<p>先列出 ${loose.length} 个，保存后可以继续指定其余 ${all.length - loose.length} 个。</p>` : "") + loose.map((item, index) => `<label>${esc(`${item.data.name}（${item.data.unit}）`)}${select("assign" + index, choices, "")}</label>`).join(""), "保存", () => {
      const changes = loose.flatMap((item, index) => input("assign" + index) ? [{ type: "metric", id: item.id, base: item.rev, data: { ...item.data, subject: input("assign" + index) } }] : []);
      if (!changes.length) return page.done();
      page.perform(async () => { await page.send("write", { id: page.project().id, changes }); page.done(`已指定 ${changes.length} 个指标。`); await page.refresh(); });
    });
  }

  /** Makes one project for each company of a pasted list, after showing what will be made. */
  function listForm() {
    const made = new Map(), requests = new Map(), forced = new Set(), key = item => [item.name, item.code, item.market, item.currency].join("|");
    const same = item => (page.list() ?? []).find(known => known.state === "active" && (known.data.subjects ?? []).some(subject => item.code && subject.code
      ? subject.code.toUpperCase() === item.code.toUpperCase() && (!subject.market || !item.market || region(subject.market) === region(item.market)) : subject.name === item.name));
    const open = () => companies(field("companies").value).found.filter(item => !made.has(key(item)) && (!same(item) || forced.has(key(item))));
    page.dialog("批量新建研究项目", `<label>公司名单<textarea name="companies" rows="6" placeholder="示例科技"></textarea><small>每行一家：名称，代码，市场，币种。后三项可以不填，也可以从表格里复制后粘贴。</small></label>
      <label class="inv-flag"><input type="checkbox" name="metrics" checked><span>加入常用指标（${starters.length} 个，不含数值）</span></label>
      <label class="inv-flag"><input type="checkbox" name="questions" checked><span>加入公司研究的核心问题</span></label><div id="inv-preview" role="status"></div>`, "建立", () => {
      const items = open(), metrics = field("metrics").checked, questions = field("questions").checked;
      if (!items.length) return page.notify("没有要建立的项目。", true);
      let count = 0;
      page.perform(async () => {
        const incomplete = [];
        for (const item of items) {
          page.notify(`正在建立 ${count + 1} / ${items.length}：${item.name}`);
          // Trying again after a lost answer must not make the project twice.
          if (!requests.has(key(item))) requests.set(key(item), page.newID("r"));
          const timezone = Intl.DateTimeFormat().resolvedOptions().timeZone || "Asia/Shanghai";
          const created = await page.post("investment_create", { kind: "security", data: { name: item.name, topic: "公司研究", timezone, subjects: [item] }, request: requests.get(key(item)) });
          made.set(key(item), created.id);
          count++;
          try {
            if (metrics) await page.post("investment_write", { id: created.id, changes: starterChanges(item.currency), request: page.newID("r") });
            if (questions) await page.post("investment_write", { id: created.id, changes: page.coreQuestions("公司研究"), request: page.newID("r") });
          } catch (problem) {
            // Only a refusal or a lost answer leaves the project incomplete. Anything else is an error of ours.
            if (problem.status === 401 || !(problem.status || page.offline(problem))) throw problem;
            incomplete.push(item.name);
          }
        }
        page.done();
        await page.loadList();
        page.notify(`已建立 ${items.length} 个项目。${incomplete.length ? `这些项目的指标或问题没有加全，可以在项目里补上：${incomplete.join("、")}。` : ""}`, incomplete.length > 0);
      }, async () => { show(); return count ? `已建立 ${count} 个，可以再试一次，已建立的不会重复。` : ""; });
    });
    const show = () => {
      const { found, problems } = companies(field("companies").value);
      $("inv-preview").innerHTML = problems.map(text => `<p class="inv-alert">${esc(text)}</p>`).join("") + (found.length ? `<p>将建立 ${open().length} 个项目</p><ul class="inv-brief">${found.map((item, index) => {
        const known = same(item);
        return `<li>${esc([item.name, item.code, item.market, item.currency].filter(Boolean).join(" · "))} ${made.has(key(item)) ? '<span class="muted">已建立</span>' : known ? `<span class="inv-alert">已有项目「${esc(known.data.name)}」</span>
          <label class="inv-flag"><input type="checkbox" data-force="${index}"${forced.has(key(item)) ? " checked" : ""}><span>仍然新建</span></label>` : ""}</li>`;
      }).join("")}</ul>` : "");
    };
    $("inv-form").addEventListener("input", event => { if (event.target.name === "companies") show(); });
    $("inv-form").addEventListener("change", event => {
      const index = event.target.dataset?.force;
      if (index === undefined) return;
      const name = key(companies(field("companies").value).found[Number(index)]);
      if (event.target.checked) forced.add(name); else forced.delete(name);
      show();
    });
  }

  const actions = {
    "inv-preview": previewForm, "inv-row": () => addRow(), "inv-calculation": () => calculationForm(), "inv-recalculate": recalculate, "inv-starters": startersForm, "inv-subjects": subjectsForm, "inv-subject-row": () => page.subjectRow(), "inv-subject-assign": assignForm, "inv-batch": listForm, "inv-funding": showFunding,
    "inv-variance": value => {
      const row = page.project().analysis.plan[Number(value)];
      page.edit("variance", null, { metric: row.metric, period: row.period });
    },
    "inv-finding": value => {
      const finding = page.record("finding", value);
      page.showMaterial(finding.data.material, { evidence: finding });
    }
  };
  /** One valuation as plain text, with every scenario. */
  function figures({ id, rev, data }) {
    const head = `${data.name}（${word("method", data.method)}，${data.unit}）`;
    if (!data.result || page.project().analysis?.sealed.some(entry => entry[0] === id && entry[1] === rev)) return `${head}：${page.gone()}`;
    return [head, ...data.result.cases.map(entry => [entry.name, [...Object.keys(results).filter(key => entry.values[key] !== undefined).map(key => `${results[key]} ${result(key, entry.values[key], data.unit)}`),
      ...entry.problems.map(text => problem(text, data.method))].join("；")].filter(Boolean).join("："))].join("\n");
  }

  return { actions, brief, figures, companies, describe, feedText, renderInvestigations, renderMetrics, calculationForm, short, starters, defined, definitions, paired, subjects, subjectName, outlookLines, renderOutlooks, funded, ready, trancheLine, renderTranches, renderInformants, renderComparison };
};
