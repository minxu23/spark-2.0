// Research projects. Loaded before subscription.js, which passes in the shared page helpers, and after investment-analysis.js and investment-reviews.js.
globalThis.createInvestment = host => {
  "use strict";
  const { $, esc, button, option, modal, notify, post, disconnect, rerender } = host;
  const tabs = { overview: "概览", judgement: "判断", metrics: "指标", review: "评审", calendar: "日历", reports: "报告" };
  const types = {
    thesis: "判断", condition: "条件", metric: "指标", observation: "数值", evidence: "证据", link: "关联", option: "方案",
    task: "待办", event: "事件", decision: "决策", signal: "提醒", suggestion: "模型建议", report: "报告"
  };
  // Keyed by field, then by stored value. The Mac client uses the same words.
  // What a material is. The service stores the names on the left.
  const categories = { disclosure: "公告与财报", research: "研究报告", news: "新闻与文章", interview: "访谈与会议纪要", policy: "政策与标准",
    technical: "技术与产品资料", data: "数据与表格", other: "其他" };
  const words = {
    status: { pending: "待验证", partial: "部分支持", supported: "获得支持", challenged: "受到挑战", refuted: "已证伪", retired: "不再适用" },
    eventStatus: { expected: "预计", confirmed: "已确认", postponed: "已推迟", cancelled: "已取消", occurred: "已发生" },
    project: { security: "个人研究", competition: "竞争与行业分析", enterprise: "方案建议" },
    condition: { metric: "指标条件", count: "计数条件", manual: "人工条件" },
    observation: { actual: "实际", forecast: "预测", scenario: "情景" },
    decision: { diary: "研究日记", resolution: "决议", correction: "更正", outcome: "后来的结果" },
    purpose: { refute: "推翻判断", review: "提醒复核", prerequisite: "前提条件" },
    scope: { consolidated: "合并", parent: "母公司", segment: "分部", entity: "单体" },
    span: { single: "单期", cumulative: "累计", instant: "时点" },
    missing: { undisclosed: "未披露", incomparable: "不可比", absent: "缺失" },
    nature: { disclosed: "公司披露", party: "当事方说法", third: "第三方", computed: "计算得出", inferred: "推断" },
    verdict: { valid: "有效", insufficient: "不足" },
    relation: { supports: "支持", opposes: "反驳", context: "背景" },
    state: { open: "未关闭", closed: "已关闭" },
    proposed: { pending: "待处理", accepted: "已接受", modified: "修改后接受", dismissed: "已驳回" },
    action: { follow: "关注", buy: "投入", add: "追加投入", reduce: "减少投入", sell: "退出", hold: "维持不变",
      track: "继续跟踪", adjust: "调整判断", respond: "建议应对" },
    conclusion: { approved: "通过", conditional: "附条件通过", diligence: "补充调查", deferred: "暂缓", rejected: "否决" },
    op: { lt: "低于", le: "不高于", gt: "高于", ge: "不低于" },
    period: { quarter: "季度", year: "年度", half: "半年", month: "月度" },
    count: { quarter: "个季度", year: "年", half: "个半年", month: "个月" },
    cycle: { weekly: "每周", monthly: "每月", quarterly: "每季度", semiannual: "每半年", yearly: "每年" },
    standing: { current: "待处理", superseded: "已有更新的提醒", withdrawn: "已不再成立", resolved: "已处理" },
    result: { triggered: "已触发", unverified: "待核实", ready: "数量已够，等待确认", untriggered: "未触发",
      counting: "数量还不够", empty: "还没有数值", manual: "由责任人判断" },
    cell: { meets: "符合条件", fails: "不符合条件", unrecorded: "未录入", undisclosed: "未披露", incomparable: "不可比",
      absent: "缺失", withdrawn: "材料已撤回，或你无权查看", restricted: "写条件的人无权查看", basis: "口径不同" },
    model: { none: "不允许", local: "仅本机模型", external: "允许外部模型" },
    access: { lead: "负责人", edit: "可编辑", read: "只读" },
    duty: { sponsor: "发起人", researcher: "研究员", reviewer: "评审人", recorder: "决议记录人" },
    gap: { check_failed: "最近一次检查失败", invalid_feed: "来源格式无法读取", overdue: "超过两个周期没有成功检查", removed: "来源已取消订阅" }
  };
  const word = (group, value) => words[group]?.[value] ?? value ?? "";
  const reasons = {
    invalid_request: "有内容没有填写完整或格式不正确，请检查后再保存。",
    missing_reference: "引用的记录或材料已不在这个项目里，请重新选择。",
    revision_conflict: "这条记录刚被改过。",
    reason_required: "请写明这次修改的理由。",
    correction_required: "已确认的数值不能直接改写，请写明更正原因。",
    duplicate_observation: "这一期已有相同口径的数值，请更正原来的那条。",
    duplicate_link: "这条证据已经和它关联。",
    metric_in_use: "这个指标已有数值，不能再改单位和口径。请另建一个指标。",
    blocking_open: "还有阻断项没有关闭，不能标为已满足或通过。",
    duplicate_variance: "这一期已经说明过偏差，请修改原来的那条。",
    unit_mismatch: "引用的数值和测算的单位或币种不同。",
    evidence_insufficient: "有效证据的数量还不够，不能标为已满足。",
    still_referenced: "还有其他记录引用它，不能删除。",
    baseline_required: "企业项目要保留一条「维持现状或暂缓」的方案。",
    not_responsible: "只有负责人或这一项的责任人能做这个修改。",
    not_recorder: "只有指定的决议记录人能录入或更正决议。",
    project_limit: "已达到项目的容量上限，这次没有保存。已有内容不受影响。",
    storage_limit: "你的存储空间已满，这次没有保存。请联系管理员提高上限。",
    storage_full: "服务器的存储空间不足，这次没有保存。请联系管理员。",
    project_readonly: "项目的负责人已离开团队，指定新的负责人之前只能查看。",
    read_only: "你在这个项目里没有这项权限。",
    not_owner: "只有放入这份资料的人能做这个修改。",
    archived: "项目已归档。恢复后才能修改。",
    material_withdrawn: "材料已撤回。",
    export_too_large: "导出内容超过 8 MB，无法打包。",
    not_found: "项目或资料已不可用，或者你已不在这个项目里。",
    source_not_found: "没有找到这个订阅来源。"
  };
  const fieldNames = {
    statement: "判断", status: "状态", owner: "责任人", nextReview: "下次复核日", due: "期限", conditions: "条件", reason: "理由",
    text: "正文或条件", rule: "条件公式", name: "名称", unit: "单位", value: "数值", correction: "更正原因", title: "标题", date: "日期",
    question: "问题", closing: "关闭说明", tasks: "后续待办", position: "引用位置", member: "参与人", members: "参与人", timezone: "时区",
    period: "期间", metricReason: "确认的依据", metReason: "确认的依据", keywords: "关键词", scenario: "情景名称",
    kind: "类型", state: "状态", signal: "对应提醒", about: "针对的决策", target: "关联对象", evidence: "证据", material: "材料", materials: "引用的材料",
    metric: "指标", relation: "关系", proposal: "建议", model: "模型", cost: "费用", path: "文件", document: "文稿", asOf: "资料截至"
  };

  // [field, label, control, hint, condition]. The condition decides whether the field applies.
  const forms = {
    thesis: [["statement", "判断", "text", "写成以后可以证实或推翻的一句话"], ["status", "状态", "status"], ["owner", "责任人", "member"],
      ["conditions", "推翻或复核条件", "condition[]"], ["nextReview", "下次复核日", "date"], ["due", "验证期限", "date"],
      ["reason", "这次修改的理由", "text", "", (_, old) => old]],
    condition: [["text", "条件", "text", "例如：单季毛利率连续两季低于 40%"], ["kind", "类型", "condition"], ["rule", "", "rule"],
      ["purpose", "用途", "purpose"], ["owner", "责任人", "member"], ["blocking", "未满足时阻断决议", "flag"],
      ["met", "已确认满足", "flag", "", (_, old) => old], ["metReason", "确认的依据", "text", "", draft => draft.met]],
    metric: [["name", "名称", "line", "例如：毛利率"], ["unit", "单位", "line", "例如：%、亿元、万片"], ["currency", "币种", "line", "金额类指标填写，例如 CNY"],
      ["scope", "口径", "scope"], ["span", "期间口径", "span", "累计数和单季数分成两个指标"], ["note", "备注", "text"]],
    observation: [["metric", "指标", "metric*"], ["period", "期间", "period*"], ["kind", "类别", "observation"],
      ["scenario", "情景名称", "line", "", draft => draft.kind === "scenario"], ["value", "数值", "line", "只填数字，单位在指标里。没有数值时留空，并选择原因"],
      ["missing", "没有数值的原因", "missing?"], ["scope", "口径不同时填写", "scope?"], ["span", "期间口径不同时填写", "span?"],
      ["confirmed", "已核对原文，确认无误", "flag", "只有已确认的实际数值参与条件计算"],
      ["correction", "更正原因", "text", "改动已确认的数值时必须填写", (_, old) => old], ["note", "备注", "text"]],
    evidence: [["nature", "性质", "nature"], ["subject", "对象", "line", "例如：客户甲。计数条件按对象去重"], ["verdict", "核实结果", "verdict?"],
      ["published", "发布日期", "date"], ["origin", "归为同一来源", "line", "几条证据填相同的名称，就只算一个独立来源"], ["note", "备注", "text"]],
    option: [["name", "方案", "line"], ["baseline", "这是「维持现状或暂缓」方案", "flag"], ["investment", "投入", "text"], ["funding", "资金来源", "text"],
      ["timing", "时间", "text"], ["benefits", "预期效益", "text"], ["risks", "风险", "text"], ["exit", "退出方式", "text"]],
    task: [["question", "待核实的问题", "text"], ["evidence", "需要什么证据", "text"], ["owner", "负责人", "member"], ["due", "期限", "date"],
      ["blocking", "未关闭时阻断决议", "flag"], ["state", "状态", "state", "", (_, old) => old],
      ["closing", "关闭说明", "text", "", draft => draft.state === "closed"]],
    event: [["title", "事件", "line", "例如：第三季度财报"], ["date", "日期", "date"], ["status", "状态", "eventStatus"], ["note", "备注", "text"]],
    decision: [["action", "动作", "action", "", draft => draft.kind === "diary"], ["conclusion", "结论", "conclusion", "", draft => draft.kind === "resolution"],
      ["proposer", "提出人", "member?", "", draft => draft.kind === "resolution" && reviews.renewing()],
      ["owner", "担责人", "member?", "对这项决议的结果负责。录入的人不一定是担责人", draft => draft.kind === "resolution" && reviews.renewing()],
      ["reason", "理由", "text"], ["dissent", "不同意见", "text", "", draft => draft.kind === "resolution"],
      ["conditions", "附带条件", "condition[]", "", draft => ["diary", "resolution"].includes(draft.kind)],
      ["tasks", "后续待办", "task[]", "", draft => draft.kind === "resolution"], ["date", "决定日期", "date"],
      ["nextReview", "下次复核日", "date", "到这一天会提醒回看", draft => ["diary", "resolution"].includes(draft.kind) || draft.kind === "outcome" && reviews.renewing()],
      ["external", "外部审批编号", "line", "", draft => draft.kind === "resolution"]]
  };
  // The diary of a competition project says what to do next. The other actions are trades.
  const responses = ["track", "adjust", "respond"];
  const actions = () => Object.keys(words.action).filter(name => responses.includes(name) === (project.info.kind === "competition"));
  // Due diligence ends in a resolution, the other listed topics in a diary. As on the Mac.
  const usual = { "尽职调查": "enterprise", "竞争分析": "competition", "产业研究": "competition" };
  const forced = { task: { blocking: false }, observation: { confirmed: false } };

  let list = null, project = null, tab = "overview", past = null, error = "", loading = false, sending = false, stored = false, category = null;
  let agenda = [], orphans = [], candidates = null;
  let ticket = 0, form = null, lastRequest = null, tick = 0;

  const available = () => host.capabilities()?.investment?.version === 1 && host.capabilities().investment.projects === true;
  const canInvite = () => host.capabilities()?.investment?.participants === true;
  const me = () => host.capabilities()?.member;
  const newID = prefix => prefix + "-" + [...crypto.getRandomValues(new Uint8Array(10))].map(byte => byte.toString(16).padStart(2, "0")).join("");
  const key = record => `${record.type}:${record.id}`;
  const day = (time, zone) => new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date(time * 1000));
  const zone = () => project.info.data.timezone;
  const moment = time => new Intl.DateTimeFormat("zh-CN", { timeZone: zone(), dateStyle: "medium", timeStyle: "short" }).format(new Date(time * 1000));
  const visible = text => String(text ?? "").trim() !== "";

  // Requests

  function explain(problem) {
    if (host.offline(problem)) return "连接中断或请求超时。内容还在，恢复连接后再保存一次即可。";
    const text = reasons[problem.message] ?? host.errorText(problem);
    const names = (problem.records ?? []).map(name => label(name)).filter(Boolean);
    const field = fieldNames[String(problem.field ?? "").split(".").at(-1)];
    return text + (field ? `请检查「${field}」。` : "") + (names.length ? `相关记录：${names.slice(0, 4).join("、")}。` : "");
  }

  /** Runs one action at a time. A refusal inside a project never ends the session. */
  async function perform(work, onError) {
    if (sending) return;
    const active = ticket;
    sending = true;
    stored = false;
    notify();
    try {
      await work();
    } catch (problem) {
      if (active !== ticket || problem.message === "closed") return;
      if (problem.status === 401 || problem.message === "access_denied") return disconnect("会话已失效或访问权限已撤销，请重新连接。", true);
      if (problem.message === "not_found" && project && await gone(project)) return lost();
      // Only reading it back failed. Asking to save again would store the same thing twice.
      if (stored) return notify("已保存，但没有读到最新内容。请稍后重新打开这个项目，不用再保存一次。", true);
      // What is asked for here can fail as well. The first problem is still the one to tell.
      const extra = await Promise.resolve(onError?.(problem)).catch(() => "");
      if (active === ticket) notify(explain(problem) + (extra ?? ""), true);
    } finally {
      if (active === ticket) sending = false;
    }
  }

  /** Tells a missing project from a missing document. */
  const gone = ({ id, info }) => post("investment_get", { id, since: info.rev }).then(() => false, problem => problem.message === "not_found");

  function lost() {
    close();
    if ($("dialog").open) $("dialog").close();
    if (host.showing()) loadList();
    notify("项目已不可用，或者你已不在这个项目里。未保存的内容已清除。", true);
  }

  /** A repeated attempt with the same content keeps its request number, so nothing is written twice. */
  async function send(operation, data) {
    const content = JSON.stringify([operation, data]);
    if (lastRequest?.content !== content) lastRequest = { content, id: newID("r") };
    const result = await post("investment_" + operation, { ...data, request: lastRequest.id });
    lastRequest = null;
    stored = true;
    return result;
  }

  function close() {
    project = null;
    past = null;
    candidates = null;
    form = null;
    lastRequest = null;
  }

  function reset() {
    ticket++;
    back = null;
    list = null;
    agenda = [];
    orphans = [];
    tab = "overview";
    category = null;
    error = "";
    loading = sending = false;
    close();
  }

  async function loadList() {
    if (!available()) return;
    const active = ticket;
    loading = true;
    error = "";
    rerender();
    try {
      const items = [];
      for (const state of ["active", "archived"]) {
        let after = "";
        do {
          const page = await post("investment_list", { state, after });
          items.push(...page.items);
          after = page.next;
        } while (after);
      }
      list = items.sort((a, b) => a.data.name.localeCompare(b.data.name, "zh-CN"));
    } catch (problem) {
      if (active !== ticket) return;
      if ([401, 403].includes(problem.status)) return disconnect("会话已失效或访问权限已撤销，请重新连接。", true);
      error = explain(problem);
    } finally {
      if (active === ticket) {
        loading = false;
        rerender();
      }
    }
  }

  async function open(id, next = "overview") {
    close();
    tab = next;
    loading = true;
    error = "";
    rerender();
    const active = ticket;
    try {
      const loaded = await read(id);
      if (active !== ticket) return;
      project = loaded;
    } catch (problem) {
      if (active !== ticket) return;
      if (problem.status === 401) return disconnect("会话已失效，请重新连接。", true);
      error = explain(problem);
    } finally {
      if (active === ticket) {
        loading = false;
        rerender();
        $("workspace-title").focus();
      }
    }
  }

  async function read(id, before = null) {
    // An empty mark counts as well. It says that nothing was left out so far.
    const known = before?.view !== undefined && reviews.capable() ? { view: before.view } : {};
    for (let attempt = 0; attempt < 3; attempt++) {
      let history = new Map(before?.history), after = 0, page, view;
      do {
        page = await post("investment_get", { id, since: before?.info.rev ?? 0, after, ...known });
        // What this person may see changed between two pages. Only a fresh start gives one consistent answer.
        if (after && page.view !== view) break;
        // Older versions look different now, so nothing read before may stay.
        if (!after && page.reset) history = new Map();
        view = page.view;
        for (const record of page.records) {
          const versions = history.get(key(record)) ?? [];
          if (!versions.some(item => item.rev === record.rev)) history.set(key(record), [...versions, record]);
        }
        after = page.next;
      } while (after);
      if (!after) return { ...page, id, info: page.project, history };
    }
    throw Object.assign(new Error("service_unavailable"), { status: 503 });
  }

  async function refresh() {
    const active = ticket, { id } = project;
    const next = await read(id, project);
    if (active !== ticket || project?.id !== id) return;
    project = next;
    past = null;
    rerender();
  }

  /** Called by the regular access check. It notices a lost membership and changes made elsewhere. */
  async function poll(visibleNow) {
    if (!available()) { if (project || list) { reset(); rerender(); } return; }
    if (!visibleNow || !project || sending || ++tick % 6) return;
    const { id } = project, active = ticket;
    try {
      const next = await read(id, project);
      if (active !== ticket || project?.id !== id || sending) return;
      const changed = next.info.rev !== project.info.rev || next.info.access !== project.info.access || next.info.readonly !== project.info.readonly
        || next.view !== project.view || JSON.stringify(next.reviews) !== JSON.stringify(project.reviews);
      project = next;
      if (changed && !$("dialog").open && !past) rerender();
    } catch (problem) {
      if (active === ticket && project?.id === id && problem.status === 404) lost();
    }
  }

  // Reading records

  const versions = (type, id) => project.history.get(`${type}:${id}`) ?? [];
  const source = () => past ?? project;
  function record(type, id) {
    const found = (past ? past.records.get(`${type}:${id}`) : versions(type, id).at(-1)) ?? null;
    return found?.data ? found : null;
  }
  function current(type) {
    const all = past ? [...past.records.values()] : [...project.history.values()].map(items => items.at(-1));
    return all.filter(item => item.type === type && item.data).sort((a, b) => first(a) - first(b));
  }
  const first = item => (project.history.get(key(item)) ?? [item])[0].seq;
  const material = id => source().materials.find(item => item.id === id);
  const readable = id => material(id) && !material(id).withdrawn && project.materials.find(item => item.id === id)?.readable !== false;
  /** True when any version of a finding rests on something withdrawn. */
  const sealed = finding => versions("finding", finding.id).some(item => item.data && [item.data.material, ...(item.data.materials ?? [])].some(id => id && !readable(id)));
  const evidenceFor = (type, id) => current("link").filter(link => link.data.target.type === type && link.data.target.id === id)
    .map(link => ({ link, evidence: record("evidence", link.data.evidence) })).filter(item => item.evidence);
  const editable = () => !past && project.info.access !== "read" && !project.info.readonly && project.info.state === "active";
  const isLead = () => !past && project.info.access === "lead";
  const records = () => project.members.some(item => item.member === me() && item.duties.includes("recorder"));

  function person(id) {
    if (id === "system") return "系统";
    const found = project.members.find(item => item.member === id);
    const name = found?.name || (found ? `成员 ${id.slice(0, 8)}` : "已离开的参与人");
    return id === me() ? (found?.name ? `${name}（我）` : "我") : name;
  }

  /** Named as it reads now, or as in the given version. */
  function label(name, data) {
    if (!project) return "";
    const split = name.indexOf(":"), type = name.slice(0, split), id = name.slice(split + 1);
    if (type === "material") return project.materials.find(item => item.id === id)?.title ?? reviews.unseen;
    data ??= versions(type, id).findLast(item => item.data)?.data;
    if (!data) return types[type] ?? "";
    if (type === "signal") return label("condition:" + data.condition);
    if (type === "observation") return `${label("metric:" + data.metric)} ${periodName(data.period)}`;
    if (type === "evidence") return material(data.material)?.title ?? "证据";
    if (type === "variance") return `${label("metric:" + data.metric)} ${periodName(data.period)}的偏差`;
    if (type === "finding" && sealed({ id })) return reviews.gone();
    if (type === "opinion") return reviews.opinionName(data);
    if (type === "link") return `${label("evidence:" + data.evidence)} → ${label(`${data.target.type}:${data.target.id}`)}`;
    if (type === "metric" && data.subject) return `${data.name}（${analysis.subjectName(data.subject)}）`;
    return data.statement ?? data.text ?? data.name ?? data.question ?? data.title ?? data.reason ?? types[type];
  }

  const periodKey = period => ({ half: `${period.year}H${period.n}`, quarter: `${period.year}Q${period.n}`,
    month: `${period.year}-${String(period.n).padStart(2, "0")}` })[period.type] ?? String(period.year);
  const periodName = period => periodText(periodKey(period));
  const periodText = text => text.replace(/^(\d{4})Q(\d)$/, "$1 年第 $2 季度").replace(/^(\d{4})H(\d)$/, (_, year, half) => `${year} 年${half === "1" ? "上" : "下"}半年`)
    .replace(/^(\d{4})-(\d\d)$/, (_, year, month) => `${year} 年 ${Number(month)} 月`).replace(/^(\d{4})$/, "$1 年");
  const amount = (value, metric) => value + (!metric?.data.unit ? "" : metric.data.unit === "%" ? "%" : " " + metric.data.unit);
  const figure = observation => observation.data.missing ? word("missing", observation.data.missing) : amount(observation.data.value, record("metric", observation.data.metric));
  const locked = observation => project.locked?.includes(observation.id) === true;

  function ruleText(condition) {
    const { kind, rule } = condition.data;
    if (!rule) return "由责任人判断";
    if (kind === "count") return `需要 ${rule.needed} ${rule.unit ?? "份"}有效证据`;
    const metric = record("metric", rule.metric);
    const span = rule.periods === 1 ? "最近一期" : `连续 ${rule.periods} ${word("count", rule.period)}`;
    return `${metric ? label(key(metric)) : "指标"}（${word("scope", metric?.data.scope)}${word("span", metric?.data.span)}）${span}${word("op", rule.op)} ${amount(rule.threshold, metric)}`;
  }

  function positionText(position) {
    if (position.page) return `第 ${position.page} 页`;
    const time = position.ms === undefined ? "" : `${Math.floor(position.ms / 60000)}:${String(Math.floor(position.ms / 1000) % 60).padStart(2, "0")} `;
    return position.paragraph === undefined ? time : `${time}${position.section === "summary" ? "小结" : "正文"}第 ${position.paragraph + 1}${position.through === undefined ? "" : ` 至 ${position.through + 1}`} 段`;
  }

  function upcoming() {
    const today = project.today;
    return [
      ...current("event").filter(item => ["expected", "confirmed", "postponed"].includes(item.data.status)).map(item => [item.data.date, item]),
      ...current("thesis").filter(item => item.data.nextReview && !["refuted", "retired"].includes(item.data.status)).map(item => [item.data.nextReview, item]),
      ...current("task").filter(item => item.data.due && item.data.state === "open").map(item => [item.data.due, item]),
      ...current("promise").filter(item => item.data.due && ["open", "revised"].includes(item.data.status)).map(item => [item.data.due, item]),
      ...current("tranche").filter(item => item.data.due && ["planned", "reserved", "committed"].includes(item.data.status)).map(item => [item.data.due, item]),
      ...current("variance").filter(item => item.data.due).map(item => [item.data.due, item])
    ].filter(([date]) => date > today).sort((a, b) => a[0].localeCompare(b[0]));
  }

  const signals = () => current("signal").filter(item => item.data.standing === "current" && !hidden("signal:" + item.id));
  const hidden = name => (project.mark.hidden[name] ?? "") > project.today;

  // Page

  const chip = (text, strong = false) => `<span class="inv-chip${strong ? " strong" : ""}">${esc(text)}</span>`;
  const heading = (title, actions = "") => `<div class="inv-heading"><h2>${esc(title)}</h2><div class="actions">${actions}</div></div>`;
  const nothing = text => `<p class="muted">${esc(text)}</p>`;
  const add = (type, text, preset = "") => editable() ? button(text, "inv-new", `${type}|${preset}`) : "";
  // Kept as first written.
  const final = new Set(["decision", "preview", "memo", "round", "opinion"]);
  const menu = item => `<div class="actions inv-menu">${editable() && !final.has(item.type) ? button("修改", "inv-edit", key(item)) : ""}
    ${button("历史", "inv-history", key(item))}
    ${editable() && !final.has(item.type) ? button("删除", "inv-delete", key(item)) : ""}</div>`;
  /** The passage that was kept when its material was withdrawn. */
  const excerpt = evidence => material(evidence.data.material)?.excerpts?.[evidence.id];
  const quoteLink = evidence => readable(evidence.data.material) ?
    button(material(evidence.data.material).title, "inv-quote", evidence.id, "inv-link") : excerpt(evidence) ? button(material(evidence.data.material).title + "（原文已撤回）", "inv-excerpt", evidence.id, "inv-link")
    : `<span class="muted">${material(evidence.data.material) ? esc(material(evidence.data.material).title) + "（原文已撤回）" : reviews.unseen}</span>`;

  function render() {
    const main = $("main-list");
    if (!project) {
      host.fillColumn("");
      $("workspace-title").textContent = "研究项目";
      main.innerHTML = renderList();
      return;
    }
    const { info } = project;
    $("workspace-title").textContent = info.data.name;
    const subjects = (info.data.subjects ?? []).map(item => [item.name, item.code].filter(Boolean).join(" "));
    const body = { overview: renderOverview, judgement: renderJudgement, metrics: renderMetrics, review: reviews.renderReviews, calendar: renderCalendar, reports: renderReports }[tab]();
    main.innerHTML = `<div class="inv-page">
      <div class="inv-top"><p class="muted">${esc([topicName(info.data.topic) || word("project", info.kind), ...subjects].join(" · "))}</p>
        <div class="actions">${button("全部项目", "inv-list")}${isLead() && info.state === "active" ? button("编辑信息", "inv-info") : ""}
          ${isLead() && canInvite() && info.kind !== "security" && !past ? button("参与人", "inv-members") : ""}
          ${button("修改历史", "inv-history", "")}${button("查看过去某天", "inv-past")}${button("导出", "inv-export")}
          ${isLead() ? button(info.state === "active" ? "归档" : "恢复", "inv-archive") : ""}</div></div>
      ${info.data.question ? `<p class="inv-question">${esc(info.data.question)}</p>` : ""}
      ${info.state === "archived" ? '<p class="warning">项目已归档，内容只读。恢复后可以继续修改。</p>' : ""}
      ${info.readonly ? `<p class="warning">${reasons.project_readonly}</p>` : ""}
      ${project.restricted ? `<p class="warning">${reviews.unseen}。用到它们的数值和文字不会显示。</p>` : ""}
      ${past ? `<div class="warning"><p>这是 ${esc(past.day)} 结束时的项目，只读。</p>
        ${past.late.length ? `<p>后来补录、当时没有依据的材料：${past.late.map(item => esc(`${item.title}（发布于 ${item.published}）`)).join("、")}</p>` : ""}
        <div class="actions">${button("回到现在", "inv-now")}</div></div>` : ""}
      <nav class="inv-tabs" aria-label="项目内容">${Object.entries(tabs).filter(([id]) => id !== "review" || reviews.capable()).map(([id, name]) =>
        `<button type="button" data-action="inv-tab" data-value="${id}" aria-current="${id === tab ? "page" : "false"}">${name}</button>`).join("")}</nav>
      ${body}</div>`;
    host.fillColumn(projectSide());
  }

  // What waits for the person stays beside whichever tab is open.
  function projectSide() {
    if (past) return "";
    const open = current("task").filter(item => item.data.state === "open");
    const unsure = signals().filter(item => item.data.result === "unverified");
    const stale = !editable() ? [] : current("thesis").filter(item => !["refuted", "retired"].includes(item.data.status)
      && (item.data.status !== "supported" || item.data.nextReview && item.data.nextReview <= project.today));
    const block = (name, lines) => lines.length ? `<section><div class="side-head"><h2>${name}</h2></div>${lines.join("")}</section>` : "";
    const more = items => items.length > 5 ? [`<p class="muted">另有 ${items.length - 5} 条</p>`] : [];
    return block("待复核", [...stale.slice(0, 5).map(item => `<div class="side-item"><span>${esc(item.data.statement)}</span> ${button("复核", "inv-edit", key(item), "link")}</div>`), ...more(stale)]) +
      block("待核实", [...[...open.map(item => item.data.question), ...unsure.map(item => label(key(item)) + "（数据待核实）")].slice(0, 5).map(text => `<div class="side-item"><span>${esc(text)}</span></div>`), ...more([...open, ...unsure])]) +
      block("下一事件", upcoming().slice(0, 3).map(([date, item]) => `<div class="side-item"><span>${esc(label(key(item)))}</span><small>${esc(date)}</small></div>`));
  }

  function renderList() {
    if (loading) return '<p class="empty muted" role="status">正在读取研究项目…</p>';
    if (error) return `<div class="empty"><p role="status">${esc(error)}</p><div class="actions">${button("重试", "inv-list")}</div></div>`;
    const row = item => `<div class="row"><div class="title"><h3>${esc(item.data.name)}</h3>
      <small>${esc([topicName(item.data.topic) || word("project", item.kind), word("access", item.access), item.readonly ? "缺少负责人" : ""].filter(Boolean).join(" · "))}</small></div>
      ${button("打开", "inv-open", item.id)}</div>`;
    const active = (list ?? []).filter(item => item.state === "active"), archived = (list ?? []).filter(item => item.state === "archived");
    return `<div class="actions inv-create">${button("新建研究项目", "inv-create", "", "primary")}${host.capabilities().investment.analysis ? button("批量新建", "inv-batch") : ""}${reviews.capable() && list?.length ? button("跨项目复盘", "inv-lessons") : ""}${analysis.funded() && list?.some(item => item.kind === "enterprise") ? button("投入汇总", "inv-funding") : ""}</div>
      ${active.length ? `<section class="bucket reading-list" aria-label="进行中的项目">${active.map(row).join("")}</section>`
        : nothing("还没有研究项目。项目把判断、证据、数值和决策放在一起，资料仍留在原处。")}
      ${archived.length ? `<details class="bucket"><summary>已归档 ${archived.length}</summary>${archived.map(row).join("")}</details>` : ""}`;
  }

  function windowRows(item) {
    const metric = record("metric", record("condition", item.data.condition)?.data.rule?.metric);
    const rows = item.data.window.map(cell => `<li><span>${esc(periodText(cell.period))}</span>
      <strong>${cell.value === undefined ? "—" : esc(amount(cell.value, metric))}</strong><span class="muted">${esc(word("cell", cell.state))}</span>
      ${cell.observation ? evidenceFor("observation", cell.observation).map(({ evidence }) => quoteLink(evidence)).join("") : ""}</li>`).join("");
    return `<ul class="inv-window">${rows}</ul>${item.data.subjects.length ? `<p>有效证据的对象：${esc(item.data.subjects.join("、"))}</p>` : ""}`;
  }

  const signalRow = item => `<article class="inv-item"><div class="inv-line">
      ${chip((item.data.result === "triggered" ? "风险预警 · " : "") + word("result", item.data.result), item.data.result === "triggered")}
      ${item.data.corrected ? chip("更正后") : ""}<strong>${esc(label(key(item)))}</strong>
      ${editable() ? `<div class="actions">${button("处理", "inv-review", item.id)}${button("明天再说", "inv-hide", "signal:" + item.id)}</div>` : ""}</div>${windowRows(item)}</article>`;

  /** The next look back is on the decision itself, not on the last look back. */
  const looked = id => { const { kind, about } = record("decision", id)?.data ?? {}; return kind === "outcome" ? about : id; };

  function dueRow({ key: name, date, type, id }) {
    const act = type === "round" ? button("写意见", "inv-opinion", id) : type === "decision" ? button("记录结果", "inv-new", `decision|outcome:${looked(id)}`) : button("处理", "inv-edit", `${type}:${id}`);
    return `<div class="inv-item inv-line"><span>${esc(date)}</span><span class="muted">${types[type]}</span><span>${esc(label(`${type}:${id}`))}</span>
      ${type === "tranche" && record(type, id)?.data.due !== date && analysis.ready(record(type, id)) ? chip("条件已满足") : ""}${editable() || type === "round" && project.info.state === "active" && !project.info.readonly ? `<div class="actions">${act}${editable() ? button("明天再说", "inv-hide", name) : ""}</div>` : ""}</div>`;
  }

  function renderOverview() {
    const theses = current("thesis"), latest = theses.toSorted((a, b) => b.seq - a.seq)[0];
    const open = current("task").filter(item => item.data.state === "open"), live = past ? [] : signals();
    const next = upcoming()[0], changes = past ? [] : brief();
    const due = past ? [] : project.due.filter(item => !hidden(item.key));
    const row = (title, body) => `<div><dt>${title}</dt><dd>${body || '<span class="muted">尚未记录</span>'}</dd></div>`;
    return `<dl class="inv-facts">
      ${row("最近确认的判断", latest && `${esc(latest.data.statement)} ${chip(word("status", latest.data.status), ["challenged", "refuted"].includes(latest.data.status))}<br><small>${esc(moment(latest.at))}</small>`)}
      ${row("此后的变化", esc(changes.map(([title, lines]) => `${title} ${lines.length}`).join("　·　")))}
      ${row("待核实问题", [...open.slice(0, 3).map(item => esc(item.data.question)), ...live.filter(item => item.data.result === "unverified").map(item => esc(label(key(item)) + "（数据待核实）")),
        open.length > 3 ? `<span class="muted">另有 ${open.length - 3} 条</span>` : ""].filter(Boolean).join("<br>"))}
      ${row("下一事件", next && esc(`${next[0]}　${label(key(next[1]))}`))}
      ${row("负责人", esc(person(project.info.lead)))}</dl>
      ${live.length ? heading("触发的条件") + live.map(signalRow).join("") : ""}
      ${due.length ? heading("到期") + due.map(dueRow).join("") : ""}
      ${past ? "" : heading("变化简报", `${project.mark.seen < project.info.rev ? button("标为已阅", "inv-seen") : ""}
        ${button("确认本期", "inv-confirm", "", "", project.mark.confirmed >= project.info.rev)}`) +
        (changes.length ? changes.map(([title, lines]) => `<h3>${title}</h3><ul class="inv-brief">${lines.map(line => `<li>${line}</li>`).join("")}</ul>`).join("")
          : nothing(project.tracks.some(item => item.gap) ? "记录没有改动，但有来源检查不完整，不能确定没有新消息。" : "上次确认之后没有变化。"))}
      ${past ? "" : renderTracks()}`;
  }

  /** What changed since the person last confirmed a period. Put together without a model. Lines are HTML. */
  function brief() {
    const start = project.mark.confirmed, sections = [];
    const add = (title, lines) => { if (lines.length) sections.push([title, lines]); };
    const latest = [...project.history.values()].map(items => items.at(-1)).filter(item => item.seq > start).sort((a, b) => a.seq - b.seq);
    const before = item => versions(item.type, item.id).findLast(old => old.seq <= start);
    add("条件提醒", latest.filter(item => item.type === "signal").map(item =>
      esc(`${label(key(item))}：${word("result", item.data.result)}${item.data.standing === "current" ? "" : "，" + word("standing", item.data.standing)}`)));
    add("改动的判断", latest.filter(item => item.type === "thesis").map(item => {
      if (!item.data) return esc("已删除：" + label(key(item)));
      const old = before(item), status = word("status", item.data.status);
      if (!old?.data) return esc(`新增：${item.data.statement}（${status}）`);
      return esc(`${item.data.statement}：${old.data.status === item.data.status ? `仍为「${status}」` : `「${word("status", old.data.status)}」改为「${status}」`}${item.data.reason ? "。" + item.data.reason : ""}`);
    }));
    add("数值", latest.filter(item => item.type === "observation" && item.data).map(item => {
      const old = before(item), now = locked(item) ? reviews.withheld : figure(item), head = `${label(key(item))}　${word("observation", item.data.kind)}　`;
      if (!old?.data || locked(item)) return esc(`${old ? "" : "新增："}${head}${now}`);
      return esc(figure(old) === now ? head + now : `更正：${head}${figure(old)} 改为 ${now}`);
    }));
    add("证据和材料", project.materials.filter(item => item.seq > start).map(item => esc((item.withdrawn ? "已撤回：" : "") + item.title)));
    const fresh = project.updates.filter(item => item.seq > start), other = fresh.filter(item => item.state === "other").length;
    add("来源的新条目", [...fresh.filter(item => item.state === "match").map(item => host.link(item.url, item.title)),
      ...(other ? [`另有 ${other} 条未包含关键词`] : [])]);
    for (const [title, lines] of [...analysis.brief(latest), ...reviews.brief(latest)]) add(title, lines.map(esc));
    add("待办、事件、方案与设想", latest.filter(item => ["task", "event", "option", "outlook", "tranche"].includes(item.type)).map(item => {
      if (!item.data) return esc("已删除：" + label(key(item)));
      const state = item.type === "event" ? word("eventStatus", item.data.status) : item.type === "tranche" ? word("tranche", item.data.status) : word("state", item.data.state);
      return esc(label(key(item)) + (state ? `（${state}）` : ""));
    }));
    add("决策与报告", latest.filter(item => ["decision", "report"].includes(item.type) && item.data).map(item => esc(label(key(item)))));
    if (!sections.length) return sections;
    add("缺口", [...current("condition").flatMap(item => (project.conditions[item.id]?.window ?? []).filter(cell => !["meets", "fails"].includes(cell.state))
      .map(cell => esc(`${item.data.text}：${periodText(cell.period)}${word("cell", cell.state)}`))),
      ...project.tracks.filter(item => item.gap).map(item => esc(`${item.name}：${word("gap", item.gap)}`))]);
    add("下一事件", upcoming().slice(0, 1).map(([date, item]) => esc(`${date}　${label(key(item))}`)));
    return sections;
  }

  function renderTracks() {
    return heading("跟踪的来源", editable() ? button("添加来源", "inv-track") : "") + (project.tracks.length ? project.tracks.map(item => `<div class="inv-item inv-line">
      <span><strong>${esc(item.name || "来源")}</strong><br><small>${esc(item.keywords.length ? "关键词：" + item.keywords.join("、") : "全部条目")} · ${item.checked ? "最后成功检查 " + esc(moment(item.checked)) : "尚未成功检查"}${item.interval ? "" : " · 仅手动检查"}</small></span>
      ${item.gap ? chip(word("gap", item.gap), true) : ""}
      ${editable() && (item.mine || isLead()) ? `<div class="actions">${item.mine ? button("关键词", "inv-track", item.source) : ""}${button("停止跟踪", "inv-untrack", item.source)}</div>` : ""}</div>`).join("")
      : nothing("还没有跟踪来源。可以从你的私人订阅里选择。"));
  }

  function evidenceList(item) {
    const found = evidenceFor(item.type, item.id), counts = past ? null : project.sources[key(item)];
    const lines = entries => `<ul class="inv-evidence">${entries.map(({ link, evidence }) => `<li>${chip(word("relation", link.data.relation))}
        ${quoteLink(evidence)}<span class="muted">${esc([word("nature", evidence.data.nature), positionText(evidence.data.position), word("informant", evidence.data.informant), evidence.data.subject, word("verdict", evidence.data.verdict), link.data.note].filter(Boolean).join(" · "))}</span>
        ${editable() ? button("修改", "inv-edit", key(evidence), "inv-small") : ""}</li>`).join("")}</ul>`;
    // What speaks for and against stands side by side, the rest below.
    const sides = ["supports", "opposes"].map(relation => found.filter(({ link }) => link.data.relation === relation));
    const other = found.filter(({ link }) => !["supports", "opposes"].includes(link.data.relation));
    return `${counts?.[0] > 1 ? `<p class="muted">${counts[0]} 条证据，${counts[1]} 个独立来源</p>` : ""}
      ${sides.some(side => side.length) ? `<div class="inv-sides">${sides.map((side, index) => `<div><h4>${index ? "反驳" : "支持"}</h4>${side.length ? lines(side) : '<p class="muted">暂无</p>'}</div>`).join("")}</div>` : ""}
      ${other.length ? lines(other) : ""}
      ${editable() ? button("添加证据", "inv-evidence", key(item), "inv-small") : ""}`;
  }

  function renderJudgement() {
    const theses = current("thesis"), conditions = current("condition"), tasks = current("task").sort((a, b) => (a.data.state === "open" ? 0 : 1) - (b.data.state === "open" ? 0 : 1));
    const linked = new Set(current("link").map(item => item.data.evidence)), loose = current("evidence").filter(item => !linked.has(item.id));
    const outcome = item => past ? null : project.conditions[item.id];
    return `${heading("判断", add("thesis", "新增判断"))}
      ${theses.map(item => `<article class="inv-item"><div class="inv-line"><strong>${esc(item.data.statement)}</strong>${chip(word("status", item.data.status), ["challenged", "refuted"].includes(item.data.status))}${menu(item)}</div>
        <p class="muted">${esc([person(item.data.owner), item.data.nextReview && "下次复核 " + item.data.nextReview, item.data.due && "验证期限 " + item.data.due].filter(Boolean).join(" · "))}</p>
        ${item.data.reason ? `<p>最近一次的理由：${esc(item.data.reason)}</p>` : ""}
        ${(item.data.conditions ?? []).map(id => `<p class="muted">条件：${esc(label("condition:" + id))}</p>`).join("")}${evidenceList(item)}</article>`).join("") || nothing("还没有判断。先写一句以后可以证实或推翻的话。")}
      ${heading("条件", add("condition", "新增条件"))}
      ${conditions.map(item => {
        const result = outcome(item), metric = record("metric", item.data.rule?.metric);
        return `<article class="inv-item"><div class="inv-line"><strong>${esc(item.data.text)}</strong>
          ${item.data.met ? result?.fulfilled === false ? chip("需重新确认", true) : chip("已确认满足") : result ? chip(word("result", result.outcome), result.outcome === "triggered") : ""}${menu(item)}</div>
          <p class="muted">${esc([word("purpose", item.data.purpose), ruleText(item), item.data.blocking ? "未满足时阻断决议" : ""].filter(Boolean).join(" · "))}</p>
          ${(result?.window ?? []).map(cell => `<p>${esc(`${periodText(cell.period)}　${cell.value == null ? "—" : amount(cell.value, metric)}　${word("cell", cell.state)}`)}</p>`).join("")}
          ${item.data.kind === "count" && result ? `<p>有效对象 ${result.subjects.length} / ${item.data.rule.needed}${result.subjects.length ? "：" + esc(result.subjects.join("、")) : ""}</p>` : ""}
          ${item.data.metReason ? `<p>依据：${esc(item.data.metReason)}</p>` : ""}${evidenceList(item)}</article>`;
      }).join("") || nothing("还没有条件。条件写明什么情况下要推翻或重新检查判断。")}
      ${project.info.kind === "enterprise" ? heading("方案", add("option", "新增方案")) + `<div class="inv-scroll"><table><thead><tr><th>方案</th><th>投入</th><th>资金来源</th><th>时间</th><th>预期效益</th><th>风险</th><th>退出方式</th><th></th></tr></thead><tbody>
        ${current("option").map(item => `<tr><th scope="row">${esc(item.data.name)}</th>${["investment", "funding", "timing", "benefits", "risks", "exit"].map(name => `<td>${esc(item.data[name] ?? "—")}</td>`).join("")}<td>${menu(item)}</td></tr>`).join("")}</tbody></table></div>` : ""}
      ${analysis.renderTranches()}
      ${analysis.renderOutlooks()}
      ${heading("待办", (editable() ? button("从模板加入问题", "inv-questions") : "") + add("task", "新增待办"))}
      ${tasks.map(item => `<article class="inv-item"><div class="inv-line"><span>${esc(item.data.question)}</span>${chip(word("state", item.data.state))}${menu(item)}</div>
        <p class="muted">${esc([person(item.data.owner), item.data.due && "期限 " + item.data.due, item.data.blocking && "阻断决议", item.data.evidence && "需要：" + item.data.evidence, item.data.closing && "关闭说明：" + item.data.closing].filter(Boolean).join(" · "))}</p>${evidenceList(item)}</article>`).join("") || nothing("没有待办。")}
      ${loose.length ? heading("还没有关联的证据") + loose.map(item => `<div class="inv-item inv-line">${quoteLink(item)}<span class="muted">${esc(positionText(item.data.position))}</span>${menu(item)}</div>`).join("") : ""}
      ${analysis.renderInvestigations()}
      ${renderMaterials()}`;
  }

  function renderMaterials() {
    const items = source().materials, state = { same: "", changed: "原文已更新", missing: "原文已移动或删除" };
    const count = name => items.filter(item => (item.category ?? "") === name).length;
    const groups = Object.entries({ ...categories, "": "未分类" }).filter(([name]) => count(name));
    // The last material of the chosen kind may have been given another one.
    const chosen = groups.some(([name]) => name === category) ? category : null;
    const filter = (name, title, total) => `<button type="button" data-action="inv-category" data-value="${name ?? "all"}" aria-pressed="${name === chosen}">${title} ${total}</button>`;
    return `${heading("材料", editable() ? button("手工录入", "inv-manual") : "")}
      ${nothing("在资料的段落菜单里选择「加入研究项目」，会冻结当时的版本。")}
      ${analysis.renderInformants()}
      ${groups.some(([name]) => name) ? `<div class="inv-filter" role="group" aria-label="按分类筛选材料">${filter(null, "全部", items.length)}${groups.map(([name, title]) => filter(name, title, count(name))).join("")}</div>` : ""}
      ${items.filter(item => chosen === null || (item.category ?? "") === chosen).map(item => {
        const mine = item.owner === me(), usable = !item.withdrawn && item.readable !== false;
        return `<div class="inv-item inv-line"><span><strong>${esc(item.title)}</strong><br><small>${esc([categories[item.category], item.kind === "manual" ? "手工摘录，尚未核对原文" : "", item.published && "发布于 " + item.published,
          "放入于 " + day(item.added, zone()), person(item.owner), "模型：" + word("model", item.model), item.export ? "可导出" : "不可导出", reviews.audienceText(item), state[item.original] ?? ""].filter(Boolean).join(" · "))}</small></span>
          ${usable ? "" : chip(item.withdrawn ? "材料已撤回" : "引用的材料已撤回")}
          ${past || item.withdrawn ? "" : `<div class="actions">${usable ? button("查看", "inv-material", item.id) : ""}
            ${mine && editable() ? button(canCategorize() ? "分类与授权" : "授权", "inv-permission", item.id) : ""}${mine || isLead() ? button("撤回", "inv-withdraw", item.id) : ""}</div>`}</div>`;
      }).join("")}`;
  }

  function renderMetrics() {
    const metrics = current("metric"), all = current("observation");
    const cik = (project.info.data.subjects ?? []).find(item => item.cik)?.cik;
    // With several subjects their metrics make a long list, so the comparison comes first.
    const sided = analysis.subjects().length > 1;
    return (sided ? analysis.renderComparison() : "") + heading("指标", (editable() ? button("常用指标", "inv-starters") : "") + add("metric", "新增指标") + (metrics.length ? add("observation", "录入数值") : "")) + (metrics.map(metric => {
      const rows = all.filter(item => item.data.metric === metric.id).sort((a, b) => b.data.period.end.localeCompare(a.data.period.end));
      return `<article class="inv-item"><div class="inv-line"><strong>${esc(label(key(metric)))}</strong>
        <span class="muted">${esc([metric.data.unit, metric.data.currency, word("scope", metric.data.scope), word("span", metric.data.span)].filter(Boolean).join(" · "))}</span>${menu(metric)}</div>
        ${rows.length ? `<div class="inv-scroll"><table><thead><tr><th>期间</th><th>数值</th><th>说明</th><th>出处</th><th></th></tr></thead><tbody>${rows.map(item => {
          const sources = evidenceFor("observation", item.id);
          return `<tr><th scope="row">${esc(periodName(item.data.period))}</th><td class="inv-number">${locked(item) ? `<span class="muted">${reviews.withheld}</span>` : esc(figure(item))}</td>
            <td>${esc([word("observation", item.data.kind), item.data.scenario, item.data.confirmed ? "" : "未确认", item.data.scope && word("scope", item.data.scope), item.data.span && word("span", item.data.span), item.data.correction ? "已更正" : ""].filter(Boolean).join(" · "))}</td>
            <td>${item.data.feed ? analysis.feedText(item.data.feed, cik) : ""}${sources.map(({ evidence }) => quoteLink(evidence)).join("") || item.data.feed ? sources.map(({ evidence }) => quoteLink(evidence)).join("") : '<span class="muted">没有出处</span>'}${editable() ? button("添加出处", "inv-evidence", key(item), "inv-small") : ""}</td><td>${menu(item)}</td></tr>`;
        }).join("")}</tbody></table></div>` : nothing("还没有数值。")}</article>`;
    }).join("") || nothing("还没有指标。先写明名称、单位和口径，再录入每一期的数值。")) + (sided ? "" : analysis.renderComparison()) + analysis.renderMetrics();
  }

  function renderCalendar() {
    const next = upcoming(), done = current("event").filter(item => ["occurred", "cancelled"].includes(item.data.status)).sort((a, b) => b.data.date.localeCompare(a.data.date));
    const row = ([date, item]) => `<div class="inv-item inv-line"><span>${esc(date)}</span><span class="muted">${types[item.type]}</span><span>${esc(label(key(item)))}</span>
      ${item.type === "event" ? chip(word("eventStatus", item.data.status)) : ""}${menu(item)}</div>`;
    return `${heading("今天及以前到期", add("event", "新增事件"))}${past ? nothing("查看过去时不列出到期事项。") : project.due.map(dueRow).join("") || nothing("没有到期的事项。")}
      ${heading("接下来")}${next.map(row).join("") || nothing("尚未记录")}
      ${done.length ? heading("已发生或取消的事件") + done.map(item => row([item.data.date, item])).join("") : ""}
      <p class="muted">日期按项目时区 ${esc(zone())} 计算。</p>`;
  }

  function renderReports() {
    const decisions = current("decision"), enterprise = project.info.kind === "enterprise", blocking = past ? [] : project.blocking;
    const actions = enterprise ? (records() ? add("decision", "录入决议", "resolution") : "") : add("decision", "写日记", "diary");
    return `${heading(enterprise ? "决议" : "研究日记", actions)}
      ${enterprise && blocking.length ? `<p class="warning">还有 ${blocking.length} 项阻断没有关闭，暂时不能录入「通过」：${esc(blocking.slice(0, 4).map(label).join("、"))}</p>` : ""}
      ${decisions.filter(item => ["diary", "resolution"].includes(item.data.kind)).reverse().map(item => `<article class="inv-item"><div class="inv-line">
        <span>${esc(item.data.date ?? day(item.at, zone()))}</span>${chip(item.data.action ? word("action", item.data.action) : word("conclusion", item.data.conclusion))}
        <span class="muted">${esc(person(item.author))}</span><div class="actions">${button("当时的依据", "inv-snapshot", item.id)}
        ${editable() && (!enterprise || records()) ? button("更正", "inv-new", `decision|correction:${item.id}`) : ""}${editable() ? button("记录结果", "inv-new", `decision|outcome:${item.id}`) : ""}
        ${enterprise && editable() && records() && reviews.renewing() && item.data.kind === "resolution" ? button("重新论证", "inv-renew", item.id) : ""}</div></div>
        ${reviews.renderDuties(item)}<p class="inv-prose">${esc(item.data.reason)}</p>${item.data.dissent ? `<p class="inv-prose">不同意见：${esc(item.data.dissent)}</p>` : ""}
        ${["conditions", "tasks"].flatMap(name => (item.data[name] ?? []).map(id => `<p class="muted">· ${esc(label(`${name.slice(0, -1)}:${id}`))}</p>`)).join("")}
        ${item.data.memo && record("memo", item.data.memo) ? `<p>${button("依据的决策材料：" + record("memo", item.data.memo).data.title, "inv-memo", item.data.memo, "inv-link")}</p>` : ""}
        ${item.data.external ? `<p>外部审批编号 ${esc(item.data.external)}</p>` : ""}
        ${decisions.filter(later => later.data.about === item.id).map(later => `<p class="inv-later">${esc(`${word("decision", later.data.kind)}（${day(later.at, zone())}）：${later.data.reason}${later.data.cause ? `\n主要原因：${word("cause", later.data.cause)}` : ""}${later.data.lesson ? `\n经验：${later.data.lesson}` : ""}${reviews.lookedBack(later.data)}`)}</p>`).join("")}</article>`).join("") || nothing("尚未记录")}
      ${heading("报告")}
      ${current("report").reverse().map(item => `<div class="inv-item inv-line"><span><strong>${esc(item.data.title)}</strong><br><small>截至 ${esc(item.data.asOf)} · 引用 ${item.data.materials.length} 份材料</small></span>
        ${item.data.material && readable(item.data.material) && item.data.materials.every(id => readable(id)) ? button("查看", "inv-material", item.data.material) : `<span class="muted">${item.data.materials.every(material) ? "引用的材料已撤回，报告已锁定" : reviews.unseen}</span>`}${menu(item)}</div>`).join("")
        || nothing("还没有报告。报告可在 Mac 的复盘里生成，再存回项目。")}
      <p class="muted">可在 Mac 上生成建议。</p>`;
  }

  // Forms

  const requiredChoices = new Set(["status", "condition", "purpose", "scope", "span", "observation", "nature", "state", "action", "conclusion", "eventStatus"]);

  function control([name, title, kind, hint = ""], draft) {
    const id = `inv-${name}`, value = draft[name], help = hint ? `<small id="${id}-help">${esc(hint)}</small>` : "", about = hint ? ` aria-describedby="${id}-help"` : "";
    const wrap = body => `<label data-field="${name}">${esc(title)}${body}${help}</label>`;
    if (kind === "text") return wrap(`<textarea name="${name}" id="${id}" rows="3"${about}>${esc(value)}</textarea>`);
    if (kind === "line") return wrap(`<input name="${name}" id="${id}" value="${esc(value)}" autocomplete="off"${about}>`);
    if (kind === "date") return wrap(`<input type="date" name="${name}" id="${id}" value="${esc(value)}"${about}>`);
    if (kind === "flag") return `<label class="inv-flag" data-field="${name}"><input type="checkbox" name="${name}" id="${id}"${value ? " checked" : ""}${about}><span>${esc(title)}${help}</span></label>`;
    if (kind === "member" || kind === "member?") {
      const people = project.members.filter(item => item.active);
      return people.length < 2 ? "" : wrap(select(name, [...(kind === "member?" ? [["", "不填"]] : []), ...people.map(item => [item.member, person(item.member)])], value));
    }
    if (kind.endsWith("[]")) {
      const items = kind === "prerequisite[]" ? current("condition").filter(item => item.data.purpose === "prerequisite" || value?.includes(item.id)) : current(kind.slice(0, -2));
      if (kind === "prerequisite[]" && !items.length) return `<p class="muted" data-field="${name}">${esc(title + "：还没有可选的。先新增一项条件，用途选「前提条件」。")}</p>`;
      return items.length ? `<fieldset data-field="${name}"><legend>${esc(title)}</legend>${items.map(item => `<label class="inv-flag"><input type="checkbox" data-many="${name}" value="${esc(item.id)}"${value?.includes(item.id) ? " checked" : ""}><span>${esc(label(key(item)))}</span></label>`).join("")}</fieldset>` : "";
    }
    if (kind.endsWith("#")) return wrap(select(name, [["", "不填"], ...current(kind.slice(0, -1)).map(item => [item.id, label(key(item))])], value));
    if (kind === "metric*") return wrap(select(name, current("metric").map(item => [item.id, label(key(item))]), value));
    if (kind === "subject?") return analysis.subjects().length ? wrap(select(name, [["", "不填"], ...analysis.subjects().map(item => [item.id, item.name])], value)) : "";
    if (kind === "period*") return periodControl(value);
    if (kind === "rule") return ruleControl(draft);
    const optional = kind.endsWith("?"), group = optional ? kind.slice(0, -1) : kind;
    return wrap(select(name, [...(optional || !requiredChoices.has(group) ? [["", "不填"]] : []), ...Object.entries(words[group]).filter(([id]) => group !== "action" || actions().includes(id))], value));
  }

  const select = (name, items, value) => `<select name="${name}" id="inv-${name}">${items.map(([id, title]) =>
    `<option value="${esc(id)}"${id === (value ?? "") ? " selected" : ""}>${esc(title)}</option>`).join("")}</select>`;

  function periodControl(value) {
    const now = new Date(), start = value ?? { type: "quarter", year: now.getFullYear(), n: Math.floor(now.getMonth() / 3) + 1, end: "" };
    return `<fieldset data-field="period"><legend>期间</legend><div class="inv-inline">
      <label>类型${select("periodType", Object.entries(words.period), start.type)}</label>
      <label>年份<input type="number" name="periodYear" id="inv-periodYear" min="1900" max="2200" value="${esc(start.year)}"></label>
      <label>第几期<input type="number" name="periodN" id="inv-periodN" min="1" max="12" value="${esc(start.n)}"></label>
      <label>截止日<input type="date" name="periodEnd" id="inv-periodEnd" value="${esc(start.end)}"></label></div>
      <small>截止日留空时按自然年推算。财年不同的公司请改成公告里的日期。</small></fieldset>`;
  }

  function ruleControl({ rule = {}, kind }) {
    return `<fieldset data-field="rule" data-rule="metric"${kind === "metric" ? "" : " hidden"}><legend>条件公式</legend><div class="inv-inline">
      <label>指标${select("ruleMetric", [["", "请选择"], ...current("metric").map(item => [item.id, label(key(item))])], rule.metric)}</label>
      <label>连续期数<input type="number" name="rulePeriods" id="inv-rulePeriods" min="1" max="12" value="${esc(rule.periods ?? 2)}"></label>
      <label>期间${select("rulePeriod", Object.entries(words.period), rule.period)}</label><label>比较${select("ruleOp", Object.entries(words.op), rule.op)}</label>
      <label>数值<input name="ruleThreshold" id="inv-ruleThreshold" value="${esc(rule.threshold)}" autocomplete="off"></label></div></fieldset>
      <fieldset data-field="rule" data-rule="count"${kind === "count" ? "" : " hidden"}><legend>需要的有效证据</legend><div class="inv-inline">
      <label>数量<input type="number" name="ruleNeeded" id="inv-ruleNeeded" min="1" max="100" value="${esc(rule.needed ?? 2)}"></label>
      <label>单位<input name="ruleUnit" id="inv-ruleUnit" value="${esc(rule.unit)}" placeholder="例如：家客户" autocomplete="off"></label></div></fieldset>`;
  }

  const field = name => $("inv-form")?.querySelector(`[name="${name}"]`);
  const input = name => (field(name)?.value ?? "").trim();

  /** Reads the fields on screen into a record. Empty fields are left out, and fields that don't apply never appear. */
  function collect(type, start, fields, old) {
    const data = { ...start };
    for (const [name, , kind] of fields) {
      if (kind === "flag") {
        if (field(name)?.checked) data[name] = true;
        else if (forced[type]?.[name] !== undefined) data[name] = forced[type][name];
        else delete data[name];
      } else if (kind.endsWith("[]")) {
        const chosen = [...$("inv-form").querySelectorAll(`[data-many="${name}"]`)].filter(item => item.checked).map(item => item.value);
        if (chosen.length) data[name] = chosen;
        else delete data[name];
      } else if (kind === "period*") {
        const type = input("periodType"), year = Number(input("periodYear")), n = type === "year" ? 1 : Number(input("periodN"));
        const month = 12 / { year: 1, half: 2, quarter: 4, month: 12 }[type] * n;
        const end = input("periodEnd") || new Date(Date.UTC(year, month, 0)).toISOString().slice(0, 10);
        data.period = { type, year, n, end };
      } else if (kind === "rule") {
        const chosen = input("kind");
        if (chosen === "metric") data.rule = { metric: input("ruleMetric"), op: input("ruleOp"), threshold: input("ruleThreshold"), periods: Number(input("rulePeriods")), period: input("rulePeriod") };
        else if (chosen === "count") data.rule = { needed: Number(input("ruleNeeded")), ...(input("ruleUnit") ? { unit: input("ruleUnit") } : {}) };
        else delete data.rule;
      } else if (field(name)) {
        if (input(name)) data[name] = input(name);
        else delete data[name];
      }
    }
    if (type === "tranche") {
      if (data.amount) data.amount = data.amount.replace(/[,，\s]/g, "");
      if (data.currency) data.currency = data.currency.toUpperCase();
    }
    for (const [name, , , , applies] of fields) if (applies && !applies(data, old)) delete data[name];
    return data;
  }

  function starting(type) {
    const today = project.today, owner = me();
    return { thesis: { status: "pending", owner }, condition: { kind: "metric", purpose: "refute", owner }, metric: { scope: "consolidated", span: "single" },
      observation: { kind: "actual", metric: current("metric")[0]?.id }, evidence: { nature: "disclosed" }, option: {}, outlook: {}, tranche: { status: "planned", currency: current("tranche").at(-1)?.data.currency ?? "CNY" }, task: { owner, blocking: false, state: "open" },
      event: { status: "expected", date: today }, promise: { status: "open" }, variance: { cause: "information", owner, metric: current("metric")[0]?.id }, decision: { date: today } }[type];
  }

  /** Shows only the fields that apply to what is chosen so far. */
  function adjust(fields, start, type, old) {
    const draft = collect(type, start, fields, old);
    for (const [name, , , , applies] of fields) {
      if (!applies) continue;
      for (const block of $("inv-form").querySelectorAll(`[data-field="${name}"]`)) block.hidden = !applies(draft, old);
    }
    for (const block of $("inv-form").querySelectorAll("[data-rule]")) block.hidden = block.dataset.rule !== draft.kind;
  }

  function dialog(title, body, submit, save) {
    form = { dirty: false };
    const own = form;
    modal(title, `<form id="inv-form">${body}</form>`, `${button("取消", "inv-cancel")}<button type="submit" form="inv-form" class="primary">${esc(submit)}</button>`);
    $("inv-form").addEventListener("input", () => { own.dirty = true; });
    $("inv-form").addEventListener("submit", event => {
      event.preventDefault();
      save();
    });
  }

  function done(message = "") {
    form = null;
    if (back) return leave(message);
    if ($("dialog").open) $("dialog").close();
    if (message) notify(message);
  }

  /** Goes back to the passage that was being read. */
  function leave(message = "", id = "") {
    const resume = back;
    back = null;
    close();
    resume(message, id);
  }

  /** The same fields in the same order, for comparing. */
  const sorted = value => value && typeof value === "object" ? Object.entries(value).sort(([a], [b]) => a < b ? -1 : 1) : value;

  function edit(type, item = null, preset = {}, title = "") {
    const start = item ? item.data : { ...starting(type), ...preset }, fields = forms[type], id = item?.id ?? newID(type[0]);
    let base = item?.rev ?? 0;
    const kept = { ...start };
    if (item) for (const name of ["reason", "signal"]) if (type === "thesis") delete kept[name];
    if (item && ["observation", "tranche"].includes(type)) delete kept.correction;
    if (item && hides(item, "value")) delete kept.value;
    dialog(title || `${item ? "修改" : "新增"}${types[type]}`, `<div id="inv-conflict"></div>${fields.map(entry => control(entry, kept)).join("")}`, "保存", () => {
      const data = collect(type, kept, fields, item);
      // A figure changed by hand no longer comes from the SEC.
      if (type === "observation" && item && ["metric", "period", "value", "missing"].some(name => JSON.stringify(sorted(data[name])) !== JSON.stringify(sorted(item.data[name])))) delete data.feed;
      perform(async () => {
        await send("write", { id: project.id, changes: [{ type, id, base, data }] });
        done("已保存。");
        await refresh();
      }, async problem => {
        if (problem.message !== "revision_conflict") return "";
        await refresh();
        const latest = versions(type, id).at(-1);
        if (!latest) return "";
        base = latest.rev;
        $("inv-conflict").innerHTML = compare(type, latest, data);
        return "下面并排列出两版。再次保存会在对方之后写入你的版本，两版都留在历史里。";
      });
    });
    $("inv-form").addEventListener("change", () => adjust(fields, kept, type, item));
    if (type === "metric") {
      field("name").closest("label").insertAdjacentHTML("afterend", '<div id="inv-definition" role="status"></div>');
      const hint = () => { $("inv-definition").innerHTML = analysis.defined(input("name")).map(text => `<small>${esc(text)}</small>`).join(""); };
      field("name").addEventListener("input", hint);
      hint();
    }
    adjust(fields, kept, type, item);
    // Written in the step before this one.
    if (preset.afresh) form.dirty = true;
    if (type === "decision" && preset.kind === "outcome") $("inv-conflict").innerHTML = reviews.reasoned(preset.about);
    // The field that got the focus may just have been hidden.
    if (document.activeElement?.closest("[hidden]")) {
      [...$("inv-form").querySelectorAll("input, select, textarea")].find(field => !field.closest("[hidden]"))?.focus();
    }
  }

  function shown(name, value) {
    if (value === undefined || value === null) return "—";
    if (name === "premises") return value.map(id => label("thesis:" + id)).join("、");
    if (Array.isArray(value)) return value.map(id => label(`${name.replace(/s$/, "")}:${id}`)).join("、");
    if (name === "period") return `${periodName(value)}（截至 ${value.end}）`;
    if (name === "position") return positionText(value);
    if (name === "proposal") return suggested(value);
    if (name === "target") return label(`${value.type}:${value.id}`);
    if (typeof value === "object") return Object.values(value).join(" ");
    if (typeof value === "boolean") return value ? "是" : "否";
    if (["owner", "proposer"].includes(name)) return person(value);
    if (["metric", "signal", "material", "memo", "option", "calculation"].includes(name)) return label(`${name}:${value}`);
    if (["about", "renews"].includes(name)) return label("decision:" + value);
    return String(value);
  }

  // Fields that no form offers, but the history shows.
  const fixed = { decision: { kind: "decision" }, suggestion: { state: "proposed" }, link: { relation: "relation" } };
  const groupOf = (type, name) => fixed[type]?.[name] ?? forms[type]?.find(entry => entry[0] === name)?.[2].replace(/[?*#]|\[\]/g, "");

  function suggested(proposal, hidden) {
    if (proposal.type === "thesis") return `新判断：${proposal.statement}`;
    if (proposal.type === "promise") return `管理层承诺：${proposal.topic}，${proposal.statement}`;
    if (proposal.type === "observation") return `数值：${label("metric:" + proposal.metric)} ${periodName(proposal.period)} ${hidden ? reviews.gone() : amount(proposal.value, record("metric", proposal.metric))}`;
    return `${word("relation", proposal.relation)}判断`;
  }

  // A figure that rests on a material this person may not see stays hidden in every version.
  const hides = (item, name) => item.type === "observation" && name === "value" && locked(item)
    || item.type === "finding" && name === "text" && sealed(item);

  function describe(type, name, value, data) {
    const special = value === undefined || value === null ? null : reviews.describe(type, name, value, data) ?? analysis.describe(type, name, value, data);
    if (special !== null) return special;
    const group = groupOf(type, name);
    if (group === "subject") return value ? analysis.subjectName(value) : "—";
    return typeof value === "string" && words[group]?.[value] ? words[group][value] : shown(name, value);
  }

  function compare(type, latest, mine) {
    if (!latest.data) return '<p class="warning">这条记录已在别处删除。</p>';
    const names = forms[type].map(entry => entry[0]).filter(name => JSON.stringify(latest.data[name]) !== JSON.stringify(mine[name]));
    return `<div class="inv-scroll"><table><caption>${esc(person(latest.author))} 于 ${esc(moment(latest.at))} 保存了另一版</caption><thead><tr><th>内容</th><th>对方的版本</th><th>你的版本</th></tr></thead><tbody>
      ${names.map(name => `<tr><th scope="row">${esc(forms[type].find(entry => entry[0] === name)[1] || "条件公式")}</th><td>${esc(hides(latest, name) ? type === "observation" ? reviews.withheld : reviews.gone() : describe(type, name, latest.data[name]))}</td><td>${esc(describe(type, name, mine[name]))}</td></tr>`).join("")}</tbody></table></div>`;
  }

  const permissions = (model, exported, viewers) => `<fieldset><legend>授权</legend>
    <label>模型处理${select("model", Object.entries(words.model), model)}</label>
    <label class="inv-flag"><input type="checkbox" name="export"${exported ? " checked" : ""}><span>允许导出正文</span></label></fieldset>${reviews.audience(viewers)}`;
  const canCategorize = () => Boolean(host.capabilities().investment.categories);
  const categoryControl = value => canCategorize() ? `<label>分类${select("category", [["", "未分类"], ...Object.entries(categories)], value)}</label>` : "";
  const chosenCategory = () => canCategorize() ? { category: input("category") } : {};
  const defaultModel = info => host.capabilities().service === "team" && info.kind !== "security" ? "none" : "external";
  const consent = info => info.kind !== "security" && host.capabilities().service === "team"
    ? (reviews.capable() ? "不限定时，" : "") + "项目的全部参与人都能看到这一版，以后加入的人也能看到。你离开团队后，材料仍会保留，由项目负责人撤回。私人批注不会带入。"
    : "只有你能看到这个项目。私人批注不会带入。";

  // Questions to start a project with. The same text as contracts/schemas/investment/questions.json. A test compares the two.
  const templates = [
    { name: "公司研究", aim: "这家公司靠什么取胜？什么证据会改变结论？", questions: [
      { question: "公司靠什么赚钱？各项业务占收入和利润多少？", evidence: "年报的分部数据和业务说明", core: true },
      { question: "收入增长来自销量、价格还是份额？能持续多久？", evidence: "近三到五年的量价数据，与同行对比", core: true },
      { question: "比对手强在哪里？从哪些数字能看出来？", evidence: "份额、毛利率和客户留存，与两三家同行对比", core: true },
      { question: "利润和现金流是否一致？差异来自哪里？", evidence: "现金流量表，应收、存货和一次性损益的附注", core: true },
      { question: "毛利率和费用率为什么变化？成本里有多少是固定的？", evidence: "成本构成、费用明细和产能利用率", core: false },
      { question: "投入的资本回报如何？债务压力大不大？", evidence: "资本开支、投入资本回报率和债务到期表", core: false },
      { question: "管理层过去说的做到了多少？激励和公司的长期目标一致吗？", evidence: "历年公开目标与实际结果，薪酬和激励披露", core: false },
      { question: "不看别人的估计，自己从头算一次：市场有多大，能拿到多少？", evidence: "客户数量、每家愿意付的价格和可能的占有率，逐项写明来源，再和公开数字对照", core: true },
      { question: "外界对这家公司有什么预期？哪些可能不对？", evidence: "主流报道、行业报告和公司公开目标，与自己的判断对照", core: true },
      { question: "未来一年有哪些事会改变现在的判断？", evidence: "财报、产品和监管日程，记入日历", core: false },
      { question: "出现什么情况，就说明判断错了？", evidence: "可以观察的指标和阈值，写成项目里的条件", core: true }
    ] },
    { name: "竞争分析", aim: "对手靠什么取胜？我们该怎么应对？", questions: [
      { question: "和谁竞争？客户还会拿什么来替代？", evidence: "客户采购时的比较名单，按产品和地区分别列出", core: true },
      { question: "对手的目标客户是谁？靠什么打动他们？", evidence: "对手的产品页、报价和招标文件，客户访谈", core: true },
      { question: "产品差在哪里？客户在意哪些差别？", evidence: "同一场景下的功能、性能和价格对照，注明测试日期", core: true },
      { question: "对手怎样定价？成本比我们低在哪里？", evidence: "公开报价、毛利率、产能和供应来源，推算的部分单独标出", core: true },
      { question: "份额在怎样变化？从谁那里来，到谁那里去？", evidence: "至少两个来源的份额数据，客户增减的例子", core: true },
      { question: "对手的资金和人员投向哪里？", evidence: "资本开支、研发费用、招聘岗位、专利和收购公告", core: true },
      { question: "对手的渠道和合作方有哪些？哪些是独家的？", evidence: "经销名单、合作公告和合同期限", core: false },
      { question: "客户换供应商要付出什么代价？", evidence: "迁移时间、认证要求和违约条款，实际更换过的客户", core: false },
      { question: "对手的弱点在哪里？能不能补上？", evidence: "客户投诉、退货、延期交付和人员流失的记录", core: false },
      { question: "我们做出动作后，对手可能怎样回应？", evidence: "对手以往面对降价和新品时的做法", core: false },
      { question: "哪些信号说明对手改变了方向？", evidence: "可以持续观察的指标和事件，写成项目里的条件", core: true },
      { question: "什么情况下应该应对？有哪些选择？", evidence: "每种选择的投入、时间和风险，对照不应对的结果", core: true }
    ] },
    { name: "产业研究", aim: "这个产业的利润会流向哪里？哪些公司受益？", questions: [
      { question: "产业的边界在哪里？哪些产品和公司算在内？", evidence: "行业分类和产品定义，写明没有算进去的部分", core: true },
      { question: "市场有多大？增长来自哪里？", evidence: "至少两个来源的规模数据，注明口径和年份，再自行估算一次", core: true },
      { question: "产业链上哪一环最赚钱？为什么？", evidence: "各环节代表公司的毛利率和集中度", core: true },
      { question: "供给和需求现在哪边紧？新产能什么时候投产？", evidence: "产能、利用率、库存、价格和在建项目", core: true },
      { question: "竞争在集中还是分散？", evidence: "前五名份额的变化，进入和退出的公司", core: true },
      { question: "新进入者和替代品的威胁有多大？", evidence: "进入所需的资金、许可和技术，替代品的价格与性能", core: false },
      { question: "上游和下游谁更能提价？", evidence: "原料与产品的价格走势，合同的调价条款", core: false },
      { question: "政策怎样影响需求、供给和准入？", evidence: "政策原文和生效日期，区分已生效与征求意见", core: false },
      { question: "现在处在周期的什么位置？以往哪些指标最先转向？", evidence: "覆盖几轮周期的价格、库存和资本开支", core: false },
      { question: "哪些公司会受益，哪些会受损？", evidence: "公司在各环节的收入占比和成本敏感度", core: true }
    ] },
    { name: "趋势研究", aim: "这个变化是真的吗？会走多远？", questions: [
      { question: "具体是什么在变？用哪个指标衡量？", evidence: "能持续获取的数据，注明起点和口径", core: true },
      { question: "是长期趋势、周期波动，还是一时热度？", evidence: "至少覆盖一轮周期的数据，对比讨论热度和实际使用", core: true },
      { question: "什么力量在推动？什么力量在阻碍？", evidence: "技术、成本、人口、政策和社会因素各自的证据", core: true },
      { question: "现在谁在用？普及到什么程度？", evidence: "渗透率、付费用户和重复使用情况", core: false },
      { question: "哪些影响大又不确定？", evidence: "把推动因素按重要程度和确定程度排列", core: true },
      { question: "最可能有哪几种走法？", evidence: "两到四种情景各自的前提和结果", core: false },
      { question: "谁受益，谁受损？影响先到哪个环节？", evidence: "各方的收入、成本或行为变化", core: false },
      { question: "历史上有没有相似的变化？这次哪里不同？", evidence: "以往案例的时间、条件和结局", core: false },
      { question: "大家已经相信了多少？", evidence: "融资额、报道数量和主流预测", core: false },
      { question: "什么信号说明它在加速、放缓或逆转？", evidence: "可以定期检查的指标、阈值和检查周期", core: true }
    ] },
    { name: "技术研究", aim: "这项技术能否走到大规模使用？还差什么？", questions: [
      { question: "要做成什么？不用术语，一句话说清楚。", evidence: "外行能听懂的目标，写明做成后能看到的结果", core: true },
      { question: "现在是怎么做的？局限在哪里？", evidence: "现有方案的性能、成本和用户的抱怨", core: true },
      { question: "新在哪里？凭什么认为能成功？", evidence: "与现有做法的关键差别，支持它的原理和实验结果", core: true },
      { question: "谁会在乎？做成了会带来什么改变？", evidence: "目标用户、愿意付的价格和可能的市场规模", core: true },
      { question: "有哪些风险？最没有把握的是哪一部分？", evidence: "拆开整个系统，标出新的技术和新的用法", core: true },
      { question: "要花多少钱？", evidence: "到量产前的研发和设备投入，已有资金能撑多久", core: true },
      { question: "要花多长时间？", evidence: "各阶段的时间表，与同类技术实际用时对比", core: true },
      { question: "中期和最终用什么检验成败？", evidence: "里程碑日期和事先写好的合格标准", core: true },
      { question: "成熟到哪一步：实验室、样机、试点还是量产？", evidence: "测试报告和实际部署，论文与演示分开算", core: false },
      { question: "性能是在什么条件下测出来的？离真实使用有多远？", evidence: "测试环境、样本量和第三方复现结果", core: false },
      { question: "单位成本要降到多少才有人用？靠什么降下来？", evidence: "当前成本构成和规模假设", core: false },
      { question: "和其他技术路线相比，优势能保持多久？", evidence: "相同条件下的性能、成本和进度对比", core: false },
      { question: "到量产还缺什么？要过哪些标准或监管门槛？", evidence: "良率、设备、供应链、标准原文和审批流程", core: false },
      { question: "专利和关键人才在谁手里？有没有侵权风险？", evidence: "专利检索、许可协议和团队背景", core: false }
    ] },
    { name: "策略研究", aim: "这个策略为什么有效？什么时候该停用？", questions: [
      { question: "目标是什么？能承受多大代价？", evidence: "目标数值、完成期限、投入上限和可以接受的损失", core: true },
      { question: "为什么会有效？靠的是什么优势？", evidence: "看数据之前写下的理由和因果关系", core: true },
      { question: "具体怎么做？什么情况下加大、减少或停止投入？", evidence: "写到别人能照着做，不留临时判断", core: true },
      { question: "过去的检验可信吗？一共试过多少个版本？", evidence: "全部尝试的记录、数据来源和换一批数据后的结果", core: true },
      { question: "扣掉全部成本，还剩多少？", evidence: "人力、资金、时间和税费", core: false },
      { question: "在哪些环境里会失效？", evidence: "分阶段的表现，效果最差的时期和持续时间", core: false },
      { question: "和什么比较？效果更好是不是只因为冒了更大的风险？", evidence: "不采用这个策略时的结果，两者的波动和损失", core: false },
      { question: "规模变大或别人也这样做以后会怎样？", evidence: "不同规模下的效果，同类做法的数量", core: false },
      { question: "资源、税务和法规上有什么限制？", evidence: "可以动用的资金和人员，合同与许可的限制", core: false },
      { question: "多久复核一次？出现什么情况就停用？", evidence: "复核日期、调整范围和停用阈值", core: true }
    ] },
    { name: "尽职调查", aim: "这项合作或交易该不该做？哪些问题要在签约前解决？", questions: [
      { question: "这项合作或交易要达到什么目的？不做或晚做会怎样？", evidence: "合作或交易方案，与「维持现状或暂缓」对照", core: true },
      { question: "公司归谁所有？谁是实际控制人？有没有代持或争议？", evidence: "工商登记、章程、历次出资和转让文件", core: true },
      { question: "收入和利润是否真实？能否持续？", evidence: "审计报告，抽查合同、发票、回款和银行流水", core: true },
      { question: "客户和供应商是否过于集中？", evidence: "前十名名单、合同期限和访谈记录", core: false },
      { question: "有哪些债务、担保、诉讼和没有入账的负债？", evidence: "征信报告、担保合同、诉讼查询和函证", core: true },
      { question: "关联交易和同业竞争有多少？价格公允吗？", evidence: "关联方清单和同类交易价格", core: false },
      { question: "核心技术和主要资产归公司所有吗？", evidence: "专利、商标、房产权属和许可协议", core: false },
      { question: "资质、税务、环保、用工和数据合规有没有缺口？", evidence: "许可证、完税证明、处罚记录和社保缴纳情况", core: false },
      { question: "关键人员是谁？离开后业务还能运转吗？", evidence: "劳动合同、竞业限制和激励安排", core: false },
      { question: "不看别人的估计，自己从头算一次：市场有多大，能拿到多少？", evidence: "客户数量、每家愿意付的价格和可能的占有率，逐项写明来源，再和公开数字对照", core: false },
      { question: "报价依据什么假设？最坏会损失多少？", evidence: "财务模型、可比交易和压力情景", core: true },
      { question: "签约后怎么管理？怎么退出？", evidence: "协议里的管理权、决策权和退出条款", core: false },
      { question: "哪些问题必须在签约前解决？", evidence: "列成交割条件，在待办里勾选阻断决议", core: true }
    ] }
  ];
  // Offered when a project is made. Any other name can be typed.
  const topics = templates.map(item => item.name);
  /** The name shown now for one that a project may have been saved with. */
  const topicName = name => name === "投资策略" ? "策略研究" : name;

  /** Questions of one topic to tick. The ones the project already has cannot be added again. */
  function questionList(name, existing) {
    const template = templates.find(item => item.name === name);
    if (!template) return "";
    return `<small>加入后是普通待办，可以修改、删除或设期限。</small>${template.questions.map((item, index) => {
      const added = existing.has(item.question);
      return `<label class="inv-flag"><input type="checkbox" data-question="${index}"${added ? " disabled" : ""}${added || item.core ? " checked" : ""}><span>${esc(item.question)}<br><small>${added ? "已在项目里" : "需要：" + esc(item.evidence)}</small></span></label>`;
    }).join("")}`;
  }

  /** The ticked questions as new to-dos, in the order of the template. */
  function picked(name) {
    const template = templates.find(item => item.name === name);
    if (!template) return [];
    return [...$("inv-form").querySelectorAll("[data-question]")].filter(box => box.checked && !box.disabled)
      .map(box => asked(template.questions[Number(box.dataset.question)]));
  }

  const asked = ({ question, evidence }) => ({ type: "task", id: newID("t"), base: 0, data: { question, evidence, owner: me(), blocking: false, state: "open" } });
  const coreQuestions = name => templates.find(item => item.name === name).questions.filter(item => item.core).map(asked);

  function addQuestions() {
    const existing = new Set(current("task").map(item => item.data.question)), own = topicName(project.info.data.topic);
    const first = topics.includes(own) ? own : topics[0];
    // Made once for each choice, so sending again after a lost answer adds nothing twice.
    let ready = null;
    dialog("从模板加入问题", `<label>研究类型${select("template", topics.map(name => [name, name]), first)}</label><div id="inv-picks">${questionList(first, existing)}</div>`, "加入", () => {
      ready ??= picked(input("template"));
      if (!ready.length) return done();
      perform(async () => {
        await send("write", { id: project.id, changes: ready });
        done(`已加入 ${ready.length} 个问题。`);
        await refresh();
      });
    });
    $("inv-form").addEventListener("change", event => {
      ready = null;
      if (event.target.name === "template") $("inv-picks").innerHTML = questionList(event.target.value, existing);
    });
  }

  /** The number of a company at the SEC is chosen on the Mac and stays as long as the company does. Without a code the name says which one that is. */
  const sameCompany = (before, after) => before.code || after.code ? (before.code ?? "").toUpperCase() === (after.code ?? "").toUpperCase() : before.name === after.name;

  function projectForm(existing) {
    const data = existing?.data ?? { timezone: Intl.DateTimeFormat().resolvedOptions().timeZone || "Asia/Shanghai" }, subject = data.subjects?.[0] ?? {};
    const cloud = host.capabilities().service === "cloud", settings = existing && project.analysis;
    dialog(existing ? "编辑项目信息" : "新建研究项目", `
      <label>研究类型<input name="topic" list="inv-topics" value="${esc(topicName(data.topic))}" maxlength="40" autocomplete="off" placeholder="从列表选择，或自己填写"></label>
      <datalist id="inv-topics">${topics.map(name => `<option value="${name}"></option>`).join("")}</datalist>
      ${existing ? "" : `<label>用途${select("kind", Object.entries(words.project), "security")}</label>
        <small>个人研究写研究日记。竞争与行业分析的日记写结论、依据和下一步。方案建议比较几个方案，最后录入决议。${cloud ? "项目只有你能看到。" : "个人研究只有你能看到。另外两种可以再邀请参与人。团队所有者在界面里看不到你的项目，但能接触服务器磁盘。"}</small>`}
      <label>名称<input name="name" value="${esc(data.name)}" required maxlength="120" autocomplete="off"></label>
      <label>研究问题<textarea name="question" rows="2" maxlength="1000">${esc(data.question)}</textarea></label>
      ${existing ? "" : '<div id="inv-picks"></div>'}
      <details class="inv-more"${existing ? " open" : ""}><summary>更多设置</summary>
      <fieldset><legend>研究对象</legend><div class="inv-inline">
        <label>公司或对象<input name="subject" value="${esc(subject.name)}" autocomplete="off"></label><label>市场<input name="market" value="${esc(subject.market)}" autocomplete="off"></label>
        <label>代码<input name="code" value="${esc(subject.code)}" autocomplete="off"></label><label>类别<input name="class" value="${esc(subject.class)}" autocomplete="off"></label>
        <label>币种<input name="currency" value="${esc(subject.currency)}" maxlength="3" autocomplete="off"></label></div>${subject.id ? "<small>改名后，属于这个对象的指标和设想跟着新名称。要换成另一家公司，请在「指标」页的「管理对象」里新增。</small>" : ""}</fieldset>
      <label>复核周期${select("cycle", [["", "不设定"], ...Object.entries(words.cycle)], data.cycle)}</label>
      <label>时区<input name="timezone" value="${esc(data.timezone)}" required autocomplete="off"></label>
      ${settings ? `<label class="inv-flag"><input type="checkbox" name="external"${data.external ? " checked" : ""}><span>允许调查查询外部公开数据<small>目前只有 SEC。调查在 Mac 上运行，每次查询都会在计划里列出，由你批准。</small></span></label>
        <label>保密词<textarea name="secrets" rows="2">${esc(data.secrets?.join("\n"))}</textarea><small>每行一个，例如项目代号。外部查询里出现这些词就不会发出。</small></label>` : ""}</details>`, existing ? "保存" : "新建", () => {
      const next = { ...data, name: input("name"), timezone: input("timezone") };
      for (const name of ["topic", "question", "cycle"]) if (input(name)) next[name] = input(name); else delete next[name];
      const target = Object.fromEntries([["name", "subject"], ["market", "market"], ["code", "code"], ["class", "class"], ["currency", "currency"]]
        .map(([name, control]) => [name, input(control)]).filter(([, value]) => value));
      if (subject.cik && target.name && sameCompany(subject, target)) target.cik = subject.cik;
      // Its metrics belong to the number, so they stay with it under another name.
      if (target.name) for (const name of ["id", "standing"]) if (subject[name]) target[name] = subject[name];
      if (settings) {
        const secrets = [...new Set(input("secrets").split("\n").map(item => item.trim()).filter(Boolean))];
        if (field("external").checked) next.external = true; else delete next.external;
        if (secrets.length) next.secrets = secrets; else delete next.secrets;
      }
      const rest = data.subjects?.slice(1) ?? [];
      if (target.name) next.subjects = [target, ...rest]; else if (rest.length) next.subjects = rest; else delete next.subjects;
      perform(async () => {
        if (existing) {
          await send("project_save", { id: project.id, rev: existing.seq, data: next });
          done("已保存。");
          return refresh();
        }
        const chosen = picked(next.topic);
        const created = await send("create", { kind: input("kind"), data: next });
        done();
        // The project exists by now, so a failure here must not look as if it did not.
        if (chosen.length) await send("write", { id: created.id, changes: chosen }).catch(problem => {
          if (problem.status === 401) throw problem;
          notify("项目已建好，但问题没有加入。可以在「判断与证据」的待办里从模板加入。", true);
        });
        await open(created.id);
      }, async problem => {
        if (!existing || problem.message !== "revision_conflict") return "";
        await refresh();
        existing = project.info;
        return `项目信息刚在别处改过，现在的名称是「${existing.data.name}」。再次保存会用你的内容覆盖它。`;
      });
    });
    if (!existing) field("topic").addEventListener("input", event => {
      const name = event.target.value.trim();
      if (topics.includes(name)) field("kind").value = usual[name] ?? "security";
      const list = questionList(name, new Set());
      $("inv-picks").innerHTML = list && `<fieldset><legend>先查清哪些问题</legend><small>例如，整个项目要回答：${esc(templates.find(item => item.name === name).aim)}</small>${list}</fieldset>`;
    });
  }

  // Quoting

  const purposes = { thesis: "支持或反驳一个判断", condition: "作为一个条件的证据", observation: "佐证一个数值", task: "回答一个待办", promise: "核对一条管理层承诺", background: "只作背景材料" };

  /** From a paragraph in the reader. Freezes the version on screen, then links it in the same write. */
  /** `begin` leaves the page the passage comes from, once there is a project to put it in. It says false when that page has gone. */
  async function capture({ kind, id, rev, title, section, paragraph, text }, begin, resume) {
    if (!available()) return;
    let projects;
    await perform(async () => {
      projects = (await post("investment_list", {})).items.filter(item => item.access !== "read" && !item.readonly);
    });
    if (!projects) return;
    if (!projects.length) return notify("还没有可以编辑的研究项目。请先在「研究项目」里新建。", true);
    const choose = async projectID => {
      const next = await read(projectID);
      if (!back && !begin()) return;
      close();
      project = next;
      back = resume;
      quoteForm({ source: { kind, id, rev } }, { section, paragraph }, title, text, projects);
    };
    await perform(() => choose(projects.find(item => item.id === lastUsed)?.id ?? projects[0].id));
    captureChoice = choose;
  }
  let lastUsed = "", captureChoice = null, back = null;

  function quoteForm(origin, position, title, text, projects = null, preset = "") {
    const resource = origin.source && `${origin.source.kind}:${origin.source.id}`;
    const known = origin.material ?? project.materials.find(item => !item.withdrawn && item.resource === resource && item.original === "same")?.id;
    const older = !known && resource && project.materials.some(item => !item.withdrawn && item.resource === resource);
    const targets = Object.keys(purposes).filter(type => type === "background" || current(type).length || type === "observation" && current("metric").length);
    const choices = type => current(type).filter(item => type !== "task" || item.data.state === "open").map(item => [item.id, label(key(item))]);
    const [presetType, presetID] = preset.split(":");
    dialog("加入研究项目", `
      ${projects ? `<label>项目<select name="project" id="inv-project">${projects.map(item => `<option value="${esc(item.id)}"${item.id === project.id ? " selected" : ""}>${esc(item.data.name)}</option>`).join("")}</select></label>` : ""}
      <blockquote class="review-quote">${esc(text)}</blockquote><p class="muted">${esc(title)} · ${esc(positionText(position))}</p>
      <label>用途${select("purpose", targets.map(type => [type, purposes[type]]), presetType || targets[0])}</label>
      ${["thesis", "condition", "observation", "task", "promise"].map(type => `<label data-purpose="${type}">${types[type]}<select name="target-${type}">${type === "observation" ? '<option value="">录入新的数值</option>' : ""}${choices(type).map(([id, name]) =>
        `<option value="${esc(id)}"${id === presetID ? " selected" : ""}>${esc(name)}</option>`).join("")}</select></label>`).join("")}
      <div data-purpose="observation" id="inv-figure">${["metric", "period", "value"].map(name => control(forms.observation.find(entry => entry[0] === name), starting("observation"))).join("")}
        <label class="inv-flag"><input type="checkbox" name="confirmed"><span>已核对原文，确认无误</span></label></div>
      <label data-purpose="thesis condition">关系${select("relation", Object.entries(words.relation), "supports")}</label>
      <div data-purpose="condition">${["subject", "verdict"].map(name => control(forms.evidence.find(entry => entry[0] === name), {})).join("")}</div>
      <label data-purpose="task">关闭说明<textarea name="closing" rows="2"></textarea><small>填写后同时关闭这条待办</small></label>
      <div data-purpose="thesis condition observation task promise">${control(forms.evidence[0], { nature: "disclosed" })}${analysis.paired() ? control(forms.evidence.find(entry => entry[0] === "informant"), {}) : ""}</div>
      ${known ? '<p class="muted">这一版已经在项目里，会直接引用。</p>' : `<p>第一次放入时，会在项目里保存一份当前版本的正文。以后原文改动或删除，引用仍显示这一版。${esc(consent(project.info))}</p>
        ${older ? '<p class="warning">项目里有这份资料较早的版本。这次会作为另一份材料放入，原来的引用不变。</p>' : ""}${permissions(defaultModel(project.info), false)}`}`, "加入", () => {
      const purpose = input("purpose"), changes = [], materialID = known ?? newID("m");
      const payload = { id: project.id };
      if (!known) payload.material = { id: materialID, ...origin, model: input("model"), export: Boolean(field("export")?.checked), ...reviews.viewers() };
      if (purpose !== "background") {
        let target = input("target-" + purpose);
        const evidence = { material: materialID, position, nature: input("nature") };
        if (purpose === "condition") for (const name of ["subject", "verdict"]) if (input(name)) evidence[name] = input(name);
        if (input("informant")) evidence.informant = input("informant");
        const evidenceID = newID("e");
        changes.push({ type: "evidence", id: evidenceID, base: 0, data: evidence });
        if (purpose === "observation" && !target) {
          target = newID("o");
          const fields = forms.observation.filter(entry => ["metric", "period", "value", "confirmed"].includes(entry[0]));
          changes.push({ type: "observation", id: target, base: 0, data: collect("observation", { kind: "actual" }, fields) });
        }
        if (purpose === "task" && input("closing")) {
          const task = record("task", target);
          changes.push({ type: "task", id: target, base: task.rev, data: { ...task.data, state: "closed", closing: input("closing") } });
        }
        if (!target) return notify("请选择要关联的内容。", true);
        changes.push({ type: "link", id: newID("l"), base: 0, data: { evidence: evidenceID, target: { type: purpose, id: target },
          relation: ["thesis", "condition"].includes(purpose) ? input("relation") : "supports" } });
      }
      if (changes.length) payload.changes = changes;
      if (!changes.length && known) return done("这份材料已经在项目里。");
      // The numbers above are new on every attempt, so a retry repeats the stored attempt instead.
      const attempt = form.attempt?.content === signature() ? form.attempt : { content: signature(), data: payload };
      form.attempt = attempt;
      perform(async () => {
        await send("write", attempt.data);
        lastUsed = project.id;
        const message = `已加入「${project.info.data.name}」。`;
        if (back) return leave(message, project.id);
        done(message);
        await refresh();
      });
    });
    const signature = () => JSON.stringify([...$("inv-form").querySelectorAll("input, select, textarea")].map(item => item.type === "checkbox" ? item.checked : item.value));
    const show = () => {
      const purpose = input("purpose");
      for (const block of $("inv-form").querySelectorAll("[data-purpose]")) block.hidden = !block.dataset.purpose.split(" ").includes(purpose);
      if (purpose === "observation") $("inv-figure").hidden = Boolean(input("target-observation"));
    };
    $("inv-form").addEventListener("change", event => {
      if (event.target.name === "project") return perform(() => captureChoice(event.target.value));
      show();
    });
    show();
  }

  /** From a record in the project. Offers the paragraphs of its frozen materials, and asks before anything else. */
  function pickEvidence(target) {
    const items = project.materials.filter(item => !item.withdrawn && item.readable !== false);
    if (!items.length) return notify("项目里还没有材料。请先在资料里选一段加入，或手工录入一段摘录。", true);
    modal("选择材料", `<p>选择一份材料，再选其中一段。</p><div class="reading-list">${items.map(item => `<div class="row"><div class="title">${esc(item.title)}</div>${button("选择段落", "inv-pick", `${item.id}|${target}`)}</div>`).join("")}</div>`);
  }

  function blocks(text, kind) {
    return kind === "pdf" ? text.body.split("\f").map((content, index) => ({ position: { page: index + 1 }, content }))
      : ["body", "summary"].flatMap(section => host.paragraphs(text[section]).map((content, index) => ({ position: { section, paragraph: index }, content })));
  }

  function showMaterial(id, { evidence = null, target = null } = {}) {
    perform(async () => {
      const text = await post("investment_material_read", { id: project.id, material: id });
      const item = project.materials.find(entry => entry.id === id), at = evidence?.data.position;
      const quoted = position => at && (at.page ? position.page === at.page : position.section === at.section && position.paragraph >= at.paragraph && position.paragraph <= (at.through ?? at.paragraph));
      const state = { same: "原文与放入时一致", changed: "原文已更新。这里显示放入时的版本。", missing: "原文已移动或删除。这里显示放入时的版本。" };
      const items = blocks(text, item.kind);
      modal(item.title, `<div class="reader-shell"><p class="muted">${esc([item.kind === "manual" ? "手工摘录，尚未核对原文" : state[item.original] ?? "放入项目时的版本", item.published && "发布于 " + item.published, "放入于 " + day(item.added, zone())].filter(Boolean).join(" · "))}</p>
        ${item.origin ? `<p>${host.link(item.origin, "打开原始链接")}</p>` : ""}
        <div id="reader-scroll" tabindex="0" role="region" aria-label="材料正文">${items.map(({ position, content }, index) => `<div class="inv-passage${quoted(position) ? " review-focus" : ""}">
          ${position.page ? `<small>第 ${position.page} 页</small>` : ""}<p class="reader-text">${esc(content)}</p>
          ${target !== null || editable() ? button("引用这一段", "inv-cite", String(index), "inv-small") : ""}</div>`).join("")}</div></div>`);
      reading = { item, items, target: target ?? "" };
      $("dialog").querySelector(".review-focus")?.scrollIntoView?.({ block: "center" });
    });
  }
  let reading = null;

  /** Shows a source below the button, so that opening it never discards what is being written. */
  function quoteInside(id) {
    const { data } = record("evidence", id), place = $("inv-form").querySelector(`[data-action="inv-quote"][data-value="${id}"]`);
    perform(async () => {
      const text = await post("investment_material_read", { id: project.id, material: data.material });
      const { page, section, paragraph, through } = data.position;
      const quoted = blocks(text, page ? "pdf" : "").filter(({ position }) => page ? position.page === page
        : position.section === section && position.paragraph >= paragraph && position.paragraph <= (through ?? paragraph));
      place.disabled = true;
      place.insertAdjacentHTML("afterend", `<blockquote class="review-quote">${esc(quoted.map(item => item.content).join("\n\n"))}</blockquote>`);
    });
  }

  // Other dialogs

  function manual() {
    dialog("手工录入材料", `<label>标题<input name="title" required maxlength="300" autocomplete="off"></label>
      <label>摘录<textarea name="text" rows="6" required></textarea></label><label>出处链接<input name="origin" type="url" autocomplete="off"></label>
      <label>发布日期<input type="date" name="published"></label>${categoryControl("")}<p>会标明「手工摘录，尚未核对原文」。${esc(consent(project.info))}</p>${permissions(defaultModel(project.info), false)}`, "加入", () => {
      form.id ??= newID("m");
      const material = { id: form.id, kind: "manual", title: input("title"), text: field("text").value, origin: input("origin"), published: input("published"),
        model: input("model"), export: Boolean(field("export").checked), ...chosenCategory(), ...reviews.viewers() };
      perform(async () => { await send("material_add", { id: project.id, material }); done("已加入。"); await refresh(); });
    });
  }

  function permission(id) {
    const item = project.materials.find(entry => entry.id === id);
    dialog(canCategorize() ? "材料分类与授权" : "材料授权", `<p>${esc(item.title)}</p>${categoryControl(item.category)}${permissions(item.model, item.export, item.viewers)}<small>一次用到多份材料时，按最严的一档执行。</small>`, "保存", () => perform(async () => {
      await send("material_save", { id: project.id, material: id, model: input("model"), export: field("export").checked, ...chosenCategory(), ...reviews.viewers() });
      done("已保存。");
      await refresh();
    }));
  }

  function showExcerpt(id) {
    const evidence = record("evidence", id), item = material(evidence.data.material);
    modal("摘录", `<h3>${esc(item.title)}</h3><p class="muted">${esc([item.published && "发布于 " + item.published, positionText(evidence.data.position), `原文于 ${day(item.withdrawn, zone())} 撤回，只保留这一段`].filter(Boolean).join(" · "))}</p>
      <p class="reader-text">${esc(excerpt(evidence))}</p>${evidence.data.note ? `<p class="muted">说明：${esc(evidence.data.note)}</p>` : ""}`);
  }

  function withdraw(id) {
    const item = project.materials.find(entry => entry.id === id);
    perform(async () => {
      const effect = await send("material_withdraw", { id: project.id, material: id }), passages = Object.values(effect.excerpts ?? {});
      dialog("撤回材料", `<p>撤回「${esc(item.title)}」后，项目里保存的正文会删除，无法恢复。${effect.reports ? `${effect.reports} 份引用它的报告也不能再打开。` : ""}</p>
        <p>引用的数值会保留，照常参与计算和导出，出处注明「原文已撤回」。其中 ${effect.observations} 个没有其他可打开的出处。人写的判断、理由和决议也保留。</p>
        ${effect.evidence || effect.derived ? `<label class="inv-flag"><input type="checkbox" name="excerpts" checked><span>保留引用过的段落</span></label>
        <p class="muted">保留后仍可查看数值的上下文，不会发给模型。假设或条件写在别的段落时，请先把那一段也引用到这个数值上，再撤回。授权要求删除全部内容，或材料是误放的，请取消勾选。</p>
        ${effect.derived ? `<p class="muted">以前撤回的 ${effect.derived} 份报告引用了它，还留有摘录。取消勾选会一并删除。</p>` : ""}
        ${passages.map(text => `<blockquote class="review-quote">${esc(text)}</blockquote>`).join("")}
        ${passages.length < effect.evidence ? `<p class="muted">有 ${effect.evidence - passages.length} 条证据没有可以保留的段落，例如音视频，或合计超出长度上限。</p>` : ""}` : ""}
        <p>已导出的文件和服务器旧备份无法收回。</p>`, "撤回材料", () => perform(async () => {
        const keep = $("inv-form").querySelector('[name="excerpts"]')?.checked ?? true;
        await send("material_withdraw", { id: project.id, material: id, confirm: true, excerpts: keep });
        done("材料已撤回。");
        await refresh();
      }));
    });
  }

  function review(id) {
    const item = record("signal", id), condition = record("condition", item.data.condition), theses = current("thesis");
    const bases = new Map(theses.map(thesis => [thesis.id, thesis]));
    let conditionRev = condition.rev;
    const diary = newID("d");
    const chosen = item.data.result === "ready" ? "met" : theses.find(thesis => thesis.data.conditions?.includes(condition.id))?.id ?? theses[0]?.id ?? "diary";
    const options = [...(item.data.result === "ready" ? [["met", "确认条件已满足"]] : []), ...theses.map(thesis => [thesis.id, "复核判断：" + thesis.data.statement]),
      ...(project.info.kind !== "enterprise" ? [["diary", "只写一条研究日记"]] : [])];
    if (!options.length) return notify("项目里还没有判断。请先新增一条判断，再处理提醒。", true);
    dialog("处理提醒", `<h3>${esc(condition.data.text)}</h3><p class="muted">${esc(ruleText(condition))}</p>${windowRows(item)}
      ${item.data.result === "unverified" ? '<p class="warning">有一期数据还没有确认。可以先到「指标」里补录，数据齐全后会自动重新计算。</p>' : ""}
      <label>处理方式${select("way", options, chosen)}</label><label data-field="status">判断的状态${select("status", Object.entries(words.status), bases.get(chosen)?.data.status)}</label>
      <label>理由<textarea name="reason" rows="3" required></textarea><small>保留原判断也要写明理由。</small></label>
      <label data-field="next">下次复核日<input type="date" name="next" value="${esc(bases.get(chosen)?.data.nextReview)}"></label>`, "保存", () => {
      const way = input("way"), reason = input("reason"), next = input("next");
      const dated = data => { const copy = { ...data }; if (next) copy.nextReview = next; else delete copy.nextReview; return copy; };
      const change = way === "met" ? { type: "condition", id: condition.id, base: conditionRev, data: { ...record("condition", condition.id).data, met: true, metReason: reason } }
        : way === "diary" ? { type: "decision", id: diary, base: 0, data: dated({ kind: "diary", action: actions()[0], reason, date: project.today, signal: id }) }
          : { type: "thesis", id: way, base: bases.get(way).rev, data: dated({ ...bases.get(way).data, status: input("status"), reason, signal: id }) };
      perform(async () => { await send("write", { id: project.id, changes: [change] }); done("已保存。"); await refresh(); }, async problem => {
        if (problem.message !== "revision_conflict") return "";
        await refresh();
        conditionRev = record("condition", condition.id)?.rev ?? conditionRev;
        const latest = record("thesis", way);
        if (!latest) return "";
        bases.set(way, latest);
        return `这条判断现在是「${word("status", latest.data.status)}」${latest.data.reason ? "，理由：" + latest.data.reason : ""}。再次保存会在它之后写入你的版本，两版都留在历史里。`;
      });
    });
    const show = () => {
      const base = bases.get(input("way"));
      $("inv-form").querySelector('[data-field="status"]').hidden = !base;
      $("inv-form").querySelector('[data-field="next"]').hidden = input("way") === "met";
    };
    $("inv-form").addEventListener("change", event => {
      if (event.target.name === "way") {
        const base = bases.get(input("way"));
        if (base) field("status").value = base.data.status;
        field("next").value = base?.data.nextReview ?? "";
      }
      show();
    });
    show();
  }

  function track(id) {
    const existing = project.tracks.find(item => item.source === id);
    const sources = host.sources().filter(item => !project.tracks.some(known => known.source === item.id));
    if (!existing && !sources.length) return notify("没有可以添加的来源。请先在「管理来源」里订阅。", true);
    dialog(existing ? "修改关键词" : "跟踪来源", `${existing ? `<p>${esc(existing.name)}</p>` : `<label>私人订阅来源${select("source", sources.map(item => [item.id, item.name]), "")}</label>`}
      <label>关键词<textarea name="keywords" rows="3">${esc(existing?.keywords.join("\n"))}</textarea><small>每行一个，例如公司名和简称。留空则显示全部新条目。</small></label>
      <p>已有的条目作为起点，不算新变化。检查频率沿用这个来源的设置。${project.info.kind !== "security" && canInvite() ? "其他参与人能看到它的新条目标题和链接。" : ""}</p>`, "保存", () => {
      const keywords = [...new Set(input("keywords").split("\n").map(item => item.trim()).filter(Boolean))];
      perform(async () => { await post("investment_track", { id: project.id, source: existing?.source ?? input("source"), keywords, enabled: true }); done("已保存。"); await refresh(); });
    });
  }

  function membersForm() {
    perform(async () => {
      candidates = (await post("investment_members", { id: project.id })).candidates;
      const known = new Map(project.members.map(item => [item.member, item]));
      const all = [...project.members.filter(item => item.active).map(item => item.member), ...candidates.map(item => item.member).filter(id => !known.has(id))];
      let base = project.info.seq;
      dialog("参与人", `<p>参与人能看到项目的全部记录和材料，包括加入之前的。服务里没有成员姓名，请在这里注明是谁。</p>
        ${all.map(id => {
          const item = known.get(id) ?? { name: "", access: "", duties: [] };
          return `<fieldset data-person="${esc(id)}"><legend>${id === me() ? "我" : `成员 ${esc(id.slice(0, 8))}`}</legend><div class="inv-inline"><label>姓名<input data-part="name" value="${esc(item.name)}" maxlength="40" autocomplete="off"></label>
            <label>权限<select data-part="access">${[["", "不参与"], ...Object.entries(words.access)].map(([value, name]) => `<option value="${value}"${value === item.access ? " selected" : ""}>${name}</option>`).join("")}</select></label></div>
            <div class="inv-duties">${Object.entries(words.duty).map(([value, name]) => `<label class="inv-flag"><input type="checkbox" data-duty="${value}"${item.duties.includes(value) ? " checked" : ""}><span>${name}</span></label>`).join("")}</div></fieldset>`;
        }).join("")}<small>负责人只能有一位。决议只能由决议记录人录入，只读的参与人不能担任。</small>`, "保存", () => {
        const members = [...$("inv-form").querySelectorAll("[data-person]")].map(row => ({
          member: row.dataset.person, name: row.querySelector('[data-part="name"]').value.trim(), access: row.querySelector('[data-part="access"]').value,
          duties: [...row.querySelectorAll("[data-duty]")].filter(item => item.checked).map(item => item.dataset.duty)
        })).filter(item => item.access);
        if (members.filter(item => item.access === "lead").length !== 1) return notify("请指定一位负责人。", true);
        if (members.some(item => item.access === "read" && item.duties.includes("recorder"))) return notify("只读的参与人不能担任决议记录人。", true);
        perform(async () => { await send("members", { id: project.id, rev: base, members }); done("已保存。"); await refresh(); }, async problem => {
          if (problem.message !== "revision_conflict") return "";
          await refresh();
          base = project.info.seq;
          return `名单刚被改过，现在有 ${project.members.length} 人：${project.members.map(item => person(item.member)).join("、")}。再次保存会改为你选的名单。`;
        });
      });
    });
  }

  /** What two versions of a record say differently, field by field. */
  function differences(item, before) {
    const names = [...new Set([...Object.keys(before?.data ?? {}), ...Object.keys(item.data)])].filter(field => !["snapshot", "result", "device", "lease"].includes(field) && JSON.stringify(before?.data?.[field]) !== JSON.stringify(item.data[field]));
    return names.map(field => {
      const title = forms[item.type]?.find(entry => entry[0] === field)?.[1] || fieldNames[field] || field;
      if (hides(item, field)) return [field, `${title}：${item.type === "observation" ? reviews.withheld : reviews.gone()}`];
      const text = version => field === "proposal" && version.data[field] ? suggested(version.data[field], !readable(version.data.material)) : describe(item.type, field, version.data[field], version.data);
      const now = text(item), then = before?.data ? text(before) : now;
      return [field, `${title}：${then === now ? now : `${then} → ${now}`}`];
    });
  }

  function showHistory(name) {
    const items = name ? versions(...split(name)) : [...project.history.values()].flat().filter(item => item.type !== "link").sort((a, b) => a.seq - b.seq).slice(-200);
    modal(name ? "修改历史" : "项目修改历史", `<p class="muted">${name ? esc(label(name)) : `最近 ${items.length} 次修改。`}每一版都保留，不会被覆盖。</p>${items.toReversed().map(item => {
      const before = versions(item.type, item.id).findLast(old => old.rev < item.rev);
      const lines = !item.data ? ["已删除"] : item.type === "signal" ? [word("standing", item.data.standing)] : differences(item, before).map(([, line]) => line);
      return `<article class="inv-item"><p class="muted">第 ${item.rev} 版 · ${esc(person(item.author))} · ${esc(moment(item.at))}</p>${name ? "" : `<strong>${esc(types[item.type])}：${esc(label(key(item)))}</strong>`}
        ${lines.map(line => `<p>${esc(line)}</p>`).join("")}</article>`;
    }).join("")}`);
  }

  function snapshot(id) {
    const { records: kept, materials: files, subjects: named } = record("decision", id).data.snapshot;
    const frozen = (type, name) => versions(type, name).find(item => item.data && kept.some(entry => entry[0] === type && entry[1] === name && entry[2] === item.rev));
    const rows = kept.map(([type, name, rev]) => versions(type, name).find(item => item.rev === rev)).filter(item => item?.data && ["thesis", "condition", "observation", "task", "option", "tranche", "outlook"].includes(item.type));
    modal("当时的依据", `<p>保存这个决定时的版本。之后的修改不会改变这里的内容。</p>${["thesis", "condition", "observation", "task", "option", "tranche", "outlook"].map(type => {
      const items = rows.filter(item => item.type === type);
      return items.length ? `<h3>${types[type]}</h3><ul class="inv-brief">${items.map(item => {
        const latest = versions(type, item.id).at(-1), text = type === "observation" ? `${periodName(item.data.period)}　${label("metric:" + item.data.metric)}　${locked(item) ? reviews.withheld : figure(item)}` : type === "tranche" ? analysis.trancheLine(item, frozen) : type === "outlook" ? analysis.outlookLines(item, frozen, named).join("；") : item.data.statement ?? item.data.text ?? item.data.question ?? item.data.name;
        return `<li>${esc(text)}${type === "thesis" ? `（${word("status", item.data.status)}）` : ""}${latest.rev !== item.rev ? ' <span class="muted">后来改过</span>' : ""}</li>`;
      }).join("")}</ul>` : "";
    }).join("")}<h3>材料</h3><ul class="inv-brief">${files.map(([name]) => {
      const item = project.materials.find(entry => entry.id === name);
      return `<li>${esc(item?.title ?? reviews.unseen)}${item?.withdrawn ? "（已撤回）" : ""}</li>`;
    }).join("") || "<li>没有材料</li>"}</ul>`);
  }

  function choosePast() {
    dialog("查看过去某天", `<label>日期<input type="date" name="day" required max="${esc(project.today)}" value="${esc(past?.day ?? project.today)}"></label><small>显示项目时区那一天结束时的内容。</small>`, "查看", () => {
      const chosen = input("day");
      perform(async () => {
        const at = endOfDay(chosen, zone()), found = new Map();
        let after = 0, page;
        do {
          page = await post("investment_history", { id: project.id, at, after });
          for (const item of page.records) found.set(key(item), item);
          after = page.next;
        } while (after);
        past = { day: chosen, records: found, materials: page.materials, late: page.late };
        done();
        rerender();
      });
    });
  }

  /** The last second of a calendar day in the project's own time zone. */
  function endOfDay(text, name) {
    let low = Date.parse(text + "T00:00:00Z") / 1000 - 86400, high = low + 4 * 86400;
    while (high - low > 1) {
      const middle = Math.floor((low + high) / 2);
      if (day(middle, name) <= text) low = middle; else high = middle;
    }
    return low;
  }

  function exportProject() {
    perform(async () => {
      const plan = await post("investment_export", { id: project.id });
      dialog("导出项目", `<p>包含 ${plan.records} 条记录和 ${plan.materials} 份材料的正文。</p>
        ${plan.excluded.length ? `<p>不包含以下材料的正文：</p><ul class="inv-brief">${plan.excluded.map(item => `<li>${esc(item.title)}（${item.reason === "withdrawn" ? "已撤回" : "不允许导出"}）</li>`).join("")}</ul>` : ""}
        <p>导出后的文件不受项目权限控制，也无法收回。</p>`, "下载", () => perform(async () => {
        const result = await post("investment_export", { id: project.id, confirm: true });
        host.download(Uint8Array.from(atob(result.zipBase64), char => char.charCodeAt(0)), result.filename);
        done("已生成导出文件。");
      }));
    });
  }

  function remove(name) {
    const [type, id] = split(name), item = record(type, id);
    // A link has no meaning without its evidence, so both go together.
    const links = type === "evidence" ? current("link").filter(link => link.data.evidence === id) : [];
    dialog(`删除${types[type]}`, `<p>${esc(label(name))}</p><p>删除后不再显示和参与计算，历史里仍能看到。</p>`, "删除", () => perform(async () => {
      await send("write", { id: project.id, changes: [...links, item].map(entry => ({ type: entry.type, id: entry.id, base: entry.rev, data: null })) });
      done("已删除。");
      await refresh();
    }));
  }

  const split = name => [name.slice(0, name.indexOf(":")), name.slice(name.indexOf(":") + 1)];

  function mark(change, message) {
    perform(async () => {
      const { id } = project;
      project.mark = await post("investment_mark", { id, ...change });
      rerender();
      if (message) notify(message);
    });
  }

  function act(action, value) {
    if (!action.startsWith("inv-")) return false;
    if (sending || !available()) return true;
    if (["inv-tab", "inv-open", "inv-list"].includes(action)) notify();
    const [head, tail = ""] = value.split("|");
    const tomorrow = () => new Date(Date.parse(project.today + "T00:00:00Z") + 86400000).toISOString().slice(0, 10);
    ({
      "inv-list": () => { close(); loadList(); },
      "inv-open": () => { host.show(); open(value); },
      "inv-create": () => projectForm(null),
      "inv-info": () => projectForm(project.info),
      "inv-category": () => {
        category = value === "all" ? null : value;
        rerender();
        [...$("main-list").querySelectorAll('[data-action="inv-category"]')].find(item => item.dataset.value === value)?.focus();
      },
      "inv-tab": () => { tab = value; rerender(); [...$("main-list").querySelectorAll('[data-action="inv-tab"]')].find(item => item.dataset.value === value)?.focus(); },
      "inv-new": () => {
        const [kind, about] = tail.split(":");
        const titles = { diary: "写研究日记", resolution: "录入决议", correction: "更正决策", outcome: "记录后来的结果" };
        edit(head, null, kind ? { kind, ...(about ? { about } : {}), ...(kind === "diary" ? { action: actions()[0] } : kind === "resolution" ? { conclusion: "deferred" } : {}) } : {}, titles[kind] ?? "");
      },
      "inv-edit": () => { const [type, id] = split(value); if (type === "report") return notify("报告在 Mac 上修改。", true); type === "calculation" ? analysis.calculationForm(record(type, id)) : edit(type, record(type, id)); },
      "inv-delete": () => remove(value),
      "inv-history": () => showHistory(value),
      "inv-evidence": () => pickEvidence(value),
      "inv-pick": () => showMaterial(head, { target: tail }),
      "inv-cite": () => {
        const { item, items, target } = reading, { position, content } = items[Number(value)];
        quoteForm({ material: item.id }, position, item.title, content, null, target);
      },
      "inv-quote": () => {
        if (form) return quoteInside(value);
        const evidence = record("evidence", value); showMaterial(evidence.data.material, { evidence });
      },
      "inv-excerpt": () => showExcerpt(value),
      "inv-material": () => showMaterial(value),
      "inv-manual": manual,
      "inv-questions": addQuestions,
      "inv-permission": () => permission(value),
      "inv-withdraw": () => withdraw(value),
      "inv-review": () => review(value),
      "inv-snapshot": () => snapshot(value),
      "inv-members": membersForm,
      "inv-track": () => track(value),
      "inv-untrack": () => perform(async () => { await post("investment_track", { id: project.id, source: value, keywords: [], enabled: false }); await refresh(); notify("已停止跟踪。"); }),
      "inv-past": choosePast,
      "inv-now": () => { past = null; rerender(); },
      "inv-export": exportProject,
      "inv-archive": () => perform(async () => {
        const state = project.info.state === "active" ? "archived" : "active";
        await send("project_save", { id: project.id, rev: project.info.seq, state });
        await refresh();
        notify(state === "archived" ? "项目已归档。" : "项目已恢复。");
      }),
      "inv-seen": () => mark({ seen: project.info.rev }),
      "inv-confirm": () => mark({ confirmed: project.info.rev }, "已确认本期。之后的变化从现在算起。"),
      "inv-hide": () => mark({ hide: { key: value, until: tomorrow() } }, "已推迟到明天。"),
      "inv-assign": () => assign(value),
      "inv-cancel": () => {
        if (form?.dirty && !window.confirm("有未保存的内容。仍要关闭？")) return;
        done();
      }
    })[action]?.();
    (analysis.actions[action] ?? reviews.actions[action])?.(value);
    return true;
  }

  // Today and profile

  async function loadToday() {
    if (!available()) return;
    const active = ticket;
    try {
      const items = [];
      let after = "";
      do {
        const page = await post("investment_today", { after });
        items.push(...page.items);
        after = page.next;
      } while (after);
      if (active !== ticket) return;
      agenda = items;
      rerender();
    } catch {
      // Today still works without this block. The project page reports the problem.
    }
  }

  function renderToday() {
    if (!available()) return "";
    const rank = item => item.signals.length ? 0 : item.due.length ? 1 : item.gaps.length ? 2 : item.matched ? 3 : 4;
    const rows = agenda.filter(item => rank(item) < 4).sort((a, b) => rank(a) - rank(b));
    if (!rows.length) return "";
    return `<section class="bucket reading-list" aria-label="研究复核"><h2>研究复核</h2>${rows.map(item => {
      const parts = [];
      if (item.signals.length) parts.push(`${word("result", item.signals[0].result)}：${item.signals[0].text}${item.signals.length > 1 ? `，另有 ${item.signals.length - 1} 条提醒` : ""}`);
      if (item.due.length) parts.push(item.due.length === 1 ? `到期：${item.due[0].label}` : `${item.due.length} 项到期`);
      if (item.gaps.length) parts.push(`${item.gaps[0].name}${word("gap", item.gaps[0].gap)}`);
      if (item.matched) parts.push(`来源有 ${item.matched} 条新内容${item.other ? `，另有 ${item.other} 条未包含关键词` : ""}`);
      return `<div class="row"><div class="title"><h3>${esc(item.name)}</h3><small>${esc(parts.join("　·　"))}</small></div>${button("打开", "inv-open", item.id)}</div>`;
    }).join("")}</section>`;
  }

  const ownsTeam = () => available() && canInvite() && host.capabilities().role === "owner";
  async function loadOrphans() {
    if (!ownsTeam()) return;
    const active = ticket;
    try {
      const { items } = await post("investment_orphans");
      if (active === ticket) { orphans = items; rerender(); }
    } catch { /* The rest of the profile page doesn't depend on this. */ }
  }

  function renderOrphans() {
    if (!ownsTeam() || !orphans.length) return "";
    return `<section class="profile-section"><h3>缺少负责人的研究项目</h3><p>有 ${orphans.length} 个项目的负责人已离开。为保护内容，这里不显示项目名称。</p>
      ${orphans.map(item => `<div class="row"><div class="title">项目 ${esc(item.project.slice(0, 8))}<br><small>${item.participants.length} 位参与人</small></div>${item.participants.length ? button("指定负责人", "inv-assign", item.project) : ""}</div>`).join("")}</section>`;
  }

  function assign(id) {
    const item = orphans.find(entry => entry.project === id);
    dialog("指定负责人", `<label>从现有参与人中选择${select("lead", item.participants.map(member => [member, member === me() ? "我" : "成员 " + member.slice(0, 8)]), "")}</label>`, "指定", () => perform(async () => {
      await post("investment_orphans", { project: id, lead: input("lead") });
      done("已指定负责人。");
      await loadOrphans();
    }));
  }

  const reviews = globalThis.createInvestmentReviews({
    $, esc, button, select, field, input, heading, nothing, chip, add, word, words, types, fieldNames, reasons, forms, newID, record, current, versions, person, label, key,
    editable, periodName, positionText, moment, readable, quoteLink, perform, send, post, done, refresh, dialog, modal, notify, edit, differences, showMaterial, download: host.download, fileStem: host.fileStem, me, day: time => day(time, zone()),
    capabilities: host.capabilities, figures: item => analysis.figures(item), outlookLines: (...given) => analysis.outlookLines(...given), trancheLine: (...given) => analysis.trancheLine(...given), project: () => project, past: () => past
  });
  const analysis = globalThis.createInvestmentAnalysis({
    gone: reviews.gone, withheld: reviews.withheld, capabilities: host.capabilities, material, sameCompany,
    $, esc, button, select, control, field, input, heading, nothing, chip, menu, add, word, words, types, fieldNames, reasons, forms, requiredChoices,
    newID, record, current, versions, sealed, person, amount, figure, label, key, editable, periodName, positionText, moment, evidenceList, readable, locked, perform, send, post, done,
    refresh, dialog, modal, notify, collect, edit, showMaterial, coreQuestions, loadList, link: host.link, offline: host.offline, project: () => project, past: () => past, list: () => list
  });

  return {
    templates, available, act, render, reset, poll, capture, loadList, loadToday, renderToday, loadOrphans, renderOrphans,
    dirty: () => Boolean(form?.dirty && $("dialog").open),
    enter: () => { notify(); if (project) return rerender(); loadList(); },
    closed: () => { form = reading = back = null; if (!host.showing()) close(); }
  };
};
