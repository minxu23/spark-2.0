const $ = id => document.getElementById(id);
const esc = value => String(value ?? "").replace(/[&<>"']/g, char => ({
  "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
})[char]);
const states = {
  new: "新增", backlog: "往期", unknown: "待判定", failed: "失败",
  ignored: "已忽略", collected: "已收录", processing: "处理中"
};
const runnable = new Set(["new", "backlog", "unknown", "failed"]);
const kindName = kind => ({ info: "信息", podcast: "播客", meeting: "会议" })[kind] ?? kind;
// A meeting is a podcast whose talks belong together.
const sourceKind = source => source.meeting ? "meeting" : source.kind;
const asKind = kind => kind === "meeting" ? { kind: "podcast", meeting: true } : { kind };
const serviceName = service => ({ team: "Team · 团队服务", cloud: "Cloud · 云端服务" })[service] ?? "订阅服务";
const executionLocations = new Map([["team", "Team · 团队服务"], ["cloud", "Cloud · 云端服务"], ["local", "本机"]]);
const waitReasons = new Map([
  ["queued", "等待队列处理"], ["paused", "任务已暂停"], ["relay", "等待 Mac 代取字幕"], ["relay_offline", "代取的 Mac 不在线，等它连上"], ["worker_disabled", "执行器未启用"],
  ["pause_requested", "等待暂停任务"], ["quota_exhausted", "任务额度已用完"], ["stage_failed", "处理失败"],
  ["storage_limit", "存储空间已满"], ["model_unavailable", "整理模型不可用"], ["model_key", "模型密钥无效"],
  ["model_credit", "模型账户余额不足"], ["model_limited", "模型服务限流"], ["model_refused", "模型服务拒绝了请求"],
  ["model_answer", "模型的回答不合格"], ["model_down", "模型服务连不上"], ["model_slow", "模型太久没有答完"], ["call_limit", "模型请求已到确认的次数"], ["cancel_requested", "等待取消任务"]
]);
const taskStates = {
  queued: "排队中", running: "处理中", done: "已完成", failed: "失败",
  pausing: "正在暂停", paused: "已暂停", cancelling: "正在取消", cancelled: "已取消"
};
const taskState = state => taskStates[state] ?? state;
const taskStage = stage => ({ collect: "采集", summarize: "整理" })[stage] ?? "";
const date = time => time > 0 ? new Date(time * 1000).toLocaleString("zh-CN") : "尚未检查";
const button = (label, action, value = "", className = "", disabled = false) =>
  `<button type="button" data-action="${action}" data-value="${esc(value)}" class="${className}" ${disabled ? "disabled" : ""}>${esc(label)}</button>`;
const option = (value, name) => `<option value="${esc(value)}">${esc(name)}</option>`;

let capabilities = null;
let research = null;
let access = null;
let exact = null;
let shelf = null;
let editor = null;
let answers = null;
let lookback = null;
let comfort = null;
const readingViews = new Set(["today", "shelf", "review", "brief", "browse", "lookback"]);
const workbenchViews = new Map([["inbox", "待处理"], ["overview", "工作概览"], ["sources", "管理来源"],
  ["jobs", "任务中心"], ["results", "成果"], ["research", "研究项目"], ["members", "成员管理"]]);
// A guest has no private space, only the articles that others shared with this account.
const isGuest = () => capabilities?.role === "guest";
const guestViews = new Set(["shelf", "profile"]);
const canOpenView = name => isGuest() && !guestViews.has(name) ? false :
  name === "sources" ? canManage : name === "research" ? Boolean(research?.available()) : name === "members" ? access.manages() : name === "trash" ? editor.available() :
  name === "lookback" && !lookback.available() ? false : name === "browse" && !shelf.canBrowse() ? false :
  !readingViews.has(name) || capabilities?.reading === true;
const mainView = name => name === "brief" ? "today" : name === "browse" ? "shelf" : name === "review" && lookback.available() ? "lookback" : publicViews.has(name) ? "shelf" : workbenchViews.has(name) ? "profile" : name;
const currentTab = () => $("workbench-navigation").querySelector('[aria-current="page"]') ?? $("navigation").querySelector('[aria-current="page"]');
// Either nothing costs anything, or a member asks the own model with the own key.
const ownModel = terms => terms?.paidModel === true && terms.payer === "member" && typeof terms.model === "string" && terms.model !== "";
const localTerms = terms => (terms?.paidModel === false || ownModel(terms)) && terms.modelCost === 0 &&
  terms.audioUploadBytes === 0 && terms.result === "private";

const formalSourceCount = () => inbox.sources.filter(source => !source.id.startsWith("single-")).length;

const noDevices = { items: [], requests: [], loading: false, error: "" };
let pairedDevices = noDevices;
let pairingTicket = null;
let recentReading = { items: [], loading: false, error: "" };
const hasMainMemberIdentity = caps => caps?.version === 1 && caps.paired === false &&
  ["team", "cloud"].includes(caps.service) && ["owner", "member"].includes(caps.role) &&
  [caps.workspace, caps.member].every(id => typeof id === "string" && id.trim());
const hasContinuity = feature => capabilities?.reading === true && hasMainMemberIdentity(capabilities) &&
  capabilities.continuity?.version === 1 && capabilities.continuity[feature] === true;
const canUseRecentContinuity = () => hasContinuity("recent");

// A ticket either carries a link to scan, or, from a service that predates it, only the code.
function renderPairingTicket(ticket) {
  const until = `有效期至 ${esc(date(ticket.expires))}`;
  if (!ticket.link) return `<div class="pairing-ticket" role="status">
      <p><strong>一次性配对码</strong>（${until}）</p>
      <p><code id="pairing-code">${esc(ticket.pairing)}</code></p>
      <p class="muted">5 分钟内一次有效，关闭或断开后清空，请勿转发或截图留存。</p>
      <div class="actions">
        ${button("复制配对码", "copy-pairing")}
        ${button("隐藏配对码", "clear-pairing")}
      </div>
    </div>`;
  // The fingerprint cannot be checked by hand, so typing is offered only for a public certificate.
  const manual = ticket.cert ? "" : `<details><summary>手动填写</summary>
        <p>服务地址 <code>${esc(ticket.at[0])}</code></p>
        <p>配对码 <code id="pairing-code">${esc(ticket.pairing)}</code></p>
      </details>`;
  return `<div class="pairing-ticket" role="status">
      <p><strong>用手机扫码配对</strong>（${until}）</p>
      ${globalThis.sparkPairing.svg(ticket.link, "配对二维码")}
      <p>先在手机上安装 Spark，再用 Spark 里的扫码或系统相机扫描。${ticket.cert ? "手机要和这台电脑在同一个局域网。" : ""}</p>
      <p class="muted">只能用一次。手机扫码后，要回到这里核对数字并允许。请勿转发或截图留存。</p>
      <div class="actions">
        ${button("复制配对信息", "copy-pairing")}
        ${button("隐藏二维码", "clear-pairing")}
      </div>
      ${manual}
    </div>`;
}

function renderDevicesSection() {
  const ticketHTML = pairingTicket ? renderPairingTicket(pairingTicket) : "";
  const requestHTML = pairedDevices.requests.map(request => `<div class="pairing-ticket" role="status">
      <p><strong>「${esc(request.label)}」请求配对</strong></p>
      <p>核对数字 <strong class="pairing-digits">${esc(request.digits)}</strong></p>
      <p class="muted">和手机上显示的数字一致才点「允许」。数字不同，或不是你的手机，请点「拒绝」。${esc(date(request.expires))} 前有效。</p>
      <div class="actions">
        ${button("允许", "pair-allow", request.id, "primary")}
        ${button("拒绝", "pair-deny", request.id)}
      </div>
    </div>`).join("");
  let listHTML = '<p class="muted">尚未配对移动设备。</p>';
  if (pairedDevices.loading) {
    listHTML = '<p class="muted" role="status">正在读取已配对设备…</p>';
  } else if (pairedDevices.error) {
    listHTML = `<p role="status">${esc(pairedDevices.error)}</p>`;
  } else if (pairedDevices.items.length) {
    listHTML = `<ul class="device-list">${pairedDevices.items.map(device => `<li>
      <div class="title"><strong>${esc(device.label)}</strong><small class="muted">到期 ${esc(date(device.expires))}</small></div>
      ${button("解绑", "device-unpair", device.id)}
    </li>`).join("")}</ul>`;
  }
  return `<section class="profile-section profile-devices" aria-labelledby="profile-devices">
    <h3 id="profile-devices">配对移动设备</h3>
    <div class="actions">
      ${button("生成配对码", "device-pair")}
      ${button("刷新设备", "devices-refresh")}
    </div>
    ${requestHTML}
    ${ticketHTML}
    ${listHTML}
  </section>`;
}

let profileTab = "sync";
const profileTabs = [["sync", "同步"], ["feeds", "订阅"], ["tasks", "任务"], ["prefs", "偏好"], ["account", "账号"]];

function renderProfile(caps) {
  const role = new Map([
    ["owner", "所有者"],
    ["member", "成员"],
    ["guest", "访客"]
  ]).get(caps?.role) ?? "角色未确认";
  const member = typeof caps?.member === "string" ? Array.from(caps.member.trim()) : [];
  const maskedMember = `…${member.slice(-6).join("")}`;
  const guest = caps?.role === "guest";

  const sourceCount = formalSourceCount();

  const remaining = caps?.remaining;
  const quota = caps?.quota;
  const hasRemaining = Number.isSafeInteger(remaining) && remaining >= 0;
  const hasQuota = Number.isSafeInteger(quota) && quota >= 0;
  const permissions = [
    ["节目处理", canProcessEpisodes],
    ["订阅自动化", caps?.subscriptionAutomation],
    ["批量任务操作", caps?.jobBatch],
    ["暂停与恢复任务", caps?.jobPause]
  ];
  const workbenchLinks = [...workbenchViews].filter(([name]) => canOpenView(name))
    .map(([name, label]) => [name === "sources" ? `${label} · ${sourceCount} 个` : label, name]);

  // A guest has no private space, so only what belongs to the account is left.
  const sync = guest ? "" : (hasMainMemberIdentity(caps) ? renderDevicesSection() : "") + access.renderRelays() + (research?.renderOrphans() ?? "");
  const tabs = guest ? profileTabs.filter(([key]) => ["prefs", "account"].includes(key)) : profileTabs.filter(([key]) => key !== "sync" || sync);
  const tab = tabs.some(([key]) => key === profileTab) ? profileTab : guest ? "account" : tabs[0][0];
  const panel = (key, html) => html ? `<div class="profile-panel" data-panel="${key}" ${tab === key ? "" : "hidden"}>${html}</div>` : "";

  return `<article class="profile-page" aria-label="我的">
    <header class="profile-header">
      <div>
        <h2>${esc(role)}</h2>
        ${member.length > 6 ? `<p class="muted">成员标识 ${esc(maskedMember)}</p>` : ""}
        ${member.length ? `<div class="actions">${button("复制我的编号", "access-copy-id")}</div>
        <p class="muted">别人要给你共享文章时，需要这个编号。它不是令牌，不能用来登录。</p>` : ""}
      </div>
      <p class="profile-scope">${esc(serviceName(caps?.service))}。${guest ? "只能阅读单独共享给你的文章" : "私人订阅与任务仅自己可见"}</p>
    </header>
    <div class="shelf-tabs" role="group" aria-label="我的">${tabs.map(([key, name]) =>
      `<button type="button" data-action="profile-tab" data-value="${key}" aria-pressed="${tab === key}">${name}</button>`).join("")}</div>
    <div class="profile-panels">
      ${guest ? "" : `${panel("feeds", `<section class="profile-section" aria-labelledby="profile-workbench">
          <h3 id="profile-workbench">工作台</h3>
          <ul class="profile-links">
            ${workbenchLinks.map(([label, value]) => `<li>${button(label, "view", value)}</li>`).join("")}
          </ul>
        </section>
        ${canPublic() ? `<section class="profile-section" aria-labelledby="profile-public">
          <h3 id="profile-public">公共内容</h3>
          <ul class="profile-links">${[...publicViews].map(([key, name]) => `<li>${button(name, "view", key)}</li>`).join("")}</ul>
        </section>` : ""}
`)}
        ${panel("sync", sync)}
        ${panel("tasks", `<section class="profile-section" aria-labelledby="profile-permissions">
          <h3 id="profile-permissions">节目额度与权限</h3>
          <p class="profile-balance">
            <strong>${hasRemaining ? `剩余 ${remaining} 次` : "剩余额度待确认"}</strong>
            ${hasQuota ? `<span>24 小时上限 ${quota} 次</span>` : ""}
          </p>
          <dl class="profile-facts">
            ${permissions.map(([label, enabled]) => {
              const status = enabled === true ? "可用" : enabled === false ? "不可用" : "待确认";
              return `<div><dt>${label}</dt><dd>${status}</dd></div>`;
            }).join("")}
          </dl>
        </section>`)}`}
      ${panel("prefs", access.renderModel() + comfort.section())}
      ${panel("account", `${access.renderAccount()}<section class="profile-section" aria-labelledby="profile-session">
          <h3 id="profile-session">会话</h3>
          <p class="muted">${guest ? "断开后清空本页内容。" : "断开后清空本页选材和报告。"}</p>
          <div class="actions profile-session-actions">
            ${button("刷新状态", "profile-refresh")}
            ${button("断开会话", "profile-disconnect")}
          </div>
        </section>`)}
    </div>
  </article>`;
}

let token = "";
let session = new AbortController();
let busy = false;
let inbox = null;
let canManage = false;
let canPause = false;
let canRetry = false;
let jobs = null;
let canBatch = false;
let canSchedule = false;
let canGather = false; // Whether the service knows meetings.
let canProcessEpisodes = false;
let pendingBatch = null;
let pendingSchedule = null;
const jobSelection = new Map();
let view = "inbox";
let focused = "";
let staged = null;
let results = { jobs: [], documents: [], failed: [], titles: new Map() };
let selected = new Set();
let ignored = new Set();
let restored = new Set();
let allowAudio = false;
let organize = true;
let pendingArticle = null;
// Articles that the member's own model summarizes and translates: { items, open }.
let articles = null;
let detailOpener = null;
let jobOpener = null;
let activeJob = null;
const collapsed = new Set();
const expandedHistory = new Set();
// Groups that the reader opened or closed by hand, for each view.
const sectionChoices = new Map();
// Up to this many sources, every group starts open.
const SHORT_LIST = 20;
const isShelf = () => view === "today" || view === "shelf";
let shelfPage = null;
let reading = null;
const readingDrafts = new Map();
let documentAccess = { generation: 0, unavailable: new Map() };
const readerUnavailable = "资料已不可用或访问权限已撤销。";
const readingKey = (kind, id) => JSON.stringify([kind, id]);
let reviewUnsupported = false;

class APIError extends Error {
  constructor(status, message, { field, records, id, changed } = {}) {
    super(message);
    this.status = status;
    this.field = field;
    this.changed = changed === true;
    if (typeof id === "string") this.running = id;
    this.records = Array.isArray(records) ? records.filter(item => typeof item === "string") : [];
  }
}

// The service could not be reached or could not answer. This says nothing about access rights,
// so it must never clear what the person has written.
class ConnectionError extends Error {}
const connectionFailure = error => error instanceof ConnectionError || (error instanceof APIError &&
  (error.status < 400 || error.status === 408 || error.status === 429 || error.status >= 500));
const offlineNotice = "连接中断，正在重试。页面内容已保留。";

const unknownOperation = error => error.status === 404 && error.message === "unknown_operation";

// A whole document may carry 10 MiB of attachments, which takes a while on a slow line.
const patience = operation => ["read", "account_export", "subscription_start"].includes(operation) ? 180000 : operation === "model_test" ? 60000 : 30000;

async function post(operation, data = {}) {
  const active = session;
  const response = await fetch(`/v1/${operation}`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify(data),
    credentials: "omit",
    cache: "no-store",
    redirect: "error",
    signal: AbortSignal.any([session.signal, AbortSignal.timeout(patience(operation))])
  }).catch(error => { throw new ConnectionError(error?.message); });
  const payload = await response.json().catch(() => null);
  if (active !== session) throw new Error("closed");
  if (!response.ok || !payload || (operation !== "versions" && payload.error && !payload.state)) {
    const message = typeof payload?.error === "string" ? payload.error.split(token).join("[令牌]") : "";
    if (response.status === 403 && ["account_pending", "account_frozen"].includes(payload?.error)) {
      disconnect("Cloud 账号处于非活动状态，请重新连接。", true);
    }
    throw new APIError(response.status, message, payload ?? {});
  }
  return payload;
}

function notify(message = "", error = false) {
  const target = $("dialog").open ? $("dialog").querySelector("[data-dialog-feedback]") : null;
  const feedback = target ?? $("feedback");
  feedback.hidden = !message;
  feedback.dataset.error = String(error);
  feedback.textContent = message;
}

function clearDraft() {
  selected.clear();
  ignored.clear();
  restored.clear();
  allowAudio = false;
  organize = true;
  staged = null;
}

// What was not chosen by the person keeps the drafts for the same account. See editor.adopt().
function disconnect(message = "", error = false, keep = error) {
  const asked = answers.asking();
  // Nobody can collect the answer any more.
  answers.drop();
  session.abort();
  session = new AbortController();
  token = "";
  busy = false;
  laterStep = null;
  lock(false);
  inbox = null;
  const others = composer !== null || asked || answers.written() || lookback.written() || personalDrafts.size > 0 || readingDrafts.size > 0 || reviewDirty() || research?.dirty() || exact.unsaved();
  const kept = editor.reset(keep);
  choices = [];
  clipping = null;
  capabilities = null;
  reviewUnsupported = false;
  canManage = false;
  canPause = false;
  canRetry = false;
  jobs = null;
  canBatch = canSchedule = canGather = canProcessEpisodes = false;
  articles = pendingArticle = null;
  pendingBatch = pendingSchedule = null;
  pairedDevices = noDevices;
  pairingTicket = null;
  if (!joining?.unsure) joining = null;
  showChosen();
  answers.reset();
  lookback.reset();
  access.reset();
  shelf.reset();
  remember("");
  recentReading = { items: [], loading: false, error: "" };
  jobSelection.clear();
  research?.reset();
  clearPublic();
  view = "inbox";
  focused = "";
  detailOpener = null;
  jobOpener = null;
  activeJob = null;
  collapsed.clear();
  expandedHistory.clear();
  sectionChoices.clear();
  clearReadingViews();
  results = { jobs: [], documents: [], failed: [], titles: new Map() };
  clearDraft();
  if ($("dialog").open) $("dialog").close();
  $("dialog").replaceChildren();
  for (const id of ["main-list", "detail", "failures", "selection", "check-actions", "service", "group", "source", "collections"]) {
    $(id).replaceChildren();
  }
  $("job-filters").hidden = true;
  clearImport();
  $("shelf-form").hidden = true;
  for (const id of ["kind", "state", "job-state", "search", "token", "invitation", "recover-token", "recover-code"]) $(id).value = "";
  render();
  if (message && kept) message += "没存的随手记和文章修改还在本页，用同一账号重新连接就能继续。";
  if (message && others) message += "其他没保存的内容已清空。";
  notify(message, error);
  $("token").focus();
}

const limitedNote = source => source.limited ? "<small>文章常被网站拦截，可能只收到一部分</small>" : "";

const plainReasons = {
  storage_limit: "你的存储空间已满，没有保存。可以把文章改短或去掉图片，也可以请管理员提高上限。",
  storage_full: "服务器的磁盘空间不足，没有保存。请联系管理员。",
  nickname_taken: "这个昵称或样子相近的昵称已经有人用了，没有发布。请换一个。",
  nickname_reserved: "这个昵称像是管理员或官方，不能使用。请换一个。",
  nickname_limit: "你用过的昵称已经达到上限，没有发布。请沿用以前的昵称，或请管理员处理。",
  nickname_invalid: "昵称里没有能看见的文字。请换一个。",
  relay_limit: "最多添加 5 台电脑，请先撤销不用的。",
  not_recollectable: "这期节目现在不能重新取字幕。",
  terms_changed: "整理用的模型已经更换，请刷新后重新确认。",
  item_changed: "选中的条目里，有的刚刚已经收录、开始处理或改了状态，请重新选择。",
  inbox_changed: "选中的条目刚刚有变化，或来源已取消订阅，请重新选择。",
  already_organized: "这篇文章已经有小结了。要重写，请先在编辑里删掉「## 原文」以上的小结。",
  article_short: "这篇文章太短，不需要整理。",
  article_long: "这篇文章超过 40 万字，太长了，不能整理。",
  article_shared: "这篇文章正在共享。整理会改动正文，请先停止共享，整理好再重新共享。",
  too_many_articles: "排队整理的文章太多了，请等前面的完成后再试。",
  invalid_address: "接口地址不能用。请填写公网的 https:// 地址，不带参数，没有保存。",
  invalid_model: "模型名称里有不能用的字符，没有保存。",
  invalid_key: "密钥格式不对，没有保存。",
  key_required: "请填写这个服务商的密钥，没有保存。"
};

const sourceError = error => ({ storage_limit: "你的存储空间已满，新条目没有保存", check_failed: "网站没有正常回答，稍后可以再试",
  invalid_feed: "网站给出的内容格式不对" })[error] ?? error;

function errorText(error) {
  if (error instanceof APIError && Object.hasOwn(plainReasons, error.message)) return plainReasons[error.message];
  if (error instanceof APIError && error.message === "source_unreadable") return "这个来源的内容抓不到，暂不支持订阅。";
  const detail = error instanceof APIError && error.message ? `（${error.message}）` : "";
  if (error.status === 400) return `请检查输入或所选范围${detail}。`;
  if (error.status === 404) return `服务未找到记录或接口${detail}。`;
  if (error.status === 409) return `记录已变化、重复或计划失效${detail}，请核对最新清单。`;
  if (error.status === 429) return `调用额度不足${detail}。`;
  if (error.status === 503) return `服务暂不可用${detail}。`;
  if (error instanceof APIError) return `服务请求失败${detail}。`;
  return "连接中断或请求超时。";
}

async function run(work, onError) {
  if (busy) return;
  const current = session;
  busy = true;
  lock(true);
  notify();
  try {
    await work();
  } catch (error) {
    if (current !== session) return;
    if ([401, 403].includes(error.status)) {
      disconnect("会话已失效或访问权限已撤销，请重新连接。", true);
      return;
    }
    const suffix = await onError?.(error);
    if (current === session) notify(errorText(error) + (suffix ?? ""), true);
  } finally {
    if (current === session) {
      busy = false;
      render();
      lock(false);
      const step = laterStep;
      laterStep = null;
      if (step && inbox) stepTo(step);
    }
  }
}

function lock(value) {
  $("workspace").setAttribute("aria-busy", String(value));
  for (const el of document.querySelectorAll("#sidebar button, #capture, #workspace button, #workspace input, #workspace select, #connection button, #connection input, #dialog button, #dialog input, #dialog select, #dialog textarea")) {
    if (value && !el.disabled) {
      el.dataset.locked = "";
      el.disabled = true;
    } else if (!value && "locked" in el.dataset) {
      delete el.dataset.locked;
      el.disabled = false;
    }
  }
  $("disconnect").disabled = value;
}

function adopt(snapshot) {
  if (!Array.isArray(snapshot.sources) || !Array.isArray(snapshot.items) || typeof snapshot.version !== "string") {
    throw new APIError(502, "清单格式不匹配");
  }
  if (capabilities?.service && capabilities.service !== snapshot.service) {
    disconnect("服务已切换，请重新连接。", true);
    return;
  }
  const previous = inbox;
  if (previous && previous.service !== snapshot.service) {
    clearReadingViews();
    clearDraft();
    results = { jobs: [], documents: [], failed: [], titles: new Map() };
    jobs = articles = null;
    activeJob = null;
    jobSelection.clear();
    focused = "";
  }
  inbox = snapshot;
  // An article keeps its title in the results after its source is gone.
  for (const item of snapshot.items) if (item.document) results.titles.set(item.document, item.title);
  const available = new Map(snapshot.items.map(item => [item.id, item]));
  for (const id of selected) if (!selectable(available.get(id))) selected.delete(id);
  for (const id of ignored) if (!runnable.has(available.get(id)?.state)) ignored.delete(id);
  for (const id of restored) if (available.get(id)?.state !== "ignored") restored.delete(id);
  if (!available.has(focused)) focused = "";
  if (!snapshot.episode || !snapshot.items.some(item => mayListen(item) && selected.has(item.id))) allowAudio = false;
}

// A guest has no subscriptions, and the service refuses the question.
const load = async () => adopt(isGuest() ? { service: capabilities.service, version: "", sources: [], items: [] } :
  await post("subscription_inbox"));
const loadJobs = async () => {
  adoptJobs(await post("jobs"));
  if (capabilities?.articleEdition === true) await loadArticles();
};
// The model that would work on articles, or an empty text.
const articleModel = () => capabilities?.articleEdition === true && ownModel(capabilities.episodeTerms) ? capabilities.episodeTerms.model : "";
async function loadArticles() {
  const reply = await post("articles");
  if (!Array.isArray(reply.items)) throw new APIError(502, "文章整理清单格式不匹配");
  articles = reply;
}
function adoptJobs(response) {
  if (!Array.isArray(response.items)) throw new APIError(502, "任务清单格式不匹配");
  jobs = response.items;
  const revisions = new Map(jobs.map(job => [job.id, job.revision]));
  for (const [id, revision] of jobSelection) {
    if (revisions.get(id) !== revision) jobSelection.delete(id);
  }
  const latest = new Map(jobs.map(job => [job.id, job]));
  results.jobs = results.jobs.map(job => latest.get(job.id) ?? job);
}
const getSource = id => inbox.sources.find(source => source.id === id);
const getItem = id => inbox.items.find(item => item.id === id);
const hasJob = item => Boolean(item.job);
// A podcast becomes a task when it publishes its transcript or may be listened to. Otherwise the text of its page is saved.
const mayListen = item => Boolean(item?.video || item?.audio);
const isEpisode = (item, listen) => Boolean(item?.video || item?.captions || (item?.audio && listen));
const selectable = item => runnable.has(item?.state) && !hasJob(item) && (!item.video || (inbox.episode && canProcessEpisodes));
const groupKey = source => source.group ? `group:${source.group}` : "ungrouped";
const labelState = item => ignored.has(item.id) ? "待保存忽略" : restored.has(item.id) ? "待保存恢复" : states[item.state];
const needsAttention = item => ["new", "unknown", "failed"].includes(item.state);
const matches = (text, query) => String(text ?? "").toLocaleLowerCase().includes(query);

function filteredSources() {
  return inbox.sources.filter(source =>
    (!$("kind").value || sourceKind(source) === $("kind").value) &&
    (!$("group").value || groupKey(source) === $("group").value));
}

// What the source page shows: the filters, and the search over name, group and address.
function shownSources() {
  const query = $("search").value.trim().toLocaleLowerCase();
  return filteredSources().filter(source => !source.id.startsWith("single-") &&
    [source.name, source.group, source.url].some(value => matches(value, query)));
}

const canAutomate = source => canSchedule && Number.isInteger(source.automationRevision);

// Sources that the person set to update by themselves come first. The rest are checked by group or one by one.
function checkTargets() {
  const listed = view === "sources" ? shownSources() : (view !== "inbox" ? inbox.sources :
    filteredSources()).filter(source => !source.id.startsWith("single-") && (view !== "inbox" || !$("source").value || source.id === $("source").value));
  const automatic = listed.filter(source => source.interval > 0);
  return automatic.length ? automatic : listed;
}

function checkButton() {
  const count = checkTargets().length;
  return button(`检查更新 · ${count} 个来源`, "check", "", "primary", !count);
}

function visibleItems() {
  const ids = new Set(filteredSources().map(source => source.id));
  const query = $("search").value.trim().toLocaleLowerCase();
  return inbox.items.filter(item => ids.has(item.source) && !documentAccess.unavailable.has(item.document) &&
    (!$("source").value || item.source === $("source").value) &&
    (!$("state").value || ($("state").value === "attention" ? needsAttention(item) : item.state === $("state").value)) &&
    (matches(item.title, query) || matches(getSource(item.source)?.name, query)));
}

function fillSelect(select, options) {
  const previous = select.value;
  select.innerHTML = options;
  select.value = Array.from(select.options).some(item => item.value === previous) ? previous : "";
}

const renderSide = () => { $("collections").innerHTML = shelf.side(view); };

// The person can close both columns of the page, and this browser remembers it.
const columns = { nav: true, side: true };
for (const name of Object.keys(columns)) try { columns[name] = localStorage.getItem(`spark.${name}`) !== "off"; } catch { /* Both stay open. */ }
function toggleColumn(name) {
  columns[name] = !columns[name];
  try { localStorage.setItem(`spark.${name}`, columns[name] ? "on" : "off"); } catch { /* As long as the page. */ }
  showColumns();
}
function showColumns() {
  document.body.classList.toggle("alone", !columns.nav);
  $("nav-toggle").setAttribute("aria-pressed", String(columns.nav));
}
showColumns();
// The side bar takes 212 pixels of the window. What is left needs 900 for a second column.
const columnFits = () => !matchMedia(`(max-width: ${columns.nav ? 1111 : 899}px)`).matches;
const hasColumn = () => columnFits() && columns.side;
// What belongs beside the page. Without room it follows the text.
function fillColumn(html) {
  fitted = columnFits();
  const shown = Boolean(html) && hasColumn();
  $("page-side").innerHTML = html;
  $("page-side").hidden = !html || columnFits() && !columns.side;
  document.body.classList.toggle("with-column", shown);
  $("column-toggle").hidden = !html || !columnFits();
  $("column-toggle").setAttribute("aria-pressed", String(columns.side));
}
// The pages besides the lists that put something beside themselves.
const hasSideColumn = () => ["lookback", "brief", "browse", "research"].includes(view) || asksHere();
// Whether there was room for the column when the page was drawn last.
let fitted = columnFits();
window.addEventListener("resize", () => {
  if (fitted === columnFits()) return;
  if (isShelf() && inbox && shelfPage) renderShelf();
  else if (inbox && hasSideColumn()) render();
});
function render() {
  $("connection").hidden = Boolean(inbox);
  $("workspace").hidden = !inbox;
  // After a failed reload the kept token can still be removed.
  $("disconnect").hidden = !token && !remembered();
  $("sidebar").hidden = !inbox;
  $("capture").hidden = !inbox || !(canManage || editor.available());
  document.body.classList.toggle("connected", Boolean(inbox));
  if (!inbox) return fillColumn("");

  $("service").textContent = serviceName(inbox.service);
  $("workbench-navigation").hidden = !workbenchViews.has(view);
  $("navigation").querySelector('[data-value="review"], [data-value="lookback"]').dataset.value = lookback.available() ? "lookback" : "review";
  for (const [bar, current] of [["navigation", mainView(view)], ["workbench-navigation", view]]) {
    for (const link of $(bar).querySelectorAll("button")) {
      link.setAttribute("aria-current", link.dataset.value === current ? "page" : "false");
      link.hidden = !canOpenView(link.dataset.value);
    }
  }
  // A collection has its own entry beside the shelf.
  const collected = view === "shelf" && shelf.collected();
  if (collected) $("navigation").querySelector('[data-value="shelf"]').setAttribute("aria-current", "false");
  if (view === "lookback" && ["notes", "reports"].includes(lookback.tab())) $("navigation").querySelector('[data-value="lookback"]').setAttribute("aria-current", "false");
  renderSide();
  document.body.classList.toggle("on-shelf", isShelf());
  document.body.classList.toggle("on-page", isShelf() || ["brief", "browse", "lookback"].includes(view) || asksHere());
  if (!isShelf() && !["brief", "browse", "lookback"].includes(view) && !asksHere()) fillColumn("");
  const isInbox = view === "inbox";
  const isJobs = view === "jobs";
  $("workspace-title").textContent = publicViews.get(view) ?? (view === "profile" ? "我的" : view === "review" ? asksHere() ? "提问" : "复盘" : view === "lookback" ? lookback.title() : view === "today" ? "今天" : view === "brief" ? "今日简报" : view === "browse" ? "来源" : view === "shelf" ? shelf.title() : view === "research" ? "研究项目" : view === "members" ? "成员管理" : view === "trash" ? "废纸篓" : "订阅工作台");
  $("shelf-form").hidden = !canOpenView("shelf");
  $("import-panel").hidden = view !== "shelf" || !canImport(capabilities);
  if ($("import-panel").hidden) clearImport();
  $("filters").hidden = !isInbox && view !== "sources";
  $("job-filters").hidden = !isJobs;
  $("source-label").hidden = !isInbox;
  $("state-label").hidden = !isInbox;
  const groups = new Map(inbox.sources.map(source => [groupKey(source), source.group || "未分组"]));
  fillSelect($("group"), option("", "全部分组") + [...groups].sort((a, b) => a[1].localeCompare(b[1], "zh-CN")).map(([key, name]) => option(key, name)).join(""));
  fillSelect($("source"), option("", "全部来源") + filteredSources().map(source => option(source.id, source.name)).join(""));
  $("check-actions").innerHTML = isShelf() || publicViews.has(view) || ["brief", "browse", "profile", "review", "lookback", "research", "trash"].includes(view) ? "" : view === "members" ? button("刷新", "access-refresh") : isJobs ? button("刷新任务", "reload-jobs") : button(view === "overview" ? "刷新概览" : "刷新清单", "reload") +
    button("单次收录", "clip") + (inbox.sources.length ? checkButton() : "");
  const failures = inbox.sources.filter(source => source.error);
  $("failures").innerHTML = (isInbox || view === "sources") && failures.length ? `<section class="warning" aria-label="检查未成功的来源">
    <h2>${failures.length} 个来源检查失败</h2>
    <ul>${failures.map(source => `<li>${esc(source.name)} · ${esc(sourceError(source.error))}</li>`).join("")}</ul>
    <div class="actions">${button("重试失败来源", "retry-check")}</div></section>` : "";

  $("layout").classList.toggle("full", !isInbox);
  $("detail").hidden = !isInbox;
  $("selection").hidden = !isInbox;
  const items = isInbox ? visibleItems() : [];
  if (isShelf()) renderShelf();
  else if (view === "brief") $("main-list").innerHTML = shelf.briefPage();
  else if (view === "browse") $("main-list").innerHTML = shelf.sourcesPage();
  else if (view === "profile") $("main-list").innerHTML = renderProfile(capabilities);
  else if (view === "review") drawReview();
  else if (view === "lookback") lookback.draw();
  else if (view === "research") research.render();
  else if (view === "trash") $("main-list").innerHTML = editor.renderBin();
  else if (view === "members") $("main-list").innerHTML = access.renderMembers();
  else if (publicViews.has(view)) $("main-list").innerHTML = view === "public" ? renderDirectory() : renderPublications();
  else $("main-list").innerHTML = isInbox ? renderInbox(items) : isJobs ? renderJobs() : view === "sources" ? renderSources() : view === "overview" ? renderOverview() : renderResults();
  const previewItem = focused && getItem(focused);
  $("detail").innerHTML = previewItem && !documentAccess.unavailable.has(previewItem.document)
    ? detail(previewItem) : '<h2>内容预览</h2><p class="muted">选择条目标题查看详情。</p>';

  if (isInbox) {
    const outside = selected.size - items.filter(item => selected.has(item.id)).length;
    const eligible = items.filter(item => selectable(item) && !ignored.has(item.id));
    const all = eligible.length > 0 && eligible.every(item => selected.has(item.id));
    $("selection").innerHTML = `<div>已选 <strong>${selected.size}</strong> 条${outside ? ` · 筛选外 ${outside} 条` : ""}
      <small>${ignored.size ? ` · 待忽略 ${ignored.size}` : ""}${restored.size ? ` · 待恢复 ${restored.size}` : ""}</small></div><div class="actions">
      ${button(all ? "取消当前结果全选" : "全选当前结果", "select-visible", "", "", !eligible.length)}
      ${button(ignored.size + restored.size ? "清空草稿" : "取消选择", "clear", "", "", !(selected.size + ignored.size + restored.size))}
      ${button(selected.size || !(ignored.size + restored.size) ? `收录选中的 ${selected.size} 条` : "保存忽略与恢复", "preview", "", "primary", !(selected.size + ignored.size + restored.size))}
      </div>`;
  }
}

function empty(title, description, actions = "") {
  return `<section class="panel empty"><h2>${esc(title)}</h2><p class="muted">${esc(description)}</p>
    ${actions ? `<div class="actions">${actions}</div>` : ""}</section>`;
}

function sourceActions() {
  return canManage ? button("新增来源", "add", "", "primary") + button("批量导入", "import") + button("单次收录", "clip") : "";
}

// Entries under a heading for each group, in the order they come. One group needs no heading.
// The tools stand below the heading, because a press inside it would fold the group.
function renderSections(entries, sourceOf, describe, draw, tools = () => "") {
  const sections = new Map();
  for (const entry of entries) {
    const source = sourceOf(entry);
    const key = groupKey(source);
    if (!sections.has(key)) sections.set(key, { name: source.group || "未分组", entries: [] });
    sections.get(key).entries.push(entry);
  }
  if (sections.size < 2) return [...sections].map(([key, section]) => tools(key, section.entries)).join("") + entries.map(draw).join("");
  const searching = Boolean($("search").value.trim());
  return [...sections].map(([key, section]) => {
    const id = `${view}:${key}`;
    const open = searching || (sectionChoices.get(id) ?? entries.length <= SHORT_LIST);
    return `<details class="group-section" data-section="${esc(id)}" data-shown="${open}" ${open ? "open" : ""}>
      <summary><strong>${esc(section.name)}</strong><small>${esc(describe(section.entries))}</small></summary>
      ${tools(key, section.entries)}${section.entries.map(draw).join("")}</details>`;
  }).join("");
}

function renderInbox(items) {
  if (!inbox.sources.length) return empty("还没有订阅来源", "登记来源后可检查订阅更新。", sourceActions());
  const checked = Math.max(0, ...inbox.sources.map(source => source.checked || 0));
  const hasNew = inbox.items.some(item => item.state === "new");
  const summary = `<p class="muted">最近检查 · ${esc(date(checked))} · 新增 ${inbox.items.filter(item => item.state === "new").length} 条</p>`;
  if (!items.length) {
    if (!checked && !inbox.items.length) return empty("等待检查更新", "检查后可按来源选取条目。", checkButton());
    const actions = button("查看往期", "history") + button("清除筛选", "reset-filters");
    return summary + empty(hasNew ? "当前筛选没有条目" : "没有新增条目",
      "可查看往期，或调整筛选查看其他状态。", actions);
  }
  const buckets = new Map();
  for (const item of items) {
    if (!buckets.has(item.source)) buckets.set(item.source, []);
    buckets.get(item.source).push(item);
  }
  const priority = item => selectable(item) && !ignored.has(item.id) ? 0 : 1;
  const ordered = [...buckets].sort((a, b) =>
    Number(b[1].some(item => priority(item) === 0)) - Number(a[1].some(item => priority(item) === 0)));
  return summary + (!hasNew && $("state").value !== "backlog" ? button("查看往期", "history") : "") +
    renderSections(ordered, ([id]) => getSource(id), section => {
      const all = section.flatMap(([, entries]) => entries);
      return `${section.length} 个来源 · 新增 ${all.filter(item => item.state === "new").length} · 待选 ${
        all.filter(item => priority(item) === 0).length}`;
    }, ([id, entries]) => {
      const source = getSource(id);
      const added = entries.filter(item => item.state === "new").length;
      const pending = entries.filter(item => selectable(item) && !ignored.has(item.id)).length;
      const fold = pending > 0 && !$("state").value && !$("search").value.trim();
      const saved = fold ? entries.filter(item => item.state === "collected") : [];
      const visible = fold ? entries.filter(item => item.state !== "collected") : entries;
      const history = saved.length ? `<details class="saved" data-history="${esc(id)}" ${expandedHistory.has(id) ? "open" : ""}>
        <summary>已收录 ${saved.length} 条</summary>${saved.map(renderItem).join("")}</details>` : "";
      return `<details class="bucket" data-source="${esc(id)}" ${collapsed.has(id) ? "" : "open"}>
        <summary><strong>${esc(source.name)}</strong><small>${esc(source.group || "未分组")} · 新增 ${added} · 待选 ${pending}</small></summary>
        ${visible.sort((a, b) => priority(a) - priority(b)).map(renderItem).join("")}${history}</details>`;
    });
}

function renderItem(item) {
  const failedJob = item.state === "failed" && hasJob(item);
  const action = item.state === "collected" && item.document ? readingButton("doc", item.document) :
    (item.state === "processing" || item.state === "collected") && item.job ?
      button(item.state === "collected" ? "打开任务" : "查看任务", "job", item.job) :
    item.state === "ignored" ? button(restored.has(item.id) ? "撤销恢复" : "恢复", "restore", item.id) :
    runnable.has(item.state) ? button(ignored.has(item.id) ? "撤销忽略" : "忽略", "ignore", item.id) : "";
  const collect = selectable(item) && !ignored.has(item.id) ? button("收录", "collect", item.id) : "";
  return `<div class="row ${focused === item.id ? "active" : ""}">
    ${selectable(item) && !ignored.has(item.id) ? `<label class="check"><input type="checkbox" data-select="${esc(item.id)}"
      aria-label="选择 ${esc(item.title)}" ${selected.has(item.id) ? "checked" : ""}></label>` : ""}
    <button type="button" class="title" data-action="detail" data-value="${esc(item.id)}">
      <strong>${esc(item.title)}</strong><small>${esc(labelState(item))}${item.published ? ` · ${esc(item.published)}` : ""}</small>
    </button>${failedJob ? `<div class="actions">${button("查看原任务", "job", item.job)}${collect}${action}</div>` : collect + action}</div>`;
}

function detail(item, headingId = "") {
  const actions = item.document ? readingButton("doc", item.document, "打开文档") : "";
  return `<h2 ${headingId ? 'id="dialog-title"' : ""}>${esc(item.title)}</h2>
    <p>${esc(getSource(item.source)?.name)} · ${esc(labelState(item))}</p>
    ${item.published ? `<p class="muted">${esc(item.published)}</p>` : ""}
    <p class="muted">${esc(item.url)}</p>
    ${item.video && (!inbox.episode || !canProcessEpisodes) ? "<p>节目处理未启用或无法确认费用，请检查服务版本。</p>" : ""}
    <div class="actions">${actions}${item.job ? button(item.state === "failed" && hasJob(item) ? "查看原任务" : "查看任务", "job", item.job) : ""}</div>`;
}

const minutes = source => Number(source.interval) || 0;
const intervalOptions = (chosen = null) => Object.entries(scheduleIntervals).map(([value, label]) =>
  Number(value) === chosen ? option(value, label).replace("<option", "<option selected") : option(value, label)).join("");
const shownInGroup = key => shownSources().filter(source => groupKey(source) === key);

function renderSources() {
  const query = $("search").value.trim();
  return `<div class="actions">${sourceActions()}</div>` + (renderSections(shownSources(), source => source, section => {
    const automatic = section.filter(source => source.interval > 0).length;
    return `${section.length} 个来源${automatic ? ` · ${automatic} 个自动更新` : ""}`;
  }, source => `<article class="row panel source-row">
      <div class="title"><strong>${esc(source.name)}</strong>
      <small>${esc(sourceStatus(source))}</small>${limitedNote(source)}</div>
      <div class="actions">${canAutomate(source) ? `<select data-interval="${esc(source.id)}" aria-label="${esc(source.name)} 的更新频率">${
        intervalOptions(minutes(source))}</select>` : ""}
      ${button("检查", "check-one", source.id)}${button("更多", "source-more", source.id)}</div></article>`,
  (key, section) => {
    const settable = section.filter(canAutomate).length;
    return section.length < 2 ? "" : `<div class="actions section-tools">
      ${button(`${query ? "检查找到的" : "检查这"} ${section.length} 个`, "check-group", key)}
      ${settable ? `<select data-interval-group="${esc(key)}" aria-label="一起设置这 ${settable} 个来源的更新频率">
        ${option("", `这 ${settable} 个都改为…`)}${intervalOptions()}</select>` : ""}</div>`;
  }) || empty("没有匹配的来源", "添加来源或调整筛选。"));
}

function sourceStatus(source) {
  const trouble = source.error ? sourceError(source.error) :
    ["quota", "disabled", "storage_limit"].includes(source.lastRun) ? runStates[source.lastRun] : "";
  return [kindName(sourceKind(source)), source.checked > 0 ? `上次检查 ${date(source.checked)}` : "还没有检查过",
    source.interval && source.autoCollect ? "自动加工" : "",
    source.interval && source.nextCheck > 0 ? `下次 ${date(source.nextCheck)}` : "", trouble].filter(Boolean).join(" · ");
}

// A channel of YouTube gives only its newest videos unless all of them are asked for.
const hasEarlier = source => !source.id.startsWith("single-") && /^https?:\/\/([\w-]+\.)*youtube\.com\//.test(source.url);

function sourceMenu(source) {
  modal(source.name, `<p>${esc(kindName(sourceKind(source)))} · ${esc(source.group || "未分组")}</p>
    <p class="muted">${esc(source.url)}</p>
    ${canAutomate(source) ? `<p>${esc(scheduleSummary(source))}</p>` : ""}
    ${inbox.partial?.includes(source.id) ? '<p class="muted">上次没有读完这个频道的往期列表。</p>' : ""}
    <div class="actions">${button("查看条目", "source-items", source.id)}${hasEarlier(source) ? button("列出全部往期", "check-all", source.id) : ""}${button("编辑名称和分组", "edit", source.id)}
    ${canAutomate(source) ? button(source.kind === "podcast" ? "自动加工和运行记录" : "运行记录", "schedule", source.id) : ""}
    ${button("退订", "unsubscribe", source.id)}</div>`, button("关闭", "close"));
}

function outputEntries() {
  const documents = new Map(results.documents.map(id => [id, results.titles.get(id) ?? "私人文档"]));
  const entries = new Map(results.jobs.map(job => [job.id, job]));
  for (const job of jobs ?? []) if (job.state === "done") entries.set(job.id, job);
  for (const item of inbox.items) {
    if (item.state !== "collected") continue;
    if (item.document) documents.set(item.document, item.title);
    if (!item.document && item.job && !entries.has(item.job)) {
      entries.set(item.job, { id: item.job, title: item.title, state: "done" });
    }
  }
  for (const id of documentAccess.unavailable.keys()) documents.delete(id);
  return { documents, entries };
}

function renderResults() {
  const { documents, entries } = outputEntries();
  if (!entries.size && !documents.size && !results.failed.length) return empty("暂无成果", "已收录的文档和完成的任务会出现在这里。");
  return `<section class="bucket reading-results"><div class="panel"><h2>收录成果与提交回执</h2></div>
    ${results.failed.length ? `<div class="panel warning"><p>${results.failed.length} 条正文收录失败。</p>
      <ul>${results.failed.map(item => `<li>${esc(item.title)}</li>`).join("")}</ul>
      ${button("重试失败条目", "failed-items")}</div>` : ""}
    ${[...entries.values()].map(job => `<div class="row"><div class="title"><strong>${esc(jobTitle(job))}</strong>
      <small>${esc(taskState(job.state))}</small></div><div class="actions">
      ${canJobAction("reader", job) ? readingButton("job", job.id) : ""}
      ${button("查看任务", "job", job.id)}</div></div>`).join("")}
    ${[...documents].map(([id, title]) => `<div class="row"><div class="title"><strong>${esc(title)}</strong><small>已收录</small></div>
      ${readingButton("doc", id)}</div>`).join("")}</section>`;
}

const readingButton = (kind, id, label = "打开") => capabilities?.reading === true ?
  button(label, kind === "doc" ? "document" : "episode-reader", id) : "";
const readingKind = kind => kind === "doc" ? "文档" : "节目";
const sectionName = (kind, section) => section === "summary" ? "小结" : kind === "job" ? "整理稿" : "正文";

const sharing = ({ kind, owner, shared }) => kind !== "doc" || !owner || isGuest() ? "" :
  owner !== capabilities.member ? "他人共享" : shared ? "共享中" : "";
function renderShelf() {
  const page = shelfPage;
  const recentHTML = view === "today" && canUseRecentContinuity() && !page?.query && recentReading.items.length ?
    `<section class="bucket reading-list continuity-recent" aria-label="继续阅读">
      <h2>继续阅读</h2>
      ${recentReading.items.map(({ target, title, confirmedAt, deviceLabel }) =>
        `<div class="row"><div class="title"><h3>${esc(title || readingKind(target.kind))}</h3>
          <small>${readingKind(target.kind)}${deviceLabel ? ` · ${esc(deviceLabel)}` : ""}${confirmedAt > 0 ? ` · ${esc(date(confirmedAt))}` : ""}</small></div>${readingButton(target.kind, target.id)}</div>`).join("")}
    </section>` : "";
  const waiting = isGuest() && !page?.query && !shelf.narrowed() && !page?.items.length ?
    '<p class="empty muted">还没有共享给你的文章。在「我的」复制编号，发给要共享文章的人。</p>' : null;
  const content = !page || page.loading ? '<p class="empty muted" role="status">正在读取资料…</p>' :
    page.error ? `<div class="empty"><p role="status">${esc(page.error)}</p>
    <div class="actions">${button("重试", "shelf-retry")}</div></div>` : waiting;
  const pagination = page && !page.loading && (page.cursors.length > 1 || page.next) ?
    `<nav class="shelf-pages" aria-label="资料分页">
      ${button("上一页", "shelf-prev", "", "", page.cursors.length === 1)}
      <small role="status">第 ${page.cursors.length} 页</small>
      ${button("下一页", "shelf-next", "", "", !page.next)}</nav>` : "";
  const publicHTML = view === "shelf" && canPublic() ? `<div class="actions public-entry" role="group" aria-label="公共内容">
    ${button("公共订阅", "view", "public")}${button("广场", "view", "square")}</div>` : "";
  const researchHTML = view === "today" && !page?.query ? research?.renderToday() ?? "" : "";
  if (shelf.available()) {
    const { main, side } = shelf.render({ view, page, content, column: hasColumn(), pagination, recent: recentHTML, agenda: researchHTML,
      reviews: view === "shelf" && picks.length ? `<section><h2>本次复盘</h2><p>已选 ${picks.length} 段。</p>${button("去复盘", "view", "review", "link")}</section>` : "",
      discover: publicHTML && `<section><h2>发现</h2>${publicHTML}</section>` });
    $("main-list").innerHTML = main;
    fillColumn(side);
    return;
  }
  const rows = page?.items.map(({ kind, id, title, updated, ...item }) => {
    const note = sharing({ kind, ...item });
    return `<div class="row"><div class="title"><h3>${esc(title || readingKind(kind))}</h3>
      <small>${readingKind(kind)}${updated > 0 ? ` · ${esc(date(updated))}` : ""}${note && ` · ${note}`}</small></div>${readingButton(kind, id)}</div>`;
  }).join("");
  $("main-list").innerHTML = `${researchHTML}${recentHTML}${publicHTML}<section class="bucket reading-list" aria-labelledby="workspace-title">${content ?? (rows || '<p class="empty muted">没有符合条件的资料。</p>')}${pagination}</section>`;
}

async function loadRecentReading() {
  if (!canUseRecentContinuity()) {
    recentReading = { items: [], loading: false, error: "" };
    return;
  }
  const active = session;
  const state = { items: [], loading: true, error: "" };
  recentReading = state;
  try {
    const response = await post("continuity_list", { type: "reading", limit: 5 });
    if (active !== session || recentReading !== state) return;
    if (Array.isArray(response?.items)) {
      state.items = response.items.filter(item =>
        item && item.target && ["doc", "job"].includes(item.target.kind) &&
        typeof item.target.id === "string" && item.target.id &&
        (item.target.kind !== "doc" || !documentAccess.unavailable.has(item.target.id)) &&
        typeof item.title === "string" && Number.isInteger(item.confirmedAt)
      );
    }
  } catch (error) {
    if (active !== session || recentReading !== state) return;
    if (error.status === 401) return disconnect("会话已失效，请重新连接。", true);
    state.error = errorText(error);
  } finally {
    if (active === session && recentReading === state) {
      state.loading = false;
      if (view === "today" && shelfPage && !shelfPage.query) renderShelf();
    }
  }
}

// Fills a page with an answer to a request that started at `generation`.
function fillShelf(page, response, generation) {
  if (!Array.isArray(response.items) || (response.next !== null && typeof response.next !== "string")) {
    throw new APIError(502, "资料清单格式不匹配");
  }
  page.items = response.items.filter(item => {
    if (!item || !["doc", "job"].includes(item.kind) || typeof item.id !== "string") return false;
    if (item.kind === "doc") {
      // Only a shelf request started after the revocation can restore the row.
      if (documentAccess.unavailable.get(item.id) > generation) return false;
      documentAccess.unavailable.delete(item.id);
    }
    return true;
  });
  page.next = page.cursors.includes(response.next) ? null : response.next;
}

// Reads the page on show again. Focus, scrolling and an open window stay as they are.
async function rereadShelf() {
  const page = shelfPage, { generation } = documentAccess;
  if (!page || page.loading || !isShelf()) return;
  try {
    const response = await post("shelf", { query: page.query, after: page.cursors.at(-1), today: page.today, ...shelf.filters(page.query) });
    if (shelfPage !== page || !isShelf()) return;
    fillShelf(page, response, generation);
    renderShelf();
  } catch (error) {
    // The rows on show are still right, only without the newest.
    if (shelfPage === page && error.status === 401) disconnect("会话已失效，请重新连接。", true);
  }
}

async function loadShelf(cursors = [""], query = $("shelf-query").value.trim(), today) {
  if (today === undefined) {
    const midnight = new Date();
    midnight.setHours(0, 0, 0, 0);
    // With a brief above it, the list goes on with everything collected before today.
    today = view === "today" && !shelf.available() ? midnight.getTime() / 1000 : 0;
  }
  const page = { cursors, query, today, items: [], next: null, loading: true, error: "" };
  const { generation } = documentAccess;
  shelfPage = page;
  render();
  $("workspace-title").focus({ preventScroll: true });
  window.scrollTo?.(0, 0);
  if (view === "today" && !query && cursors.length === 1 && canUseRecentContinuity()) {
    loadRecentReading();
  } else if (view === "today") {
    recentReading = { items: [], loading: false, error: "" };
  }
  if (view === "today" && !query) {
    research?.loadToday();
  }
  if (cursors.length === 1) { shelf.loadFacets(); shelf.loadPins(); if (!query) shelf.loadHome(); }
  try {
    const response = await post("shelf", { query, after: cursors.at(-1), today, ...shelf.filters(query) });
    if (shelfPage !== page) return;
    fillShelf(page, response, generation);
  } catch (error) {
    if (shelfPage !== page) return;
    if ([401, 403].includes(error.status)) return disconnect("会话已失效或访问权限已撤销，请重新连接。", true);
    page.error = errorText(error);
  } finally {
    if (shelfPage === page) {
      page.loading = false;
      renderShelf();
    }
  }
}

const syncReview = () => !reviewUnsupported && hasContinuity("review");
const relayReview = () => syncReview() && hasContinuity("handoff");
const newReview = () => ({ title: "复盘摘录", messages: [] });
let content = newReview(), savedReview, pendingReview, relay = "", recentReviews = [];
let recentGeneration = 0;
let keeping = null, unkept = false, again = false; // the automatic save of an answer, one that still has to wait, and one to repeat after the next check
let reviewDeadline = 0, expiryTimer;

function reviewAlive() {
  if (!reviewDeadline || Date.now() < reviewDeadline) return true;
  clearPrivateReview();
  return false;
}

function setReviewDeadline(deadline) {
  clearTimeout(expiryTimer);
  reviewDeadline = deadline;
  function check() {
    if (reviewDeadline !== deadline || !reviewAlive()) return;
    expiryTimer = setTimeout(check, Math.min(2147483647, deadline - Date.now()));
  }
  if (deadline) check();
}

function snapshotOf(c) {
  return JSON.stringify({title:c.title, draft:c.draft,
    messages:c.messages.map(({id,role,text,sourceIndices}) => ({id,role,text,sourceIndices}))});
}

function validSnapshot({version,confirmedAt,sources,content}) {
  return Number.isSafeInteger(version) && version > 0 && Number.isSafeInteger(confirmedAt) && confirmedAt >= 0 &&
    Array.isArray(sources) && validContent(content,sources.length) &&
    sources.every(s => ["doc","job"].includes(s?.kind) && typeof s.id === "string" && s.id.trim() &&
      Number.isSafeInteger(s.rev) && s.rev >= 0 && ["body","summary"].includes(s.section) &&
      Number.isSafeInteger(s.paragraph) && s.paragraph >= 0 && typeof s.quote === "string" && s.quote.trim());
}

function detachReview() {
  // An answer belongs to the paragraphs that it was asked about.
  answers?.drop();
  unkept = again = false;
  savedReview = pendingReview = null;
  relay = "";
  content = newReview();
}

const reviewDirty = () => savedReview ? snapshotOf(content) !== savedReview.snapshot || picks.length !== savedReview.count :
  Boolean(content.draft || content.messages.length || content.title !== newReview().title);

// A different selection starts a new session, but the title and draft are the person's own words.
function detachKeepingDraft() {
  const { title, draft } = content;
  detachReview();
  content.title = title;
  if (draft) content.draft = draft;
}

function validActivity(item) {
  return item?.type === "review" && item.target?.kind === "session" &&
    typeof item.target.id === "string" && item.target.id.trim() && Number.isSafeInteger(item.stateVersion) && item.stateVersion > 0;
}

async function listReviews() {
  const generation = ++recentGeneration;
  const show = items => {
    // Polling must not redraw the draft field while someone is typing in it.
    if (JSON.stringify(items) === JSON.stringify(recentReviews)) return;
    recentReviews = items;
    render();
  };
  if (!syncReview() || !canUseRecentContinuity()) { recentReviews = []; return; }
  try {
    const { items } = await post("continuity_list", { type: "review", limit: 5 });
    if (generation !== recentGeneration || view !== "review") return;
    const caps = await post("capabilities");
    if (generation !== recentGeneration || view !== "review" || !adoptCapabilities(caps) ||
        generation !== recentGeneration || !syncReview() || !canUseRecentContinuity()) return;
    show(items.filter(item => validActivity(item) && typeof item.title === "string" && item.title.trim() && [...item.title].length <= 120));
  } catch (error) {
    if (generation !== recentGeneration) return;
    if (error.status === 401) disconnect("请重新连接。", true);
    else if (!connectionFailure(error)) show([]);
  }
}

function reviewTools() {
  if (!syncReview()) return "";
  return `<div class="actions">${asksHere() ? "" : recentReviews.map((r,i) => button("恢复 · " + (r.title || r.target.id),"review-open",i)).join("")}
    ${relayReview() ? '<label>接力码 <input id="review-ref" autocomplete="off"></label>' + button("接收复盘","review-resolve") : ""}</div>
    ${picks.length || reviewDirty() ? `<label>标题 <input id="review-title" value="${esc(content.title)}"></label>
    <label>随保存同步的草稿 <textarea id="review-draft">${esc(content.draft || "")}</textarea></label>
    <div class="actions">${button("保存会话","review-save","","",!picks.length)}
    ${savedReview ? button("删除会话","review-delete") + (relayReview() ? button("接力已保存版本","review-issue") : "") : ""}
    ${content.messages.length ? button("导出 Markdown","review-export") : ""}</div>
    ${relay ? '<p>接力码（5 分钟有效）<code>' + esc(relay) + '</code></p>' : ""}` : ""}`;
}

const reviewFields = new Set(["review-title", "review-draft", "review-ref", "review-question", "review-kind", "review-scope"]);
let composing = "";
let reviewRedraw = false;
document.addEventListener("compositionstart", ({target}) => { composing = reviewFields.has(target.id) ? target.id : ""; });
document.addEventListener("compositionend", () => {
  composing = "";
  if (!reviewRedraw) return;
  reviewRedraw = false;
  // The final input event of the composition is delivered first.
  setTimeout(() => { if (view === "review") render(); }, 0);
});

// Redraw without interrupting the field in use.
function drawReview() {
  const html = renderReview();
  if (composing && $(composing) && html.includes(`id="${composing}"`)) {
    reviewRedraw = true;
    return;
  }
  const used = document.activeElement;
  const field = reviewFields.has(used?.id) ? used : null;
  const control = !field && $("main-list").contains(used) ? { ...used.dataset } : null;
  const heading = control && [...$("main-list").querySelectorAll(".review-turn h3")].indexOf(used);
  const ref = $("review-ref")?.value;
  const { selectionStart, selectionEnd, scrollTop } = field ?? {};
  $("main-list").innerHTML = html;
  if (asksHere()) fillColumn(askSide());
  answers.drawn(picks.length);
  composing = "";
  if (unkept) keepAnswer();
  if (ref && $("review-ref")) $("review-ref").value = ref;
  if (control) {
    const same = [...$("main-list").querySelectorAll("[data-action]")].find(el => control.action && el.dataset.action === control.action && el.dataset.value === control.value && !el.disabled);
    const headings = [...$("main-list").querySelectorAll(".review-turn h3")];
    // The answer has come when its question is no longer in the field.
    const fresh = control.action === "answer-stop" && $("review-question")?.value === "" ? headings.at(-1) : null;
    // Whoever is reading further up stays there.
    (same ?? headings[heading] ?? fresh ?? $("main-list").querySelector('[data-action="answer-stop"]') ?? $("review-question") ?? $("workspace-title")).focus({ preventScroll: true });
  }
  const next = field && $(field.id);
  if (!next) return;
  next.focus({ preventScroll: true });
  next.setSelectionRange?.(selectionStart, selectionEnd);
  next.scrollTop = scrollTop;
}

document.addEventListener("input", ({target}) => {
  if (target.id === "review-title") content.title = target.value;
  if (target.id === "review-draft") content.draft = target.value;
});

function validContent(c, n) {
  return n >= 1 && n <= 20 && typeof c?.title === "string" && c.title.trim() && [...c.title].length <= 120 &&
    (c.draft === undefined || (typeof c.draft === "string" && [...c.draft].length <= 32000)) && Array.isArray(c.messages) &&
    c.messages.length <= 200 && new Set(c.messages.map(m => m?.id)).size === c.messages.length &&
    c.messages.every(m => typeof m?.id === "string" && m.id.trim() && ["user","assistant"].includes(m.role) &&
      typeof m.text === "string" && m.text.trim() && Array.isArray(m.sourceIndices) &&
      new Set(m.sourceIndices).size === m.sourceIndices.length &&
      m.sourceIndices.every(i => Number.isInteger(i) && i >= 0 && i < n));
}

const canonicalReviewQuote = text => text.normalize("NFC");

function reviewSources() {
  return picks.map(({kind,id,rev,section,index,text}) =>
    ({kind,id,rev,section,paragraph:index,quote:canonicalReviewQuote(text)}));
}

function sameSources(latest) {
  // Paragraphs that joined a conversation stand at the end until they are saved.
  return validSnapshot(latest) && latest.sources.length === savedReview.count && latest.sources.length <= picks.length &&
      latest.sources.every((s,i) => s && s.kind === picks[i].kind && s.id === picks[i].id &&
        s.rev === picks[i].rev && s.section === picks[i].section &&
        s.paragraph === picks[i].index && canonicalReviewQuote(s.quote) === canonicalReviewQuote(picks[i].text));
}

function keepReviewCopy(latest) {
  if (reviewDeadline || !validSnapshot(latest) || latest.version <= savedReview.version) return false;
  savedReview = pendingReview = null;
  relay = "";
  reviewStatus = "远端已有更新。本地草稿已保留，再次保存将新建会话。";
  listReviews();
  return true;
}

// Questions and answers of this page that no saved session holds. They are about the person's own articles only.
// What came with a session may quote an article that others have taken back, so it is never kept this way.
const askedHere = new Set();
// A session whose source has changed cannot be opened again, so then what it holds counts as well.
const unsavedTalk = (lost = false) => content.messages.slice(lost ? 0 : savedReview?.talk ?? 0).filter(message => askedHere.has(message.id)).map(({ role, text }) => (role === "user" ? "问：" : "答：") + text).join("\n\n");
const intoDraft = (talk, draft = "") => [...[draft, talk].filter(text => text?.trim()).join("\n\n")].slice(0, 32000).join("");
const lostWords = (asked, talk) => (asked ? "正在回答的问题已停止，可能已产生费用。" : "") + (talk ? "这里的问答放进了草稿。" : "");

function clearPrivateReview(lost = false) {
  const asked = answers.asking(), talk = unsavedTalk(lost);
  answers.hide();
  resetReview();
  if (talk) content.draft = intoDraft(talk);
  if (reading?.citation && !reading.report) {
    stopReading();
    $("dialog").close();
    $("dialog").replaceChildren();
  }
  reviewStatus = "会话或来源已变化，无法核验，请重新打开。" + lostWords(asked, talk);
  render();
}

async function postReview(operation, payload) {
  const active = session;
  try {
    return await post(operation, payload);
  } catch (error) {
    if (active === session && unknownOperation(error)) {
      reviewUnsupported = true;
      clearPrivateReview();
    }
    throw error;
  }
}

async function reviewAction(action, value) {
  if (!syncReview() || view !== "review" || foregroundCheck === reviewTicket) return;
  if (["review-open", "review-resolve", "review-delete"].includes(action) && answering()) return;
  if (keeping) {
    await keeping;
    if (view !== "review" || foregroundCheck === reviewTicket) return;
  }
  const usesHandoff = action === "review-issue" || action === "review-resolve";
  if (usesHandoff && !relayReview()) return;
  const ref = $("review-ref")?.value.trim();
  if (action === "review-delete" && !window.confirm("删除此复盘会话？")) return;
  if ((action === "review-open" || action === "review-resolve") && reviewDirty() &&
      !window.confirm("恢复其他会话会替换当前未保存的标题和草稿。仍要继续？")) return;
  if (action === "review-save" && !validContent(content,picks.length)) return notify("请检查会话内容。标题须为 1–120 字，草稿最多 32000 字。",true);
  const ticket = ++reviewTicket;
  const current = () => ticket === reviewTicket && view === "review" && reviewAlive();
  foregroundCheck = ticket;
  relay = "";
  render();
  try {
    const caps = await post("capabilities");
    if (!current() || !adoptCapabilities(caps) || !current()) return;
    if ((usesHandoff && !relayReview()) || (action === "review-open" && !canUseRecentContinuity())) {
      foregroundCheck = null;
      render();
      return;
    }
    if (action === "review-open" || action === "review-resolve") {
      const item = action === "review-open" ? recentReviews[Number(value)] :
        relayReview() && ref && await post("handoff_resolve",{ref});
      if (!current()) return;
      if (!validActivity(item)) throw Error();
      const target = {kind:"session",id:item.target.id};
      const resolving = action === "review-resolve";
      const deadline = resolving ? item.expires * 1000 : 0;
      if (resolving && (!Number.isSafeInteger(item.expires) || !Number.isSafeInteger(deadline) ||
          deadline <= Date.now() || !relayReview())) throw Error();
      const latest = await postReview("review_get",{target});
      if (!current()) return;
      if (!validSnapshot(latest) || latest.version !== item.stateVersion ||
          (resolving && (deadline <= Date.now() || !relayReview()))) throw Error();
      const latestCaps = await post("capabilities");
      if (!current() || !adoptCapabilities(latestCaps) || !current()) return;
      if (resolving ? !relayReview() || deadline <= Date.now() : !canUseRecentContinuity()) throw Error();
      const {version,sources,content: remote} = latest;
      setReviewDeadline(deadline);
      if (!current()) return;
      detachReview();
      reportReady = false;
      leftOut = [];
      openParts.clear();
      picks = sources.map(({kind,id,rev,section,paragraph,quote}) => ({kind,id,rev,section,index:paragraph,text:quote}));
      content = {title:remote.title, draft:remote.draft,
        messages:remote.messages.map(({id,role,text,sourceIndices}) => ({id,role,text,sourceIndices}))};
      savedReview = {target,version,snapshot:snapshotOf(content),count:picks.length,talk:content.messages.length};
      return verifyReview(true);
    }
    if (!picks.length) throw Error();
    if (action === "review-issue") {
      if (!relayReview() || !savedReview) throw Error();
      const result = await post("handoff_issue",{type:"review",target:savedReview.target,stateVersion:savedReview.version});
      if (!current()) return;
      if (typeof result.ref !== "string" || !result.ref) throw Error();
      relay = result.ref;
    } else {
      if (action === "review-delete") {
        await settlePending(postReview);
        if (!current()) return;
        const body = {target:savedReview.target,baseVersion:savedReview.version};
        const key = JSON.stringify(body);
        if (pendingReview?.key !== key) pendingReview = {key,target:body.target,request:crypto.randomUUID()};
        const result = await postReview("review_delete",{...body,request:pendingReview.request});
        if (!current()) return;
        if (!Number.isSafeInteger(result.version) || result.version <= body.baseVersion || result.deleted !== true) throw Error();
        resetReview();
        reviewStatus = "会话已删除。";
      } else {
        await sendReview(postReview);
        if (!current()) return;
        reviewStatus = "会话已保存。";
      }
      listReviews();
    }
    foregroundCheck = null;
    render();
  } catch (error) {
    if (!current()) return;
    if (error.status === 401) return disconnect("请重新连接。",true);
    if (error.status === 409 && savedReview && action === "review-save") {
      try {
        const latest = await postReview("review_get",{target:savedReview.target});
        if (!current()) return;
        if (keepReviewCopy(latest)) return verifyReview();
      } catch (failure) {
        if (!current()) return;
        if (failure.status === 401) return disconnect("请重新连接。",true);
        if (connectionFailure(failure)) return keepReviewOffline();
      }
    }
    if (pendingReview && (!error.status || error.status >= 500) && action === "review-save") {
      reviewStatus = unconfirmedSave;
      return verifyReview();
    }
    if (connectionFailure(error)) return keepReviewOffline();
    if (action === "review-save" && [400, 409, 413].includes(error.status)) {
      // Rechecking the sources decides whether the draft may stay on screen.
      reviewStatus = `会话未保存。${errorText(error)}`;
      return verifyReview();
    }
    clearPrivateReview();
  }
}

let picks = [];
let reportReady = false;
let reviewTicket = 0;
let foregroundCheck = null;
let reviewStatus = "";

const unconfirmedSave = "保存未确认，请重试。";
const reviewOffline = "连接中断，暂时无法核对来源。选材和草稿已保留，恢复连接后请重试。";

function keepReviewOffline() {
  foregroundCheck = null;
  if (reviewStatus !== unconfirmedSave) reviewStatus = reviewOffline;
  render();
}

function resetReview() {
  answers?.drop();
  unkept = again = false;
  setReviewDeadline(0);
  detachReview();
  recentGeneration++;
  recentReviews = [];
  picks = [];
  leftOut = [];
  openParts.clear();
  reportReady = false;
  reviewStatus = "";
  reviewTicket++;
}

// An answer costs money, so it goes into the saved session at once, without interrupting what is being typed.
let refused = false;
function keepAnswer() {
  if (!syncReview() || !picks.length) return;
  // Another check or save is on its way. The page is drawn again when it ends, and then it is this one's turn.
  again = false;
  unkept = Boolean(keeping) || foregroundCheck === reviewTicket;
  if (unkept) return;
  if (!validContent(content, picks.length)) { reviewStatus = notKept; return; }
  const kept = content, active = session;
  // A check that began before must not take the new version for a change from elsewhere.
  reviewTicket++;
  keeping = (async () => {
    try {
      await sendReview(post);
      if (content !== kept) return;
      reviewStatus = "回答已随会话保存。";
      refused = false;
      if (view === "review") listReviews();
    } catch (error) {
      if (active !== session) return;
      if (error.status === 401) return disconnect("会话已失效，请重新连接。", true);
      if (content === kept) {
        const offline = connectionFailure(error);
        // Once more when the sources have been checked. A second refusal is for the person to look at.
        again = offline || error.status === 409 && !refused;
        refused = error.status === 409;
        reviewStatus = offline ? "连接中断，回答还没有保存到会话。恢复后会再保存一次。"
          : refused ? "回答还没有保存到会话，因为原文或会话刚在别处变化。可以先存为报告或导出。" : notKept;
        if (view !== "review") notify("复盘的" + reviewStatus, true);
      }
    } finally {
      keeping = null;
    }
    if (active === session && view === "review") render();
  })();
}

const notKept = "回答还没有保存到会话，请检查标题后点「保存会话」。";

// Whether a save without an answer arrived is found out by sending it once more, as it was.
async function settlePending(send) {
  const before = pendingReview;
  if (!before?.body) return;
  try {
    const { version } = await send("review_save", { ...before.body, request: before.request });
    if (pendingReview !== before) return;
    if (!Number.isSafeInteger(version) || version <= before.body.baseVersion) throw new Error();
    savedReview = { target: before.target, version, snapshot: snapshotOf(before.body.content), count: before.body.sources.length, talk: before.body.content.messages.length };
  } catch (error) {
    if (![400, 404, 409, 413].includes(error.status)) throw error;
  }
  if (pendingReview === before) pendingReview = null;
}

async function sendReview(send) {
  const kept = content;
  const compose = () => ({ target: savedReview?.target ?? pendingReview?.target ?? { kind: "session", id: crypto.randomUUID() },
    baseVersion: savedReview?.version ?? 0, sources: reviewSources(), content: JSON.parse(snapshotOf(content)) });
  let body = compose();
  if (pendingReview && pendingReview.key !== JSON.stringify(body)) {
    await settlePending(send);
    if (content !== kept) return;
    body = compose();
  }
  const key = JSON.stringify(body);
  if (pendingReview?.key !== key) pendingReview = { key, body, target: body.target, request: crypto.randomUUID() };
  const { version } = await send("review_save", { ...body, request: pendingReview.request });
  if (content !== kept) return;
  if (!Number.isSafeInteger(version) || version <= body.baseVersion) throw new Error();
  savedReview = { target: body.target, version, snapshot: snapshotOf(body.content), count: body.sources.length, talk: body.content.messages.length };
  pendingReview = null;
}

const answering = () => answers.asking() && (notify("正在回答，请等它结束或先停止。", true), true);

// With a conversation, new paragraphs join at the end, so that its numbers stay right.
function changedPicks(joined) {
  if (!joined || !content.messages.length && !answers.asking()) detachKeepingDraft();
  reportReady = false;
  reviewTicket++;
  reviewStatus = "";
}
const mayDrop = () => !answering() && (!content.messages.length ||
  window.confirm(unsavedTalk() ? "移出这一段会清空页面上的问答，其中有还没保存的回答。继续？" : "移出这一段会清空页面上的问答。已保存的会话仍在「复盘」顶部。继续？"));
const mostPicks = () => syncReview() ? 20 : 12;

function addPicks(rows) {
  const fresh = rows.filter(row => row.text.length <= 12000 && !picks.some(p => p.kind === row.kind && p.id === row.id && p.section === row.section && p.index === row.index))
    .slice(0, Math.max(0, mostPicks() - picks.length));
  if (!fresh.length) { notify("没有加入新的段落。选材可能已达上限，或这些段落已经选过。", true); return 0; }
  picks.push(...fresh);
  changedPicks(true);
  render();
  return fresh.length;
}

// The whole article, or as many of its longest paragraphs as there is room for, in their order.
function pickArticle(reader) {
  const { kind, id, data, section, sections } = reader;
  const room = mostPicks() - picks.length;
  const all = sections[section].map((text, index) => ({ kind, id, rev: data.rev, section, index, text, title: data.title }))
    .filter(({ text, index }) => pickIndex(reader, index) < 0 && text.length <= 12000 && !/^#{1,6}\s|^!\[[^\]]*\]\([^)]*\)$/.test(text.trim()) && text.trim());
  const chosen = new Set([...all].sort((a, b) => b.text.length - a.text.length).slice(0, Math.max(0, room)));
  const added = addPicks(all.filter(row => chosen.has(row)));
  if (!added) return 0;
  renderReader(reader);
  notify(added < all.length ? `选材最多 ${mostPicks()} 段，已加入最长的 ${added} 段，还有 ${all.length - added} 段没有加入。` : `已加入 ${added} 段，可在「复盘」查看。`);
  return added;
}

function pickIndex(reader, index) {
  return picks.findIndex(p => p.kind === reader.kind && p.id === reader.id &&
    p.section === reader.section && p.index === index && p.rev === reader.data.rev);
}

function togglePick(reader, index, control) {
  const text = reader.sections[reader.section][index];
  if (!text) return;
  const old = pickIndex(reader, index);
  if (old >= 0) {
    if (!mayDrop()) return;
    picks.splice(old, 1);
  } else {
    if (picks.length >= mostPicks()) return notify("选材已达上限，请先移除部分选材。", true);
    if (text.length > 12000) return notify("这一段过长，请选择较短的段落。", true);
    picks.push({kind: reader.kind, id: reader.id, rev: reader.data.rev,
      section: reader.section, index, text, title: reader.data.title});
  }
  changedPicks(old < 0);
  control.setAttribute("aria-pressed",String(old < 0));
  control.textContent = old >= 0 ? "加入复盘" : "移出复盘";
  notify(`已选 ${picks.length} 段 · 关闭阅读器后可在「复盘」查看。`);
  render();
}

// Where the service can look for paragraphs, the page lists the articles that would be sent, and one press sends them.
const asksHere = () => view === "review" && lookback.available();
// Articles that were taken out on this page. They stay there, so that they can be put back.
let leftOut = [];
const materialKey = ({ kind, id }) => `${kind} ${id}`;
function materials() {
  const groups = new Map();
  picks.forEach((pick, index) => {
    const key = materialKey(pick);
    if (!groups.has(key)) groups.set(key, { key, title: pick.title, place: pick.place, rows: [] });
    groups.get(key).rows.push({ pick, index });
  });
  return [...groups.values()];
}

// Begins with a question from another page. What the person chose by hand is used as it is.
function askLibrary(question, scope, topic, sought) {
  if (!canOpenView("review") || answering()) return false;
  if (content.messages.length && question) {
    if (reviewDirty() && !window.confirm("这里还有没保存的问答或草稿。开始新的提问会清空它们，继续？")) return false;
    resetReview();
  }
  // What was found for the question before does not belong to this one.
  if (!content.messages.length) {
    leftOut = [];
    if (picks.some(pick => pick.found)) invalidatePicks(pick => pick.found, "");
  }
  setView("review");
  remember();
  answers.begin(question, scope, topic, sought);
  listReviews();
  if (picks.length || !question) verifyReview();
  else answers.gather();
  render();
  $(question ? "workspace-title" : "review-question")?.focus();
  return true;
}

function gathered(items) {
  // Another search replaces what the one before found, but not what the person chose. A conversation keeps everything.
  if (!content.messages.length) {
    picks = picks.filter(pick => !pick.found);
    leftOut = [];
  }
  const rows = items.flatMap(item => item.paragraphs.map(({ section, paragraph, text }) => ({ kind: item.kind, id: item.id, rev: item.rev, section, index: paragraph,
    text: text.trim(), title: item.title, place: [item.category, item.source].filter(Boolean).join("，"), found: true })));
  if (rows.length && addPicks(rows)) return true;
  changedPicks(Boolean(content.messages.length));
  return false;
}

function changeMaterial(key, wanted) {
  if (wanted) {
    const entry = leftOut.find(group => group.key === key);
    const added = entry ? addPicks(entry.rows) : 0;
    if (added) {
      const rest = entry.rows.filter(row => !picks.includes(row));
      leftOut = leftOut.filter(group => group !== entry);
      if (rest.length) notify(`选材最多 ${mostPicks()} 段，这篇已加入 ${added} 段，还有 ${rest.length} 段没有加入。`, true);
    }
  } else if (mayDrop()) {
    const rows = picks.filter(pick => materialKey(pick) === key);
    if (content.messages.length) detachKeepingDraft();
    const kept = [...leftOut.filter(group => group.key !== key), { key, title: rows[0].title, place: rows[0].place, rows }];
    invalidatePicks(pick => rows.includes(pick), "");
    leftOut = kept;
  }
  render();
  [...$("main-list").querySelectorAll("[data-material]")].find(box => box.dataset.material === key)?.focus();
}

function renderAsk() {
  if (foregroundCheck === reviewTicket) return '<p class="empty muted" role="status">正在核对来源和权限…</p>';
  const groups = materials();
  const about = place => place ? `<small>${esc(place)}</small>` : "";
  const parts = ({ rows }) => rows.map(({ pick, index }) => `<div class="quote" id="material-${index}"><p class="muted">[${index + 1}] ${sectionName(pick.kind, pick.section)} · 第 ${pick.index + 1} 段</p>
    <blockquote class="review-quote">${esc(pick.text)}</blockquote><div class="actions">${button("看原文", "review-cite", index, "link")}${button("移除", "review-remove", index, "link")}</div></div>`).join("");
  const list = groups.map(group => `<div class="material"><label class="check"><input type="checkbox" data-material="${esc(group.key)}" checked ${answers.asking() ? "disabled" : ""}>
      <span><b>${esc(group.title || "资料")}</b>${about([group.place, `${group.rows.length} 段`].filter(Boolean).join("，"))}</span></label>
      <details data-parts="${esc(group.key)}" ${openParts.has(group.key) ? "open" : ""}><summary>查看段落</summary>${parts(group)}</details></div>`).join("") +
    leftOut.filter(group => !groups.some(({ key }) => key === group.key)).map(group => `<div class="material"><label class="check"><input type="checkbox" data-material="${esc(group.key)}" ${answers.asking() ? "disabled" : ""}>
      <span><b>${esc(group.title || "资料")}</b>${about([group.place, "不发送"].filter(Boolean).join("，"))}</span></label></div>`).join("");
  const kept = reviewTools();
  return `<div class="shelf-page ask-page"><p>${button("‹ 复盘", "view", "lookback", "link")}</p>${answers.turns(content)}
    ${reviewStatus ? `<p role="status">${esc(reviewStatus)}</p>` : ""}${answers.askForm(groups.length)}${content.messages.length ? answers.sendLine() : ""}
    ${groups.length || leftOut.length ? `<section class="look-block"><div class="day-head"><h2>${content.messages.length ? "使用的资料" : "将发送的资料"}</h2><small class="muted">${groups.length} 篇，${picks.length} 段</small></div>${list}</section>${content.messages.length ? "" : answers.sendLine()}` : ""}
    <section class="look-block"><h2>选材</h2><div class="actions">${button("按关键词找段落", "find-open")}${button("去书架选材", "view", "shelf")}
      ${picks.length ? `${answers.excerpt()}${button("清空选材", "review-clear")}` : ""}</div>
      <p class="muted">也可以打开一篇资料，在段落操作中选择「加入复盘」。摘录不调用模型，不计费。</p></section>
    ${kept ? `<details class="look-block" id="review-more" ${showsMore ? "open" : ""}><summary>标题、草稿和接力</summary>${kept}</details>` : ""}</div>`;
}
const openParts = new Set();
let showsMore = false;
document.addEventListener("toggle", ({ target }) => {
  if (target.id === "review-more") showsMore = target.open;
  if (target.dataset?.parts) openParts[target.open ? "add" : "delete"](target.dataset.parts);
}, true);

function askSide() {
  if (foregroundCheck === reviewTicket) return "";
  const sources = content.messages.length ? picks.map((pick, index) => `<button type="button" class="side-source" data-action="review-cite" data-value="${index}"><b>${index + 1}　${esc(pick.title || "资料")}</b>
    <small>${sectionName(pick.kind, pick.section)} · 第 ${pick.index + 1} 段</small></button>`).join("") : "";
  const recent = recentReviews.map((review, index) => `<button type="button" class="side-line" data-action="review-open" data-value="${index}"><span>${esc(review.title || "未命名")}</span></button>`).join("");
  return (sources ? `<section><div class="side-head"><h2>出处</h2></div>${sources}</section>` : "") +
    (recent ? `<section><div class="side-head"><h2>最近提问</h2></div>${recent}</section>` : "");
}

function renderReview() {
  if (asksHere()) return renderAsk();
  if (foregroundCheck === reviewTicket) return '<p role="status">正在核对来源和权限…</p>';
  const title = reportReady ? "摘录报告" : "本次选材";
  const cards = picks.map((p, i) => `<article class="review-card">
    <h3>[${i+1}] ${esc(p.title || readingKind(p.kind))}</h3>
    <p class="review-meta">${sectionName(p.kind, p.section)} · 第 ${p.index+1} 段</p>
    <blockquote class="review-quote">${esc(p.text)}</blockquote>
    <div class="actions">${reportReady ? button("回到原段", "review-cite", i) : ""}${button("移除", "review-remove", i)}</div>
  </article>`).join("");
  return `<section class="panel review-panel"><h2>${title} · ${picks.length} 段</h2>
    <p class="muted">按选材顺序摘录原文。${syncReview() ? "点击保存后跨端同步。" : "仅本次会话可见，刷新或断开后清空。"}摘录不调用模型，不计费。</p>
    ${answers.turns(content)}
    ${reviewStatus ? `<p role="status">${esc(reviewStatus)}</p>` : ""}
    ${answers.form(picks.length)}
    ${reviewTools()}
    ${picks.length ? `<div class="actions">${reportReady ? "" : button("生成摘录报告","review-build","","primary")}${answers.excerpt()}
        ${button("按关键词找段落","find-open")}
        ${button("继续选材","view","shelf")}${button("清空选材","review-clear")}</div>${cards}`
      : `${reviewDirty() ? "<p>未保存的标题和草稿仍在本页。重新选材后可保存。</p>" : ""}<p>打开一篇资料，在段落操作中选择「加入复盘」。</p><div class="actions">${button("去书架选材","view","shelf","primary")}${button("按关键词找段落","find-open")}</div>`}
  </section>`;
}

// An article that changed elsewhere still holds a chosen paragraph at its place. Only its revision moves on.
function followText(data) {
  for (const p of picks) {
    if (data?.kind === p.kind && data.id === p.id && Number.isSafeInteger(data.rev) && data.rev > p.rev && matchesPick({ ...p, rev: data.rev }, data)) p.rev = data.rev;
  }
}
function followSources(latest) {
  if (!Array.isArray(latest?.sources)) return;
  latest.sources.forEach((s, i) => {
    const p = picks[i];
    if (p && s?.kind === p.kind && s.id === p.id && s.section === p.section && s.paragraph === p.index && s.rev > p.rev &&
        canonicalReviewQuote(s.quote) === canonicalReviewQuote(p.text)) p.rev = s.rev;
  });
}

function matchesPick(p, data) {
  if (data?.kind !== p.kind || data.id !== p.id || data.rev !== p.rev ||
      typeof data[p.section] !== "string") return false;
  const paragraph = paragraphs(data[p.section])[p.index];
  return paragraph !== undefined && canonicalReviewQuote(paragraph) === canonicalReviewQuote(p.text);
}

// `readable` means the person can still open the source and only its text changed.
function invalidatePicks(predicate, reason, readable = false) {
  if (reason) leftOut = leftOut.filter(({ rows }) => !rows.some(predicate));
  if (!picks.some(predicate)) return;
  const keep = !reason || (readable && !reviewDeadline && reviewDirty());
  if (!keep && (savedReview || pendingReview || content.messages.length || content.draft)) { clearPrivateReview(true); return; }
  const asked = answers.asking(), talk = keep && reason ? unsavedTalk(true) : "";
  if (reason) answers.hide();
  if (keep) detachKeepingDraft();
  else detachReview();
  if (talk) content.draft = intoDraft(talk, content.draft);
  picks = picks.filter(p => !predicate(p));
  reportReady = false;
  reviewStatus = reason + lostWords(asked, talk);
  reviewTicket++;
}

async function citeReview(pick, control) {
  if (keeping) await keeping;
  if (!pick || !reviewAlive()) return;
  if (savedReview) {
    const ticket = reviewTicket;
    const current = () => ticket === reviewTicket && view === "review" && reviewAlive();
    try {
      const caps = await post("capabilities");
      if (!current() || !adoptCapabilities(caps) || !current()) return;
      const latest = await postReview("review_get", {target:savedReview.target});
      if (!current()) return;
      followSources(latest);
      if (latest.version !== savedReview.version || !sameSources(latest) ||
          snapshotOf(latest.content) !== savedReview.snapshot) return reviewDirty() || answers.asking() ? verifyReview() : clearPrivateReview();
    } catch (error) {
      if (!current()) return;
      if (error.status === 401) return disconnect("请重新连接。",true);
      return connectionFailure(error) ? keepReviewOffline() : clearPrivateReview(error.changed);
    }
  }
  openReader(pick.kind, control, pick);
}

async function verifyReview(build = false, background = false) {
  if (background && (keeping || foregroundCheck === reviewTicket)) return;
  if (keeping) await keeping;
  const ticket = ++reviewTicket;
  const current = () => ticket === reviewTicket && view === "review" && reviewAlive();
  if (!background) {
    foregroundCheck = picks.length ? ticket : null;
    render();
    if (!picks.length) return;
  }
  if (savedReview) {
    try {
      let latest = await postReview("review_get",{target:savedReview.target});
      if (!current()) return;
      if (latest.version !== savedReview.version && pendingReview?.body) {
        // The newer version may be the save that this page has no answer for.
        await settlePending(postReview);
        if (!current()) return;
        latest = await postReview("review_get",{target:savedReview.target});
        if (!current()) return;
      }
      followSources(latest);
      if (latest.version === savedReview.version ? !sameSources(latest) ||
          snapshotOf(latest.content) !== savedReview.snapshot : !validSnapshot(latest)) return clearPrivateReview();
      if (latest.version !== savedReview.version) {
        if (!(reviewDirty() || answers.asking()) || !keepReviewCopy(latest)) return clearPrivateReview();
        background = false;
        foregroundCheck = ticket;
        render();
      }
    } catch (error) {
      if (!current()) return;
      if (error.status === 401) return disconnect("请重新连接。",true);
      return connectionFailure(error) ? keepReviewOffline() : clearPrivateReview(error.changed);
    }
  }
  const sources = new Map(picks.map(p => [readingKey(p.kind,p.id), p]));
  const verified = new Map();
  for (const [key, {kind,id}] of sources) {
    try {
      const data = await post("reader", {kind,id});
      if (!current()) return;
      followText(data);
      verified.set(key,data);
    } catch (error) {
      if (!current()) return;
      if (error.status === 401) return disconnect("会话已失效，请重新连接。",true);
      if (connectionFailure(error)) return keepReviewOffline();
      if (![403,404].includes(error.status)) {
        clearPrivateReview();
        $("main-list").innerHTML = empty("暂时无法核对来源","为了保护资料，选材已清空。恢复连接后请重新选择。",button("重试","view","review"));
        return;
      }
    }
  }
  if (!current()) return;
  foregroundCheck = null;
  const stale = p => !matchesPick(p, verified.get(readingKey(p.kind,p.id)));
  if (picks.some(stale)) {
    invalidatePicks(stale, "来源已更新或不可用，相关选材已移除，请重新选择。",
      picks.filter(stale).every(p => verified.has(readingKey(p.kind,p.id))));
    if (reading?.citation && !reading.report && stale(reading.citation)) {
      stopReading();
      $("dialog").close();
      $("dialog").replaceChildren();
    }
  } else if (background) {
    if (reviewStatus === reviewOffline) {
      reviewStatus = "";
      render();
    }
    if (again) keepAnswer();
    return;
  } else if (build) {
    for (const p of picks) p.title = verified.get(readingKey(p.kind,p.id)).title;
    reportReady = true;
    reviewStatus = "";
  }
  if (again) unkept = true;
  render();
  $("workspace-title").focus();
}

function releasePictures(reader) {
  for (const url of reader.pictures?.values() ?? []) URL.revokeObjectURL(url);
}

function stopReading() {
  if (reading) {
    clearTimeout(reading.timer);
    releasePictures(reading);
  }
  reading = null;
}

function clearReadingViews() {
  resetReview();
  shelfPage = null;
  recentReading = { items: [], loading: false, error: "" };
  documentAccess = { generation: 0, unavailable: new Map() };
  readingDrafts.clear();
  personalDrafts.clear();
  exact.forget();
  $("shelf-query").value = "";
  if (!reading) return;
  stopReading();
  if ($("dialog").open) $("dialog").close();
  $("dialog").replaceChildren();
}

const passages = text => (text ?? "").replace(/\r\n?/g, "\n").split(/\n[ \t]*\n+/).filter(p => p.trim());
const paragraphs = text => passages(text).map(p => p.trim());
const hasVersion = version => typeof version === "string" || Number.isInteger(version);
const markKey = (section, paragraph) => `${section}:${paragraph}`;
const sameReadingVersion = (a, b) => a.rev === b.rev && a.version === b.version;

function draftEntries(reader) {
  const { edits, pending, copies } = reader.draft;
  return reader.data ? copies : [...copies, ...(pending?.changes ?? []), ...edits.values()];
}

function draftCopies(reader) {
  const entries = draftEntries(reader);
  if (!entries.length) return "";
  return `<details class="reader-drafts" ${reader.data ? "" : "open"}>
    <summary>${reader.data ? "版本冲突 · 仅供复制的批注与标记" : "未发送的批注与标记"}</summary>
    ${entries.map(({ section, paragraph, note, removed }, index) => `<label>
      ${sectionName(reader.kind, section)} · 第 ${paragraph + 1} 段${removed ? " · 移除标记" : note ? "" : " · 划线"}
      ${note ? `<textarea rows="2" readonly aria-label="可复制的批注草稿" data-draft-copy="${index}"></textarea>` : ""}
    </label>`).join("")}
    ${reader.data && reader.draft.copies.length ? button("清除已保留的记录", "reader-clear-copies") : ""}
  </details>`;
}

function fillDraftCopies(reader) {
  const entries = draftEntries(reader);
  for (const field of $("dialog").querySelectorAll("[data-draft-copy]")) field.value = entries[field.dataset.draftCopy].note;
}

// The reader takes the place of the page beside the side bar. Every other dialog lies above the page.
function readerPage(html) {
  showDialog(true, `${html}<div class="feedback" role="status" data-dialog-feedback hidden></div>`);
}

function readerMessage(message, actions = "", reader = null) {
  readerPage(`<div class="reader-message"><h2 id="dialog-title">阅读器</h2><p role="status">${esc(message)}</p>${reader ? draftCopies(reader) : ""}
    <div class="actions">${button("返回列表", "close")}${actions}</div></div>`);
  if (reader) fillDraftCopies(reader);
  $("dialog-title").setAttribute("tabindex", "-1");
  $("dialog-title").focus();
}

const personalFlags = { starred: "星标", read: "已读", later: "稍后再读" };
const personalLabels = { ...personalFlags, tags: "标签", remark: "备注" };
// Unsaved edits by reading key. They outlive the reader and are cleared with the session or the access right.
const personalDrafts = new Map();
const personalForm = fields => ({ ...fields, tags: fields.tags.join("\n") });
const canSyncPersonal = () => hasContinuity("personal");
const validTags = tags => Array.isArray(tags) && tags.length <= 50 && new Set(tags).size === tags.length &&
  tags.every(tag => typeof tag === "string" && tag.trim() && [...tag].length <= 64);

function personalControls(state) {
  if (!state) return "";
  const { draft, busy, message, conflicts = [] } = state;
  return `<p role="status" id="reader-personal-status">${esc(message)}</p>
    ${conflicts.length ? `<ul id="reader-personal-conflicts">${conflicts.map(([key, value]) =>
      `<li>另一端的${personalLabels[key]}：${esc(typeof value === "boolean" ? (value ? "已勾选" : "未勾选") : value || "（空）")}</li>`).join("")}</ul>` : ""}
    ${draft ? `<form id="reader-personal-form" aria-label="个人阅读状态">
      <fieldset ${busy ? "disabled" : ""}>
        ${Object.entries(personalFlags).map(([key, label]) =>
          `<label><input id="reader-personal-${key}" type="checkbox"> ${label}</label>`).join("")}
        <label>标签（每行一个）<textarea id="reader-personal-tags"></textarea></label>
        <label>备注<textarea id="reader-personal-remark"></textarea></label>
        <button type="submit">保存个人状态</button>
      </fieldset>
    </form>` : busy ? "" : button("重新读取个人状态", "reader-personal-reload")}`;
}

function renderPersonal(reader) {
  const panel = $("reader-personal");
  if (reading !== reader || !panel) return;
  panel.innerHTML = personalControls(reader.personal);
  showPanels(reader);
  const draft = reader.personal?.draft;
  if (!draft) return;
  for (const key of Object.keys(personalFlags)) $("reader-personal-" + key).checked = draft[key];
  $("reader-personal-tags").value = draft.tags;
  $("reader-personal-remark").value = draft.remark;
}

function personalChanges({ draft, fields }) {
  const { tags, remark, ...flags } = draft;
  const editedTags = tags === fields.tags.join("\n") ? fields.tags :
    [...new Set(tags.split(/\r?\n/).map(tag => tag.trim()).filter(Boolean))];
  const values = { ...flags, tags: editedTags, remark };
  const set = {}, remove = [];
  for (const [key, value] of Object.entries(values)) {
    if (JSON.stringify(fields[key]) === JSON.stringify(value)) continue;
    if ((key === "tags" || key === "remark") && !value.length) remove.push(key);
    else set[key] = value;
  }
  return { values, set, remove, dirty: Object.keys(set).length > 0 || remove.length > 0 };
}

function retainPersonal(reader, state) {
  if (personalChanges(state).dirty) personalDrafts.set(reader.key,
    { base: personalForm(state.fields), draft: { ...state.draft }, conflicts: new Set(state.conflicts?.map(([key]) => key)) });
  else personalDrafts.delete(reader.key);
}

// Reapply the edits to the latest saved state and list the fields that another device also changed.
function restorePersonal(reader, state) {
  const latest = personalForm(state.fields);
  const held = personalDrafts.get(reader.key);
  state.draft = latest;
  state.conflicts = [];
  if (!held) return;
  state.draft = { ...latest };
  for (const key of Object.keys(personalLabels)) {
    if (held.draft[key] === held.base[key]) continue;
    state.draft[key] = held.draft[key];
    if (latest[key] !== held.draft[key] && (latest[key] !== held.base[key] || held.conflicts.has(key))) {
      state.conflicts.push([key, latest[key]]);
    }
  }
  retainPersonal(reader, state);
}

function updatePersonalDraft(reader, state) {
  for (const key of Object.keys(personalFlags)) state.draft[key] = $("reader-personal-" + key).checked;
  state.draft.tags = $("reader-personal-tags").value;
  state.draft.remark = $("reader-personal-remark").value;
  state.leave = false;
  retainPersonal(reader, state);
  showPanels(reader);
}

function personalScope(reader, state) {
  return reading === reader && reader.personal === state && reader.data?.rev === state.rev &&
    $("dialog").open && canSyncPersonal();
}

async function checkPersonalIdentity(reader, state) {
  if (!personalScope(reader, state)) return false;
  const caps = await post("capabilities");
  return personalScope(reader, state) && adoptCapabilities(caps) && personalScope(reader, state);
}

function personalFailure(reader, state, error) {
  if (!personalScope(reader, state)) return;
  if ([401, 403, 404].includes(error.status)) return failReader(reader, error);
  state.message = errorText(error);
}

async function loadPersonal(reader, message = "") {
  if (reading !== reader || !Number.isSafeInteger(reader.data?.rev) || reader.data.rev < 0 || !canSyncPersonal()) return;
  const target = { kind: reader.kind, id: reader.id };
  const state = { rev: reader.data.rev, busy: true, message: "正在读取个人状态…" };
  reader.personal = state;
  renderPersonal(reader);
  try {
    const reply = await post("personal_get", { target });
    const { version, fields } = reply;
    if (!await checkPersonalIdentity(reader, state)) return;
    if (!Number.isSafeInteger(version) || version < 0 || !fields || typeof fields !== "object" || Array.isArray(fields) ||
        Object.keys(personalFlags).some(key => Object.hasOwn(fields, key) && typeof fields[key] !== "boolean") ||
        (Object.hasOwn(fields, "tags") && !validTags(fields.tags)) ||
        (Object.hasOwn(fields, "remark") && (typeof fields.remark !== "string" || [...fields.remark].length > 4000))) {
      throw new APIError(502, "个人状态格式不匹配");
    }
    const values = Object.fromEntries(Object.keys(personalFlags).map(key => [key, fields[key] === true]));
    exact.adopt(reader, reply);
    state.version = version;
    state.fields = { ...values, tags: fields.tags ?? [], remark: fields.remark ?? "" };
    restorePersonal(reader, state);
    state.message = state.conflicts.length ? "另一端也改了下列内容，已读取最新版。你的修改已保留，请核对后再保存。" :
      personalDrafts.has(reader.key) ? "已恢复未保存的修改。" : message;
  } catch (error) {
    personalFailure(reader, state, error);
  } finally {
    state.busy = false;
    // Unsaved edits need a decision, so they are not left behind a closed panel.
    if (personalDrafts.has(reader.key)) reader.panel = "personal";
    if (personalScope(reader, state)) renderPersonal(reader);
  }
}

async function savePersonal(reader) {
  const state = reader?.personal;
  if (!state?.draft || state.busy || reader.returning || !personalScope(reader, state)) return false;
  // Both count on the same version.
  await exact.idle(reader);
  if (state.busy || reader.returning || !personalScope(reader, state)) return false;
  updatePersonalDraft(reader, state);
  const { values, set, remove, dirty } = personalChanges(state);
  if (!validTags(values.tags) || [...values.remark].length > 4000) {
    $("reader-personal-status").textContent = "最多 50 个标签，每个最多 64 字，备注最多 4000 字。";
    return false;
  }
  if (!dirty) return true;
  const target = { kind: reader.kind, id: reader.id };
  const payload = { target, sourceRev: state.rev, baseVersion: state.version, set, remove };
  const key = JSON.stringify(payload);
  if (state.pending?.key !== key) state.pending = { key, request: crypto.randomUUID() };
  state.busy = true;
  let settle;
  state.saving = new Promise(resolve => { settle = resolve; });
  state.message = "正在保存个人状态…";
  renderPersonal(reader);
  try {
    if (!await checkPersonalIdentity(reader, state)) return false;
    const { version } = await post("personal_patch", { ...payload, request: state.pending.request });
    if (!await checkPersonalIdentity(reader, state)) return false;
    if (!Number.isSafeInteger(version) || version <= payload.baseVersion) throw new APIError(502, "个人状态保存回执格式不匹配");
    exact.advance(reader, payload.baseVersion, version);
    state.version = version;
    state.fields = values;
    state.draft.tags = values.tags.join("\n");
    state.pending = null;
    state.conflicts = [];
    personalDrafts.delete(reader.key);
    shelf.note(reader.kind, reader.id, values);
    state.message = "个人状态已保存。";
    return true;
  } catch (error) {
    if (!personalScope(reader, state)) return;
    if (error.status === 409) {
      try {
        const latest = await post("reader", target);
        if (!personalScope(reader, state)) return;
        if (latest.kind !== target.kind || latest.id !== target.id || latest.rev !== state.rev) {
          return failReader(reader, new APIError(409, "资料已更新，请重新打开"));
        }
        await loadPersonal(reader, "个人状态已更新，已读取最新版，请核对后重新编辑。");
        return false;
      } catch (failure) {
        personalFailure(reader, state, failure);
      }
    } else personalFailure(reader, state, error);
  } finally {
    state.busy = false;
    settle();
    if (personalScope(reader, state)) renderPersonal(reader);
  }
}

async function loadReader(reader) {
  clearTimeout(reader.timer);
  reader.accessVerified = false;
  reader.data = null;
  reader.personal = null;
  reader.marks = null;
  reader.sections = null;
  reader.editing = null;
  reader.share = null;
  reader.related = null;
  reader.contents = null;
  reader.returning = false;
  reader.next = null;
  // The document may have changed. What was prepared for the last version must not stand in for the new one.
  releasePictures(reader);
  reader.pictures = reader.outlines = reader.shown = reader.exactMaps = reader.exactDrawn = null;
  readerMessage("正在打开资料…");
  try {
    const { kind, id } = reader;
    let response;
    try {
      response = await post("reader", { kind, id });
    } catch (error) {
      if (kind !== "doc" || !unknownOperation(error)) throw error;
      if (reading !== reader || !$("dialog").open) return;
      invalidatePicks(p => p.kind === kind && p.id === id, "服务无法核对原段，请重新选材。");
      render();
      if (reading !== reader) return;
      if (draftEntries(reader).length || reader.draft.pending) throw new APIError(502, "服务无法校验待保存草稿的访问权限");
    }
    if (reading !== reader || !$("dialog").open) return;
    followText(response);
    if (response && picks.some(p => p.kind === kind && p.id === id && !matchesPick(p,response))) {
      invalidatePicks(p => p.kind === kind && p.id === id, "来源已更新，请重新选材。", true);
      render();
      if (reading !== reader) return;
    }
    if (reader.citation && !reader.report && !reviewAlive()) return;
    if (reader.citation && !matchesPick(reader.citation,response)) {
      invalidatePicks(p => p.kind === kind && p.id === id, "来源已更新，请重新选材。", true);
      render();
      return readerMessage("来源已更新，无法定位原段，请重新选材。");
    }
    if (kind === "doc" && !response) {
      const doc = await post("read", { id });
      if (reading !== reader || !$("dialog").open) return;
      if (typeof doc.body !== "string") throw new APIError(502, "文档格式不匹配");
      modal(doc.title || "私人文档", `<pre tabindex="0">${esc(doc.body)}</pre>`);
      return;
    }
    if (response.kind !== kind || response.id !== id || !hasVersion(response.rev) || !hasVersion(response.version) ||
        !Array.isArray(response.marks) || (response.body != null && typeof response.body !== "string") ||
        (response.summary != null && typeof response.summary !== "string")) {
      throw new APIError(502, "阅读内容格式不匹配");
    }
    reader.accessVerified = true;
    preserveConflictingDrafts(reader, response);
    if (reader.draft.pending) {
      showPendingSave(reader);
      return;
    }
    reader.data = response;
    reader.sections = { body: paragraphs(response.body), summary: kind === "job" || reader.citation?.section === "summary" ? paragraphs(response.summary) : [] };
    const { body, summary } = reader.sections;
    reader.section = summary.length && (response.section === "summary" || !body.length) ? "summary" : "body";
    reader.paragraph = Math.min(Math.max(0, Number.isInteger(response.paragraph) && response.section === reader.section ?
      response.paragraph : 0), Math.max(0, reader.sections[reader.section].length - 1));
    if (reader.citation) {
      reader.section = reader.citation.section;
      reader.paragraph = reader.citation.index;
    }
    if (reader.resume && reader.sections[reader.resume.section]?.length > reader.resume.paragraph) {
      ({ section: reader.section, paragraph: reader.paragraph } = reader.resume);
    }
    reader.positions = { body: 0, summary: 0, [reader.section]: reader.paragraph };
    reader.savedSection = reader.section;
    reader.savedParagraph = reader.paragraph;
    reader.marks = response.marks;
    renderReader(reader);
    if (reader.panel === "share") access.openShare(reader);
    void loadReaderPictures(reader);
    if (reader.resume?.message) {
      notify(reader.resume.message);
      $("dialog").querySelector("[data-dialog-feedback]").innerHTML += ` ${button("查看", "inv-open", reader.resume.project)}`;
    }
    loadPersonal(reader);
    loadPublicMarks(reader);
    shelf.related(reader, () => drawRelated(reader));
  } catch (error) {
    if (reading === reader && $("dialog").open) failReader(reader, error);
  }
}

function failReader(reader, error) {
  if (error.status === 401) return disconnect("会话已失效，请重新连接。", true);
  if ([403, 404].includes(error.status)) return discardUnavailableReading(reader.kind, new Set([reader.id]));
  clearTimeout(reader.timer);
  reader.accessVerified = false;
  reader.data = null;
  reader.personal = null;
  reader.marks = null;
  reader.sections = null;
  reader.editing = null;
  reader.returning = false;
  reader.next = null;
  readerMessage(errorText(error), button("重新打开", "reader-reload"));
}

// `report` is the report that led to this citation.
function openReader(kind, control, citation = null, resume = null, report = "") {
  if (capabilities?.reading !== true) return;
  stopReading();
  const id = citation?.id ?? control.dataset.value;
  const key = readingKey(kind, id);
  const draft = readingDrafts.get(key) ?? { edits: new Map(), pending: null, copies: [] };
  const reader = { kind, id, key, draft, opener: resume ? resume.opener : $("dialog").contains(control) ? null : control, citation, resume, report };
  reading = reader;
  loadReader(reader);
}

// Marks and quotes keep the stored text. Only the display turns Markdown into headings, links, tables and pictures.
const readerView = globalThis.createReaderText();
const layout = readerView.load();
readerView.apply(layout, document.documentElement.style);

function outlineOf(reader, section) {
  reader.outlines ??= {};
  return reader.outlines[section] ??= { ...readerView.survey(reader.sections[section]), indented: passages(reader.data[section]) };
}

function readerHTML(reader, index) {
  const { section, sections } = reader;
  reader.shown ??= {};
  const outline = outlineOf(reader, section);
  const shown = reader.shown[section] ??= [];
  return shown[index] ??= readerView.html(sections[section], index, outline, reader.pictures);
}

const paragraphBlock = index => $(`reader-p-${index}`);
const counterparts = new WeakMap();
const outOfSight = block => block.classList.contains("reader-away") || block.classList.contains("reader-meta");
// The paragraph itself, or the translation beside it when its own language is hidden.
function nearestShown(block) {
  if (!block || !outOfSight(block)) return block;
  const partner = counterparts.get(block);
  if (partner && !outOfSight(partner)) return partner;
  let next = block;
  while (next && outOfSight(next)) next = next.nextElementSibling;
  return next ?? block;
}

// Finds the translated pairs of the section on screen and hides the language that is not wanted.
function showLanguage(reader) {
  const blocks = [...$("reader-scroll").querySelectorAll(".reader-text > *")];
  const found = readerView.pairs(blocks, reader.kind === "job");
  const { language } = layout;
  // A quoted passage must stay visible, whatever the language.
  const cited = reader.citation?.section === reader.section ? paragraphBlock(reader.citation.index) : null;
  for (const [original, translated] of found) {
    original.classList.add("reader-original-text");
    translated.classList.add("reader-translation");
    const [source, target] = [original, translated].map(entry => entry.closest(".reader-paragraph"));
    counterparts.set(source, target);
    counterparts.set(target, source);
    original.lang = "en";
    translated.lang = "zh";
    original.classList.toggle("reader-other", language === "zh" && !cited?.contains(original));
    translated.classList.toggle("reader-other", language === "en" && !cited?.contains(translated));
  }
  for (const block of $("reader-scroll").querySelectorAll(".reader-paragraph")) {
    const text = block.querySelector(".reader-text");
    // Also true for a paragraph that shows nothing, such as a list of link addresses.
    const hidden = [...text.children].every(entry => entry.classList.contains("reader-other")) &&
      (text.children.length > 0 || !text.textContent.trim());
    // Its own notes stay readable without the text.
    block.classList.toggle("reader-away", hidden && !block.querySelector(".reader-note, #reader-note-form"));
  }
  $("reader-language").hidden = !found.length;
  $("reader-scroll").classList.toggle("reader-only-zh", found.length > 0 && language === "zh");
  for (const control of $("reader-language").querySelectorAll("button")) {
    control.setAttribute("aria-pressed", String(control.dataset.value === language));
  }
}

// Changes the display and keeps the line that is at the top of the page.
function keepPlace(reader, change) {
  const pane = $("reader-scroll");
  const edge = pane.getBoundingClientRect().top;
  const top = pane.scrollTop > 0 ? [...pane.querySelectorAll("[data-paragraph]")]
    .find(block => !outOfSight(block) && block.getBoundingClientRect().bottom > edge + 1) : null;
  const before = top?.getBoundingClientRect();
  // Above the first paragraph stand the title and other parts. They keep their distance.
  const gap = before ? Math.max(0, before.top - edge) : 0;
  const read = before ? Math.max(0, (edge - before.top) / Math.max(1, before.height)) : 0;
  change();
  if (top) {
    const after = nearestShown(top).getBoundingClientRect();
    pane.scrollTop += after.top + after.height * read - gap - pane.getBoundingClientRect().top;
  }
  reader.scrollTop = pane.scrollTop;
}

function changeLayout(reader, key, value) {
  const next = readerView.checked(key, value);
  if (next === undefined) return;
  layout[key] = next;
  readerView.save(layout);
  keepPlace(reader, () => {
    readerView.apply(layout, document.documentElement.style);
    if (key === "language") {
      showLanguage(reader);
      showPanels(reader); // The 目录 lists the headings of the language on screen.
    }
  });
  showLayout();
}

const layoutNames = { body: "正文字体", heading: "标题字体", scale: "标题大小", gap: "段间距", align: "正文对齐",
  size: "正文字号", line: "行距", width: "正文宽度" };
const layoutUnit = { size: "点", line: "倍", width: "点" };
const layoutPanel = () => `<section id="reader-layout" class="reader-panel" aria-label="阅读版式" hidden>
  ${["body", "size", "line", "gap", "width", "align", "heading", "scale"].map(key => {
    if (!readerView.ranges[key]) return `<label>${layoutNames[key]}<select data-layout="${key}">
      ${readerView.choices[key][0].map(([value, name]) => option(value, name)).join("")}</select></label>`;
    const [low, high, step] = readerView.ranges[key];
    return `<label><span>${layoutNames[key]} <output data-layout-value="${key}"></output></span>
      <input type="range" data-layout="${key}" min="${low}" max="${high}" step="${step}"></label>`;
  }).join("")}
  <div class="actions"><small>只保存在这个浏览器。</small>${button("恢复默认", "reader-layout-reset")}</div></section>`;

function showLayout() {
  for (const field of $("dialog").querySelectorAll("[data-layout]")) {
    if (field.value !== String(layout[field.dataset.layout])) field.value = String(layout[field.dataset.layout]);
  }
  for (const text of $("dialog").querySelectorAll("[data-layout-value]")) {
    const key = text.dataset.layoutValue;
    text.textContent = `${key === "line" ? layout[key].toFixed(2) : layout[key]} ${layoutUnit[key]}`;
  }
}

// In a wide window the contents and the notes stand beside the text. Otherwise a button opens the contents, and the notes follow the text.
// The side bar takes 212 pixels of the window.
const sideFits = () => !document.body.classList.contains("focused") &&
  !matchMedia(`(max-width: ${document.body.classList.contains("alone") ? 899 : 1111}px)`).matches;
const sideShown = () => sideFits() && layout.side === "on";

function placeSide() {
  const side = $("reader-side"), shown = sideShown();
  for (const id of ["reader-outline", "reader-marks", "reader-remarks"]) {
    const part = $(id), outline = id === "reader-outline", home = shown ? side : outline ? $("reader-scroll").parentNode : $("reader-notes");
    if (part.parentNode === home) continue;
    const held = part.contains(document.activeElement) ? document.activeElement : null;
    if (outline) part.classList.toggle("reader-panel", !shown);
    if (home === $("reader-scroll").parentNode) $("reader-scroll").before(part);
    else home.append(part);
    held?.focus({ preventScroll: true });
  }
  side.hidden = !shown;
  $("reader-scroll").classList.toggle("with-side", shown);
  const toggle = $("reader-side-toggle");
  toggle.hidden = !sideFits();
  toggle.setAttribute("aria-pressed", String(shown));
}

// The window, the focus mode or the person changed whether there is a column. The notes in the text go to it or come back.
function changeSide(reader, change = () => {}) {
  if (!reader?.data || !$("reader-side")) return change();
  keepPlace(reader, () => {
    change();
    if (sideShown() === !$("reader-side").hidden) return showPanels(reader);
    showPanels(reader);
    exact.redraw(reader);
    showLanguage(reader);
  });
}
window.addEventListener("resize", () => { if (reading?.data && ($("reader-side")?.hidden === sideShown() || $("reader-side-toggle")?.hidden === sideFits())) changeSide(reading); });

// One panel at a time, so that the text keeps most of the window.
function showPanels(reader) {
  placeSide();
  const beside = sideShown();
  if (beside && reader.panel === "outline") reader.panel = null;
  const available = Boolean(reader.personal);
  if (!available && reader.panel === "personal") reader.panel = null;
  if (!access.shares(reader) && reader.panel === "share") reader.panel = null;
  if (!answers.isReport(reader) && reader.panel === "basis") reader.panel = null;
  for (const [name, id] of [["outline", "reader-outline"], ["basis", "reader-basis"], ["layout", "reader-layout"], ["personal", "reader-personal"], ["share", "reader-share"], ["more", "reader-more"]]) {
    const control = $(`${id}-toggle`);
    if (!control) return;
    $(id).hidden = reader.panel !== name && !(beside && name === "outline");
    if (name === "outline" && !$(id).hidden) drawOutline(reader);
    if (name === "basis" && reader.panel === name) {
      $(id).innerHTML = answers.basisPanel(reader);
      if (!reader.basis) answers.loadBasis(reader);
    }
    control.setAttribute("aria-expanded", String(reader.panel === name));
  }
  $("reader-basis-toggle").hidden = !answers.isReport(reader);
  $("reader-outline-toggle").hidden = beside || headingsOf(reader).length + Number(!$("reader-related").hidden) < 2;
  $("reader-marks").hidden = !exact.available(reader);
  exact.toggle(reader);
  drawRemarks(reader);
  showFlags(reader);
  const toggle = $("reader-personal-toggle");
  toggle.hidden = !available;
  $("reader-share-toggle").hidden = !access.shares(reader);
  const { draft, fields, message } = reader.personal ?? {};
  const set = fields ? Object.entries(personalFlags).filter(([key]) => fields[key]).map(([, name]) => name) : [];
  toggle.textContent = ["个人状态", ...(personalDrafts.has(reader.key) ? ["未保存"] : set),
    ...(!draft && message && !reader.personal.busy ? ["读取失败"] : [])].join(" · ");
  $("reader-more-toggle").textContent = editor.drafted(reader.id) ? "更多 · 有未保存的修改" : personalDrafts.has(reader.key) ? "更多 · 未保存" : "更多";
}

// The headings of both parts of an episode, whichever is on screen, so that the list stays the same.
// In a bilingual text only those of the chosen language.
function headingsOf(reader) {
  if (!reader.data) return [];
  reader.contents ??= {};
  return reader.contents[layout.language] ??= ["summary", "body"].flatMap(section => {
    if (!reader.sections[section].some(text => /^[ \t>*+\-\d.)]*#{1,4}[ \t]|[=-][ \t]*$|<h[1-4]/im.test(text))) return [];
    const parts = reader.sections[section].map((_, index) => {
      const part = document.createElement("template");
      part.innerHTML = readerView.html(reader.sections[section], index, outlineOf(reader, section), reader.pictures);
      return part.content;
    });
    const hidden = new Set(layout.language === "both" ? [] :
      readerView.pairs(parts.flatMap(part => [...part.children]), reader.kind === "job").map(pair => pair[layout.language === "zh" ? 0 : 1]));
    return parts.flatMap((part, paragraph) => [...part.querySelectorAll("h1, h2, h3, h4")]
      .map((element, nth) => ({ section, paragraph, nth, level: Number(element.nodeName[1]), name: element.textContent.trim(), element }))
      .filter(({ element, name }) => name && ![...hidden].some(block => block.contains(element)))
      .map(({ element, ...heading }) => heading));
  });
}

// The last entry leads to the articles at the end of the text.
function drawOutline(reader) {
  const place = $("reader-outline"), headings = headingsOf(reader);
  const both = reader.sections.summary.length > 0 && reader.sections.body.length > 0;
  const top = Object.fromEntries(["summary", "body"].map(section => [section, Math.min(...headings.filter(heading => heading.section === section).map(({ level }) => level))]));
  const row = (level, name, value) => `<li data-level="${level}">${button(name, "reader-heading", value, "link")}</li>`;
  const rows = ["summary", "body"].flatMap(section => [
    ...(both ? [row(0, sectionName(reader.kind, section), section)] : []),
    ...headings.flatMap((heading, index) => heading.section === section ? [row(heading.level - top[section] + Number(both), heading.name, index)] : [])]);
  if (!$("reader-related").hidden) rows.push(row(0, "相关推荐", "related"));
  const html = `<h3>目录</h3>${rows.length ? `<ol class="outline">${rows.join("")}</ol>` : '<p class="muted">这篇没有小标题。</p>'}`;
  if (place.drawn !== html || !place.childNodes.length) {
    const held = place.contains(document.activeElement) ? document.activeElement.dataset.value : undefined;
    place.innerHTML = place.drawn = html;
    if (held !== undefined) [...place.querySelectorAll("button")].find(entry => entry.dataset.value === held)?.focus({ preventScroll: true });
  }
  showPlace(reader);
}

// Marks the entry of the part being read. After a press that entry stays marked until the person moves on.
function showPlace(reader) {
  const pane = $("reader-scroll"), list = $("reader-outline");
  if (!pane || list.hidden) return;
  const edge = pane.getBoundingClientRect().top + 150, passed = block => block && block.getBoundingClientRect().top < edge;
  const { section } = reader;
  let now = reader.aimed;
  if (now === undefined) {
    const at = headingsOf(reader).findLastIndex(heading => heading.section === section && passed(paragraphBlock(heading.paragraph)));
    now = at < 0 ? section : String(at);
    const related = $("reader-related");
    if (!related.hidden && pane.scrollTop > 4 && (passed(related) || pane.scrollTop + pane.clientHeight >= pane.scrollHeight - 4)) now = "related";
  }
  for (const entry of list.querySelectorAll("button")) {
    if (entry.dataset.value === now) entry.setAttribute("aria-current", "true");
    else entry.removeAttribute("aria-current");
  }
}

function goToHeading(reader, value) {
  const heading = headingsOf(reader)[Number(value)];
  const section = value === "summary" || value === "body" ? value : heading?.section;
  if (section && section !== reader.section) {
    if (!reader.sections[section].length) return;
    reader.editing = null;
    reader.section = section;
    setReadingPosition(reader, heading?.paragraph ?? 0);
    renderReader(reader);
  }
  const target = value === "related" ? $("reader-related").querySelector("h2") : !heading ? $("dialog-title") :
    paragraphBlock(heading.paragraph)?.querySelectorAll(".reader-text :is(h1, h2, h3, h4)")[heading.nth];
  if (!target) return;
  target.scrollIntoView?.({ block: "start" });
  target.tabIndex = -1;
  target.focus({ preventScroll: true });
  reader.aimed = value;
  showPlace(reader);
}

// Notes on whole paragraphs, which the service keeps apart from those on words.
function drawRemarks(reader) {
  const place = $("reader-remarks"), marks = [...reader.marks].sort((a, b) =>
    Number(a.section === "body") - Number(b.section === "body") || a.paragraph - b.paragraph);
  place.hidden = !marks.length;
  const html = marks.length ? `<h3>整段批注 ${marks.length}</h3><ul>${marks.map(({ section, paragraph, note }) =>
    `<li>${readerView.quote({ words: reader.sections[section]?.[paragraph] ?? "", note: note ?? "", go: ["reader-remark", `${section}:${paragraph}`], missing: "原文已不在文章里" })}</li>`).join("")}</ul>` : "";
  if (place.drawn === html) return;
  const held = place.contains(document.activeElement) ? document.activeElement.dataset.value : undefined;
  place.innerHTML = place.drawn = html;
  if (held !== undefined) [...place.querySelectorAll("button")].find(entry => entry.dataset.value === held)?.focus({ preventScroll: true });
}

// 「20261226_标题」, as the files of the library are named. `day` is a date as written or a Date; today without one.
function fileStem(title, day) {
  const written = typeof day === "string" && day.match(/(\d{4})\D{0,3}?(\d{1,2})\D{0,3}?(\d{1,2})/);
  const date = day instanceof Date ? day : written ? new Date(written[1], written[2] - 1, written[3]) : new Date();
  const stamp = date.getFullYear() * 10000 + (date.getMonth() + 1) * 100 + date.getDate();
  const name = title.trim().replace(/\.md$/i, "")
    .replace(/^(\d{4})[-.]?(\d{2})[-.]?(\d{2})(?:[_\s]+|$)/, (all, y, m, d) => y + m + d === String(stamp) ? "" : all)
    .replace(/[\\/:*?"<>|#^[\]\u200b\p{Cc}]/gu, " ").replace(/\s+/g, " ").replace(/^[. ]+|[. ]+$/g, "");
  return `${stamp}_${Array.from(name).slice(0, 60).join("").trim() || "未命名"}`;
}

// The text as it is kept: both parts of an episode, or the article.
const saveText = (name, text) => download(text, name + ".md", "text/markdown;charset=utf-8");

function notesText(reader) {
  const quote = text => text.split(/\r\n?|\n/).map(line => "> " + line).join("\n");
  // Marks on words and marks on whole paragraphs are kept apart by the service.
  const rows = [...(exact.list(reader) ?? []),
    ...(reader.marks ?? []).map(({ section, paragraph, note }) => ({ quote: reader.sections[section]?.[paragraph] ?? "", note }))];
  return rows.length ? "---\n\n## 我的划线和笔记\n\n" + rows.map(({ quote: words, note }) =>
    [words ? quote(words) : "", note ? `**笔记**\n\n${note}` : ""].filter(Boolean).join("\n\n")).join("\n\n") : "";
}

function downloadText(reader, withNotes) {
  if (!reader?.data) return;
  if (withNotes && hasContinuity("exactMarks") && !exact.list(reader)) return notify("划线和笔记还没有读到，请稍后再下载。", true);
  const { kind, data } = reader;
  const parts = [`# ${data.title || readingKind(kind)}`, ...(kind === "job" && data.summary?.trim() ? ["## 小结", data.summary, "## 整理稿"] : []), data.body ?? "", withNotes ? notesText(reader) : ""];
  const notes = withNotes && notesText(reader);
  const day = reader.dated || (data.updated > 0 ? new Date(data.updated * 1000) : undefined);
  saveText(fileStem(data.title || readingKind(kind), day) + (notes ? "（含私人批注）" : ""), parts.filter(part => part.trim()).join("\n\n") + "\n");
}

const flagWords = { starred: ["加星标", "取消星标"], later: ["稍后再读", "移出稍后再读"], read: ["标为读过", "标为没读"] };
function showFlags(reader) {
  const { draft, busy: saving, conflicts } = reader.personal ?? {};
  for (const control of $("dialog").querySelectorAll('[data-action="reader-flag"]')) {
    const flag = control.dataset.value, on = draft?.[flag] === true;
    control.hidden = !draft;
    control.disabled = Boolean(saving || conflicts?.length);
    control.setAttribute("aria-pressed", String(on));
    const word = flagWords[flag][Number(on)];
    if (flag !== "starred") control.textContent = word;
    else { control.title = word; control.setAttribute("aria-label", word); }
  }
}
// One click saves. It takes along what stands unsaved in the form, which belongs to the same record.
async function toggleFlag(reader, flag) {
  const state = reader?.personal;
  if (!state?.draft || state.busy || reader.returning || !Object.hasOwn(personalFlags, flag)) return;
  $(`reader-personal-${flag}`).checked = !state.draft[flag];
  updatePersonalDraft(reader, state);
  if (await savePersonal(reader)) return;
  if (reading === reader && reader.data && reader.personal === state) {
    reader.panel = "personal";
    showPanels(reader);
  }
}

const pictureTypes = [[/\.jpe?g$/i, "image/jpeg"], [/\.png$/i, "image/png"], [/\.webp$/i, "image/webp"], [/\.gif$/i, "image/gif"]];
const pictureAddress = (type, data) => URL.createObjectURL(new Blob([Uint8Array.from(atob(data), char => char.charCodeAt(0))], { type }));

const showsPicture = text => /!\[[^\]\n]*\]\(<?attachments\/|!\[\[/.test(text);

// The reading reply has no attachments, so an article with pictures is read once more.
async function loadReaderPictures(reader) {
  if (reader.kind !== "doc" || reader.pictures || !showsPicture(reader.data?.body ?? "")) return;
  const found = reader.pictures = new Map();
  try {
    const doc = await post("read", { id: reader.id });
    if (reading !== reader || reader.pictures !== found || doc.rev !== reader.data?.rev || !Array.isArray(doc.attachments)) return;
    for (const { name, data } of doc.attachments) {
      const type = pictureTypes.find(([ending]) => ending.test(name))?.[1];
      if (type && typeof data === "string") found.set(name, pictureAddress(type, data));
    }
  } catch { return; } // The text stays readable without them.
  if (!found.size) return;
  reader.shown = null;
  if (!$("reader-scroll")) return;
  keepPlace(reader, () => {
    for (const paragraph of $("reader-scroll").querySelectorAll("[data-paragraph]")) {
      if (showsPicture(reader.sections[reader.section][paragraph.dataset.paragraph])) {
        paragraph.querySelector(".reader-text").innerHTML = readerHTML(reader, Number(paragraph.dataset.paragraph));
      }
    }
    exact.redraw(reader);
    showLanguage(reader);
  });
}

function renderReader(reader, focusAction) {
  const { data, kind, section, sections, marks, paragraph, editing } = reader;
  const video = data.video;
  const original = kind === "job" && typeof video === "string" && video.length === 11 && /^[A-Za-z0-9_-]{11}$/.test(video)
    ? `<a class="reader-original" href="https://www.youtube.com/watch?v=${video}" target="_blank" rel="noopener noreferrer" referrerpolicy="no-referrer">在 YouTube 查看原视频（新标签页）</a>`
    : kind === "job" && /^https:\/\//.test(data.page ?? "")
    ? `<a class="reader-original" href="${esc(data.page)}" target="_blank" rel="noopener noreferrer" referrerpolicy="no-referrer">查看节目网页（新标签页）</a>` : "";
  const tabs = kind === "job" && sections.summary.length && sections.body.length ?
    `<div class="actions reader-tabs" role="group" aria-label="节目稿件">${["summary", "body"].map(key =>
      `<button type="button" data-action="reader-section" data-value="${key}" aria-pressed="${section === key}">
        ${sectionName(kind, key)}</button>`).join("")}</div>` :
    `<p class="muted reader-mode">${sectionName(kind, section)}</p>`;
  const marked = new Map(marks.filter(mark => mark.section === section).map(mark => [mark.paragraph, mark]));
  const origin = sections[section].slice(0, 3).map((text, index) => ({ index, ...readerView.sourceLines(text) }))
    .find(found => "source" in found);
  const listed = shelf.find(kind, reader.id);
  const { category, source } = data.labels ?? listed ?? {};
  const opening = section === "body"
    ? readerView.opening(sections[section], { updated: data.updated, source, episode: ["播客", "会议"].includes(category) })
    : { told: new Set(), after: [] };
  const drawn = sections[section].map((_, index) => {
    const mark = marked.get(index);
    const draft = reader.draft.edits.get(markKey(section, index));
    const editingHere = editing === index;
    // Kept in its place, so the paragraphs keep their numbers. Anything written on it keeps it on the page.
    const told = (index === origin?.index || opening.told.has(index)) && !mark && !draft && !editingHere &&
      !(reader.citation?.section === section && reader.citation.index === index);
    return `<div class="reader-paragraph${told ? " reader-meta" : ""}" id="reader-p-${index}" data-paragraph="${index}">
      <div class="reader-text${mark ? " underlined" : ""}">${readerHTML(reader, index)}</div>
      ${mark?.note && !editingHere ? `<p class="reader-note">${esc(mark.note)}</p>` : ""}
      <div data-exact-notes></div>
      <div class="public-beside" data-beside="${index}"></div>
      <details class="paragraph-menu" name="paragraph-actions"${editingHere || draft || focusAction?.[1] === index ? " open" : ""}>
      <summary aria-label="第 ${index + 1} 段操作" title="划线、批注或设为进度">···</summary>
      <div class="actions reader-tools" role="group" aria-label="第 ${index + 1} 段">
        ${isGuest() ? "" : `<button type="button" data-action="reader-pick" data-value="${index}" aria-pressed="${pickIndex(reader,index) >= 0}">${pickIndex(reader,index) >= 0 ? "移出复盘" : "加入复盘"}</button>`}
        ${research?.available() && data.owner === capabilities.member ? button("加入研究项目", "reader-project", index) : ""}
        ${button("设为进度", "reader-position", index)}
        ${button(mark?.note ? "移除标记" : mark ? "移除划线" : "划线", "reader-mark", index)}
        ${mark && !editingHere && !draft && canPublic() && data.owner === capabilities.member &&
          (mark.note || (capabilities.publicMarks === true && section === "body")) ? button(mark.note ? "公开这条批注" : "公开这条划线", "compose-note", index) : ""}
        ${!editingHere ? button(draft ? "继续批注" : mark?.note ? "编辑批注" : "批注", "reader-note", index) : ""}
      </div></details>
      ${editingHere ? `<form id="reader-note-form">
        <label>第 ${index + 1} 段批注<textarea id="reader-note" rows="3" maxlength="4000"></textarea></label>
        <div class="actions">${button("取消", "reader-cancel-note", index)}<button type="submit" class="primary">保存批注</button></div>
      </form>` : ""}
    </div>`;
  });
  // Moved on the page only. Every paragraph keeps its number.
  const content = [...drawn.filter((_, index) => !opening.after.includes(index)), ...opening.after.map(index => drawn[index])].join("");
  const facts = [category, source, data.updated > 0 ? date(data.updated) : ""].filter(Boolean).map(esc).join(" · ");
  const from = origin && (origin.source || source || "");
  const byline = !origin ? facts : [category ? esc(category) : "", origin.address ? `<a href="${esc(origin.address)}" target="_blank" rel="noopener noreferrer" referrerpolicy="no-referrer">${esc(from)}</a>` : esc(from),
    origin.published ? esc(`${origin.published}发布`) : "", origin.collected ? esc(`${origin.collected}收录`) : "",
    !origin.published && !origin.collected && data.updated > 0 ? esc(date(data.updated)) : ""].filter(Boolean).join("，");
  reader.dated = origin?.published || origin?.collected || "";
  const flag = name => `<button type="button" class="flag" data-action="reader-flag" data-value="${name}" hidden><svg class="icon" aria-hidden="true"><use href="#i-${name}"></use></svg></button>`;
  const panel = (name, id, label) => `<button type="button" id="${id}-toggle" data-action="reader-panel" data-value="${name}" aria-controls="${id}" hidden>${label}</button>`;
  const column = $("reader-side")?.scrollTop ?? 0;
  readerPage(`<div class="reader-shell">
    <div class="reader-bar">
      <div class="reader-left"><button type="button" id="reader-nav" data-action="reader-nav" aria-controls="sidebar" aria-pressed="${!document.body.classList.contains("alone")}" aria-label="侧栏" title="侧栏"><svg class="icon" aria-hidden="true"><use href="#i-nav"></use></svg></button>
      <button type="button" class="reader-back" data-action="close"><svg class="icon" aria-hidden="true"><use href="#i-back"></use></svg>返回列表</button>
      ${reader.report ? button("回到报告", "reader-to-report", reader.report) : ""}
      <p id="reader-progress" class="muted"></p></div>
      <div class="reader-versions">${tabs}
      <div id="reader-language" class="actions reader-tabs" role="group" aria-label="语言" hidden>${readerView.languages.map(([value, name]) =>
        `<button type="button" data-action="reader-language" data-value="${value}">${name}</button>`).join("")}</div></div>
      <div class="actions reader-more">
        ${panel("outline", "reader-outline", "目录")}
        <button type="button" id="reader-marks-toggle" data-action="reader-notes" hidden></button>
        ${panel("basis", "reader-basis", "依据")}
        <button type="button" id="reader-layout-toggle" data-action="reader-panel" data-value="layout" aria-controls="reader-layout" aria-label="版式" title="版式"><b>Aa</b></button>
        ${flag("starred")}
        <button type="button" id="reader-more-toggle" data-action="reader-panel" data-value="more" aria-controls="reader-more">更多</button>
        ${isGuest() ? "" : button("提问", "reader-ask")}
        <button type="button" id="reader-side-toggle" data-action="reader-side" aria-controls="reader-side" aria-label="目录和笔记" title="目录和笔记" hidden><svg class="icon" aria-hidden="true"><use href="#i-side"></use></svg></button></div></div>
    <section id="reader-outline" class="reader-panel" aria-label="目录" hidden></section>
    ${layoutPanel()}
    <section id="reader-basis" class="reader-panel" aria-label="依据" hidden></section>
    <section id="reader-personal" class="reader-panel" aria-label="个人状态" hidden></section>
    <section id="reader-share" class="reader-panel" aria-label="共享" hidden></section>
    <section id="reader-more" class="reader-panel" aria-label="更多" hidden><h3>更多</h3><div class="reader-actions">
      <button type="button" data-action="reader-flag" data-value="later" hidden></button>
      ${panel("personal", "reader-personal", "")}
      ${panel("share", "reader-share", "共享")}
      <button type="button" id="reader-focus" data-action="reader-focus" aria-pressed="${document.body.classList.contains("focused")}">专注阅读</button>
      ${ownArticle(reader) ? button(editor.drafted(reader.id) ? "继续编辑" : "编辑正文", "reader-edit", reader.id) +
        (editor.labels() && data.labels ? button("分类与来源", "reader-label", reader.id) : "") : ""}
      ${ownArticle(reader) && articleModel() && !isOrganized(data.body) ? button("翻译并写小结", "article-ask", reader.id) : ""}
      ${original && video && canProcessEpisodes ? button("重新取字幕", "reader-recollect", reader.id) : ""}
      ${isGuest() ? "" : button("整篇加入复盘", "reader-pick-all")}
      ${button("下载 Markdown", "reader-download")}
      ${button("下载，附上划线和笔记", "reader-download", "notes")}
      ${ownArticle(reader) ? button("移到废纸篓", "reader-archive", reader.id) : ""}</div></section>
    <div id="reader-scroll" tabindex="0" role="region" aria-label="${sectionName(kind, section)}">
      <div class="reader-main"><header class="reader-head"><h2 id="dialog-title">${esc(data.title || readingKind(kind))}</h2>
        <p class="muted">${byline}</p>${original}</header>
      <div id="reader-public"></div>
      ${reader.draft.copies.length ? draftCopies(reader) : ""}
      ${content || '<p class="empty muted">暂无可阅读内容。</p>'}
      <footer class="reader-end"><button type="button" data-action="reader-flag" data-value="read" hidden></button></footer>
      <div id="reader-notes" class="reader-notes">
        <section id="reader-marks" class="reader-list" aria-label="笔记" hidden></section>
        <section id="reader-remarks" class="reader-list" aria-label="整段批注" hidden></section></div>
      <section id="reader-related" class="reader-related" aria-label="相关推荐" hidden></section></div>
      <aside id="reader-side" aria-label="目录和笔记" hidden></aside>
    </div>${exact.bar}</div>`);
  drawRelated(reader);
  placeSide();
  exact.render(reader);
  renderPersonal(reader);
  access.renderShare(reader);
  showLayout();
  renderPublicMarks(reader);
  if (reader.draft.copies.length) fillDraftCopies(reader);
  if (editing !== null) {
    $("reader-note").value = reader.draft.edits.get(markKey(section, editing))?.note ?? marked.get(editing)?.note ?? "";
  }
  updateReaderProgress(reader);
  showLanguage(reader);
  showPanels(reader);
  const pane = $("reader-scroll");
  const anchor = nearestShown(paragraphBlock(paragraph));
  if (anchor && reader.citation?.index === paragraph && reader.citation.section === section) {
    anchor.classList.add("review-focus");
    anchor.tabIndex = -1;
  }
  // The first paragraph opens with the title above it, and so does one that only the merged source list precedes.
  const below = [...pane.querySelectorAll("[data-paragraph]")].some(block => Number(block.dataset.paragraph) < paragraph && !block.classList.contains("reader-meta"));
  if (anchor && (below || reader.citation)) pane.scrollTop += anchor.getBoundingClientRect().top - pane.getBoundingClientRect().top;
  reader.scrollTop = pane.scrollTop;
  reader.aimed = reader.peeking = undefined;
  if (reader.drawn) $("reader-side").scrollTop = column;
  reader.drawn = true;
  showPlace(reader);
  pane.addEventListener("scroll", () => trackReadingScroll(reader, pane));
  for (const kind of ["wheel", "touchmove", "pointerdown", "keydown"]) pane.addEventListener(kind, () => { reader.aimed = undefined; }, { passive: true });
  const [action, value] = focusAction ?? [];
  const target = action === "editor" ? $("reader-note") : [...$("dialog").querySelectorAll("[data-action]")]
    .find(el => el.dataset.action === action && el.dataset.value === String(value));
  $("dialog-title").setAttribute("tabindex", "-1");
  (target ?? (anchor?.classList.contains("review-focus") ? anchor : $("dialog-title"))).focus({ preventScroll: action !== "editor" });
}

function drawRelated(reader) {
  const place = $("reader-related");
  if (reading !== reader || !reader.data || !place) return;
  const held = place.contains(document.activeElement);
  place.innerHTML = shelf.relatedList(reader);
  place.hidden = !place.innerHTML;
  if (held) (place.querySelector("button") ?? $("reader-scroll")).focus({ preventScroll: true });
  if ($("reader-side") && reader.drawn) showPanels(reader);
}

function updateReaderProgress(reader) {
  const total = reader.sections[reader.section].length;
  $("reader-progress").textContent = total ? `第 ${reader.paragraph + 1} 段，共 ${total} 段` : "";
}

function trackReadingScroll(reader, pane) {
  if (reading !== reader || reader.returning || pane !== $("reader-scroll") || pane.scrollTop === reader.scrollTop) return;
  reader.scrollTop = pane.scrollTop;
  exact.hideBar();
  showPlace(reader);
  const { top, bottom } = pane.getBoundingClientRect();
  // A look at the notes below the text is not reading on.
  if (reader.peeking !== undefined && $("reader-notes").getBoundingClientRect().top < bottom) return;
  reader.peeking = undefined;
  const visible = [...pane.querySelectorAll("[data-paragraph]")].find(block => !outOfSight(block) && block.getBoundingClientRect().bottom > top + 1);
  if (visible) setReadingPosition(reader, Number(visible.dataset.paragraph));
}

function setReadingPosition(reader, paragraph) {
  reader.positions[reader.section] = reader.paragraph = paragraph;
  updateReaderProgress(reader);
  clearTimeout(reader.timer);
  reader.timer = setTimeout(() => saveReading(reader), 450);
}

async function saveReading(reader) {
  if (reading !== reader || !reader.data || reader.saving) return;
  clearTimeout(reader.timer);
  const { kind, id, section, paragraph, marks, data } = reader;
  if (marks === data.marks && section === reader.savedSection && paragraph === reader.savedParagraph) {
    if (reader.returning) $("dialog").close();
    return;
  }
  reader.saving = true;
  const payload = { kind, id, rev: data.rev, version: data.version, section, paragraph, marks };
  try {
    const caps = await post("capabilities");
    if (reading !== reader || !adoptCapabilities(caps) || reading !== reader || caps.reading !== true) return;
    const { version } = await post("reading_save", payload);
    if (reading !== reader) return;
    if (!hasVersion(version)) throw new APIError(502, "阅读状态格式不匹配");
    advanceDraftVersion(reader, payload, version);
    const marked = marks !== data.marks;
    Object.assign(data, { version, marks });
    if (marked && reader.public?.counting && !reader.returning) loadPublicMarks(reader);
    reader.savedSection = section;
    reader.savedParagraph = paragraph;
  } catch (error) {
    if (reading !== reader) return;
    handlePendingError(reader, error);
    return;
  } finally {
    reader.saving = false;
  }
  if (reading === reader && reader.data) {
    if (reader.returning || reader.marks !== reader.data.marks || reader.section !== section || reader.paragraph !== paragraph) {
      saveReading(reader);
    }
  }
}

// Sharing changes the revision, so nothing may be saved for the old one in the meantime.
async function holdReader(reader) {
  await saveReading(reader);
  if (reading !== reader || !reader.data || reader.saving) return false;
  clearTimeout(reader.timer);
  reader.saving = true;
  return true;
}

// The text is the same after a change of sharing, so unsaved selections keep their place in it.
async function reopenShared(reader, rev, shared) {
  const row = shelfPage?.items.find(item => item.kind === reader.kind && item.id === reader.id);
  if (row) row.shared = shared;
  if (reader.kind === "doc") editor.shared(reader.id, reader.data.rev, rev, shared);
  if (!savedReview && !pendingReview) {
    for (const pick of picks) if (pick.kind === reader.kind && pick.id === reader.id && pick.rev === reader.data.rev) pick.rev = rev;
  }
  reader.citation = null;
  reader.resume = { section: reader.section, paragraph: reader.paragraph };
  await loadReader(reader);
  reader.resume = null;
}

function retainDraft(reader) {
  const { edits, pending, copies } = reader.draft;
  if (edits.size || pending || copies.length) readingDrafts.set(reader.key, reader.draft);
  else readingDrafts.delete(reader.key);
}

function advanceDraftVersion(reader, saved, version) {
  for (const edit of reader.draft.edits.values()) {
    if (sameReadingVersion(edit, saved)) edit.version = version;
  }
}

function preserveConflictingDrafts(reader, latest) {
  const { edits, pending, copies } = reader.draft;
  for (const [key, edit] of edits) {
    if (latest && sameReadingVersion(edit, latest)) continue;
    copies.push(edit);
    edits.delete(key);
  }
  if (pending && (!latest || !sameReadingVersion(pending.payload, latest))) {
    copies.push(...pending.changes);
    reader.draft.pending = null;
  }
  retainDraft(reader);
}

function preserveFailedSave(reader) {
  clearTimeout(reader.timer);
  const { kind, id, section, paragraph, marks, data } = reader;
  const previous = new Map(data.marks.map(mark => [markKey(mark.section, mark.paragraph), mark]));
  const changes = marks.filter(mark => previous.get(markKey(mark.section, mark.paragraph))?.note !== mark.note);
  const desired = new Set(marks.map(mark => markKey(mark.section, mark.paragraph)));
  for (const mark of data.marks) {
    if (!desired.has(markKey(mark.section, mark.paragraph))) changes.push({ ...mark, removed: true });
  }
  const payload = { kind, id, rev: data.rev, version: data.version, section, paragraph, marks };
  reader.draft.pending = { payload, changes };
  reader.data = reader.sections = reader.marks = reader.editing = null;
  reader.returning = false;
  reader.next = null;
}

function handlePendingError(reader, error) {
  if ([401, 403, 404].includes(error.status)) return failReader(reader, error);
  if (reader.data) preserveFailedSave(reader);
  if (error.status === 409) {
    preserveConflictingDrafts(reader);
    readerMessage("服务端进度或批注已更新。你可以复制草稿，再查看最新版并重新应用。",
      button("查看最新版", "reader-reload"), reader);
  } else {
    retainDraft(reader);
    showPendingSave(reader);
  }
}

function showPendingSave(reader) {
  readerMessage("阅读状态未能保存。你可以复制草稿，或重试保存。",
    button("重试保存", "reader-retry-save", "", "primary"), reader);
}

async function retryReadingSave(reader) {
  if (!reader?.accessVerified || !reader.draft.pending || reader.saving) return;
  reader.saving = true;
  const { payload } = reader.draft.pending;
  readerMessage("正在重试保存阅读状态…", "", reader);
  try {
    const caps = await post("capabilities");
    if (reading !== reader || !adoptCapabilities(caps) || reading !== reader || caps.reading !== true) return;
    const { version } = await post("reading_save", payload);
    if (reading !== reader) return;
    if (!hasVersion(version)) throw new APIError(502, "阅读状态格式不匹配");
    advanceDraftVersion(reader, payload, version);
    reader.draft.pending = null;
    retainDraft(reader);
    await loadReader(reader);
  } catch (error) {
    if (reading === reader) handlePendingError(reader, error);
  } finally {
    reader.saving = false;
  }
}

function changeMark(reader, paragraph, note, remove = false, fromEditor = false) {
  const marks = reader.marks.filter(mark => mark.section !== reader.section || mark.paragraph !== paragraph);
  if (!remove && marks.length >= 100) return notify("每篇最多保留 100 条划线和批注。", true);
  if (!remove) marks.push({ section: reader.section, paragraph, note });
  if (fromEditor) {
    reader.draft.edits.delete(markKey(reader.section, paragraph));
    retainDraft(reader);
  }
  reader.marks = marks;
  reader.editing = null;
  setReadingPosition(reader, paragraph);
  renderReader(reader, [remove || !note ? "reader-mark" : "reader-note", paragraph]);
  saveReading(reader);
  return true;
}

// `next` is a sidebar entry to open afterwards, or a function.
async function returnFromReader(next = null) {
  const reader = reading;
  if (reader) reader.next = next;
  if (!reader?.data) return $("dialog").close();
  const state = reader.personal;
  if (personalDrafts.has(reader.key) && state?.draft && !state.leave && !reader.returning) {
    notify("正在保存个人状态…");
    // A click on a star may still be on its way. Leaving waits for it.
    if (state.busy) await state.saving;
    let saved = !state.conflicts.length && await savePersonal(reader);
    if (!saved && state.busy) {
      await state.saving;
      saved = !personalDrafts.has(reader.key);
    }
    if (reading !== reader || !$("dialog").open || !reader.data || reader.returning) return;
    if (!saved) {
      // Never trap the person here. The edits stay in this page and return with the document.
      reader.next = null;
      if (reader.personal) reader.personal.leave = true;
      reader.panel = "personal";
      showPanels(reader);
      return notify("个人状态尚未保存。修改已保留在本页，再次选择返回即可离开。", true);
    }
  }
  reading.returning = true;
  if (reading.saving || reading.marks !== reading.data.marks || reading.section !== reading.savedSection ||
      reading.paragraph !== reading.savedParagraph) notify("正在保存阅读状态…");
  saveReading(reading);
}

function renderOverview() {
  const checked = Math.max(0, ...inbox.sources.map(source => source.checked || 0));
  const { documents, entries } = outputEntries();
  const pending = inbox.items.filter(needsAttention).length;
  const failed = jobs?.filter(job => job.state === "failed").length;
  const failedSources = inbox.sources.filter(source => source.error).length;
  return `<section class="panel overview"><h2>工作概览</h2>
    <p class="muted">${esc(date(checked))} · ${formalSourceCount()} 个订阅来源</p>
    <div class="overview-links">
      ${button(`需处理 · ${pending}`, "attention")}
      ${button(failed === undefined ? "失败任务" : `失败任务 · ${failed}`, "failed-jobs")}
      ${button(jobs ? `最近任务 · ${jobs.length}` : "任务中心", "view", "jobs")}
      ${button(`成果 · ${documents.size + [...entries.values()].filter(job => job.state === "done").length}`, "view", "results")}
    </div>
    ${failedSources ? button(`检查失败的来源 · ${failedSources}`, "view", "sources") : ""}
  </section>`;
}

// Public directory and square. Only an active Cloud owner or member with a primary session may use them.
const publicViews = new Map([["public", "公共订阅"], ["square", "广场"], ["published", "我公开的"]]);
const canPublic = () => capabilities?.publicSources === true && hasMainMemberIdentity(capabilities);
const canAdminister = () => canPublic() && capabilities.publicManage === true;
const publicationNames = { note: "旧版公开批注", reflection: "旧版读后感", recommendation: "旧版广场推荐" };
let directory = null;
let square = null;
// An unpublished draft outlives its dialog. It is cleared with the session.
let composer = null;
let nickname = "";
// Pictures opened in the square, by publication. The browser frees them only when the address is revoked.
const pictures = new Map();

function clearPictures() {
  for (const url of [...pictures.values()].flat()) URL.revokeObjectURL(url);
  pictures.clear();
}

// Number 1 stands for the first published picture.
const pictureMarker = /［图片 (\d{1,3})］/g;
const placesPictures = () => capabilities?.publicationPictures === true && capabilities.publicationLayout === true;
const pictureLimit = () => placesPictures() ? 32 : 9;

// Numbers the chosen pictures again and removes the places of the others.
function renumberPictures(text, chosen) {
  return text.replace(pictureMarker, (_, number) => {
    const position = chosen.indexOf(Number(number) - 1);
    return position < 0 ? "" : `［图片 ${position + 1}］`;
  }).replace(/\n{3,}/g, "\n\n").trim();
}

// Pictures without a place in the text follow it.
function publicBody(text, urls, label) {
  const used = new Set();
  const image = index => `<img src="${esc(urls[index])}" alt="${esc(label)} ${index + 1}">`;
  // split() keeps the number of every marker at the odd positions.
  const content = text.split(pictureMarker).map((part, position) => {
    if (position % 2 === 0) return esc(part);
    const index = Number(part) - 1;
    if (!urls[index]) return `［图片 ${esc(part)}］`;
    used.add(index);
    return image(index);
  }).join("");
  const rest = urls.map((_, index) => index).filter(index => !used.has(index));
  return `<div class="public-text">${content}</div>${rest.length ? `<div class="public-pictures">${rest.map(image).join("")}</div>` : ""}`;
}

function dropComposer() {
  for (const url of composer?.previews?.values() ?? []) if (url) URL.revokeObjectURL(url);
  composer = null;
}

async function readPicture(request) {
  const { type, data } = await post("publication_picture", request);
  if (!["image/jpeg", "image/png", "image/webp"].includes(type) || typeof data !== "string") throw new APIError(502, "图片格式不匹配");
  return pictureAddress(type, data);
}

function clearPublic() {
  directory = square = null;
  dropComposer();
  clearPictures();
  nickname = "";
  if (publicViews.has(view)) view = "inbox";
  if ($("dialog").querySelector("[data-public]")) $("dialog").close();
}

const externalLink = (url, label) => typeof url === "string" && url.startsWith("https://") ?
  `<a class="external" href="${esc(url)}" target="_blank" rel="noopener noreferrer" referrerpolicy="no-referrer">${esc(label)}</a>` : "";
const publicTabs = () => `<div class="actions public-tabs" role="group" aria-label="公共内容">${[...publicViews].map(([key, name]) =>
  `<button type="button" data-action="view" data-value="${key}" aria-pressed="${view === key}">${name}</button>`).join("")}</div>`;
const composerNotice = () => composer ? `<section class="panel"><p>有一条未发布的草稿：${esc(composer.title || "未填标题")}</p>
  <div class="actions">${button("继续编辑", "compose-resume")}${button("放弃草稿", "compose-discard")}</div></section>` : "";

async function readLatest(filter, after) {
  const page = await post("public_latest", { ...(filter ? { source: filter } : {}), ...(after ? { after } : {}) });
  if (!Array.isArray(page.items) || (page.next !== null && typeof page.next !== "string")) throw new APIError(502, "公共条目格式不匹配");
  return page;
}

async function readDirectory(filter = directory?.filter ?? "") {
  const response = await post("public_sources");
  if (!Array.isArray(response.sources) || !Array.isArray(response.suggestions)) throw new APIError(502, "公共目录格式不匹配");
  const known = response.sources.some(source => source.id === filter && source.active) ? filter : "";
  const { items, next } = await readLatest(known);
  directory = { ...response, filter: known, items, next };
}

async function readPublications(more = false) {
  const mine = view === "published";
  const hidden = !mine && square?.view === view && square.hidden === true && canAdminister();
  const page = await post(mine ? "publication_history" : "publication_list",
    { ...(hidden ? { hidden: true } : {}), ...(more ? { before: square.next } : {}) });
  if (!Array.isArray(page.items) || (page.next !== null && !Number.isSafeInteger(page.next))) throw new APIError(502, "公开记录格式不匹配");
  square = { view, hidden, next: page.next, items: more ? [...square.items, ...page.items] : page.items };
}

function loadPublicView() {
  clearPictures();
  if (view !== "public" && square?.view !== view) square = null;
  const work = run(() => view === "public" ? readDirectory() : readPublications());
  render();
  return work;
}

function renderDirectory() {
  if (!directory) return empty(busy ? "正在读取公共目录…" : "尚未读取公共目录", "", button("重新读取", "public-reload"));
  const { sources, suggestions, review = [], items, next, filter } = directory;
  const followed = sources.filter(source => source.followed);
  const others = sources.filter(source => !source.followed);
  const row = source => `<article class="row source-row"><div class="title"><strong>${esc(source.name)}</strong>
    <small>${esc(kindName(source.kind))} · ${source.active ? `${esc(date(source.checked))}${source.error ? " · 最近检查失败" : ""}` : "已从目录移除，不再更新"}</small>
    ${source.about ? `<small>${esc(source.about)}</small>` : ""}<small>${esc(source.url)}</small>${limitedNote(source)}</div>
    <div class="actions">${source.active ? button("查看条目", "public-items", source.id) : ""}
    ${button(source.followed ? "取消关注" : "关注", source.followed ? "public-unfollow" : "public-follow", source.id, source.followed ? "" : "primary")}
    ${canAdminister() && source.active ? button("检查", "public-check", source.id) + button("编辑", "public-edit", source.id) +
      button("移除", "public-remove", source.id) : ""}</div></article>`;
  const section = (title, body) => `<section class="bucket"><div class="panel-head"><h2>${title}</h2></div>${body}</section>`;
  const states = { pending: "等待管理员处理", accepted: "已加入目录", declined: "未采纳" };
  const title = filter ? `${esc(sources.find(source => source.id === filter)?.name)} 的条目` : "关注的最新内容";
  return publicTabs() + `<div class="actions public-tools">${button("刷新", "public-reload")}</div>` + section(title, (filter ? `<div class="row">${button("返回关注的最新内容", "public-items", "")}</div>` : "") +
    (items.map(renderPublicItem).join("") || `<p class="empty muted">${filter ? "这个来源还没有条目。" :
      followed.length ? "关注的来源还没有条目。" : "关注来源后，新内容会出现在这里。"}</p>`) +
    (next ? `<div class="row">${button("加载更多", "public-more")}</div>` : "")) +
    section("我关注的", followed.map(row).join("") || '<p class="empty muted">还没有关注来源。关注情况只有自己可见。</p>') +
    section("发现来源", others.map(row).join("") || `<p class="empty muted">${sources.length ? "已关注全部来源。" : "公共目录还没有来源。"}</p>`) +
    (canAdminister() ? section("管理目录", `<div class="row">${button("新增公共来源", "public-add")}</div>` +
      (review.map(entry => `<article class="row source-row"><div class="title"><strong>${esc(entry.name)}</strong>
        <small>${esc(kindName(entry.kind))} · 建议于 ${esc(date(entry.created))}</small><small>${esc(entry.url)}</small>
        ${entry.note ? `<small>${esc(entry.note)}</small>` : ""}</div><div class="actions">
        ${button("加入目录", "public-accept", entry.id, "primary")}${button("不采纳", "public-decline", entry.id)}</div></article>`).join("") ||
        '<p class="empty muted">没有待处理的建议。</p>')) : "") +
    section("建议订阅", `<div class="row">${button("建议公共来源", "public-suggest")}</div>` +
      suggestions.map(entry => `<div class="row"><div class="title"><strong>${esc(entry.name)}</strong>
        <small>${esc(states[entry.state] ?? entry.state)} · ${esc(date(entry.created))}</small><small>${esc(entry.url)}</small></div></div>`).join(""));
}

function renderPublicItem(item) {
  const action = item.document && !documentAccess.unavailable.has(item.document) ? readingButton("doc", item.document) :
    item.job ? button("查看任务", "job", item.job) :
    item.waiting ? button("去待处理", "view", "inbox") :
    button("加入待处理", "public-collect", JSON.stringify([item.source, item.id]));
  return `<div class="row"><div class="title"><strong>${esc(item.title)}</strong>
    <small>${esc(item.sourceName)}${item.at > 0 ? ` · ${esc(date(item.at))}` : ""}</small>${externalLink(item.url, "查看原文（新标签页）")}</div>${action}</div>`;
}

function renderPublications() {
  const mine = view === "published";
  const page = square?.view === view ? square : null;
  const tools = `<div class="actions public-tools">${button("推荐我的剪藏", "compose-clip", "", "primary")}${button("手写一条", "compose-new")}
    ${!mine && canAdminister() ? button(page?.hidden ? "返回广场" : "查看已下架", "square-hidden") : ""}${button("刷新", "public-reload")}</div>`;
  const note = mine ? "本人发布和已迁移的旧版记录。撤回后广场不再显示，别人已保存的副本无法收回。" :
    page?.hidden ? "被管理员下架的内容，只有管理员和作者本人可见。" : `这台 Cloud 的所有成员都能看到广场内容。${canAdminister() ? "发布者编号只有你能看到，可以在「成员管理」里核对。" : ""}`;
  const cards = page?.items.map(item => {
    const legacy = item.seq < 0;
    const label = publicationNames[item.legacyKind] ?? (item.kind === "clip" ? "剪藏" : "批注");
    const shown = pictures.get(item.id) ?? [];
    const text = publicBody(item.text, shown, "公开图片");
    return `<article class="panel public-card"><h3>${esc(item.title)}</h3>
      <p class="muted">${esc(label)} · ${esc(item.nickname)}${item.author ? ` · ${item.author === capabilities.member ? "由你发布" :
        `发布者 <code>${esc(item.author)}</code>`}` : ""} · ${esc(date(item.created))}${item.withdrawn ? ` · 已撤回 ${esc(date(item.withdrawn))}` : ""}${
        item.hidden ? " · 已被管理员下架" : ""}${legacy ? " · Spark 1.0 历史快照，仅本人可见" : ""}</p>
      ${externalLink(item.url, "查看原文（新标签页）")}
      ${!pictures.has(item.id) && item.pictures > 0 ? `<div class="actions">${button(`查看 ${Number(item.pictures)} 张图片`, "square-pictures", item.id)}</div>` : ""}
      ${item.text.length > 400 ? `<details${shown.length ? " open" : ""}><summary>${esc(item.text.slice(0, 160))}…</summary>${text}</details>` : text}
      <div class="actions">${mine && !legacy && !item.withdrawn ? button("撤回", "square-withdraw", item.id) : ""}
      ${!mine && canAdminister() ? button(page.hidden ? "恢复显示" : "下架", "square-hide", item.id) : ""}</div></article>`;
  }).join("");
  return publicTabs() + composerNotice() + tools + `<p class="muted">${note}</p>` +
    (page ? cards || empty(mine ? "还没有公开内容" : "暂无内容", mine ? "公开前会先预览正文、署名和受众。" : "") :
      `<p class="empty muted" role="status">${busy ? "正在读取…" : "读取失败，请刷新。"}</p>`) +
    (page?.next ? `<div class="actions">${button("加载更多", "square-more")}</div>` : "");
}

const publicForm = (title, id, body, submit) => modal(title, `<form id="${id}" data-public>${body}</form>`,
  button("取消", "close") + `<button class="primary" form="${id}">${submit}</button>`);
const publicAddress = `<label>类别<select name="kind"><option value="info">信息</option><option value="podcast">播客</option></select></label>
  <label>订阅地址<input name="url" type="url" placeholder="https://" maxlength="2048" required></label>`;

function publicSourceForm(source) {
  publicForm(source ? "编辑公共来源" : "新增公共来源", "public-source-form", `<label>名称<input name="name" value="${esc(source?.name)}" maxlength="128" required></label>
    ${source ? "" : publicAddress}<label>简介<input name="about" value="${esc(source?.about)}" maxlength="300"></label>
    <p class="muted">所有成员都能看到名称、简介和地址。地址里不要带个人令牌。</p>`, "保存");
  $("public-source-form").addEventListener("submit", event => {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    const fields = { name: data.get("name").trim(), about: data.get("about").trim(),
      ...(source ? { id: source.id, revision: source.revision } : { kind: data.get("kind"), url: data.get("url").trim() }) };
    changeDirectory("public_source_save", fields, source ? "已保存。" : "已加入目录，几秒后开始检查。");
  });
}

function suggestForm() {
  publicForm("建议公共来源", "public-suggest-form", `<label>名称<input name="name" maxlength="128" required></label>${publicAddress}
    <label>说明<input name="note" maxlength="500"></label>
    <p>管理员会看到名称、地址和说明。付费或私人订阅的地址可能带有个人令牌，不要提交。</p>
    <label class="automation-choice"><input type="checkbox" name="confirm" required> 我确认把这个地址提交给管理员</label>`, "提交建议");
  $("public-suggest-form").addEventListener("submit", event => {
    event.preventDefault();
    const form = event.currentTarget;
    if (!form.querySelector("[name=confirm]").checked) return notify("请先确认提交范围。", true);
    const data = new FormData(form);
    changeDirectory("public_suggest", { name: data.get("name").trim(), kind: data.get("kind"), url: data.get("url").trim(),
      note: data.get("note").trim(), confirm: true }, receipt => receipt.listed ? "目录里已有这个来源，可以直接关注。" : "已提交给管理员。");
  });
}

function changeDirectory(operation, data, message) {
  return run(async () => {
    const receipt = await post(operation, data);
    if ($("dialog").open) $("dialog").close();
    await readDirectory();
    notify(typeof message === "function" ? message(receipt) : message);
  }, async error => {
    // Keep the form after a rejected value. Refresh when the record itself changed.
    if (![404, 409].includes(error.status) || ["duplicate_source", "source_unreadable"].includes(error.message)) return "";
    if ($("dialog").open) $("dialog").close();
    return readDirectory().then(() => "已重新读取目录。", () => "");
  });
}

function collectPublic(value) {
  const [source, id] = JSON.parse(value);
  return run(async () => {
    const { item } = await post("public_collect", { source, id });
    await load();
    const entry = directory?.items.find(row => row.source === source && row.id === id);
    if (entry) entry.waiting = true;
    const queued = getItem(item);
    if (selectable(queued)) changeSelection(item, true);
    notify(selectable(queued) ? "已加入待处理并选中。预览并确认计划后才会抓取。" : "已加入待处理。");
  });
}

const prepareErrors = {
  private_notes_unresolved: "文稿里有无法可靠分离的私人批注，没有生成公开副本。可以手写一条，只摘录要公开的部分。",
  nothing_to_publish: "去掉图片和私人批注后没有可公开的正文。",
  text_too_long: "正文超过 30 万字，不能整篇推荐。可以手写一条，只摘录要公开的部分。",
  not_found: "只能推荐自己的文稿，且文稿未归档。"
};

function chooseClip(query = "") {
  return run(async () => {
    const page = await post("shelf", { query, after: "", today: 0 });
    if (!Array.isArray(page.items)) throw new APIError(502, "资料清单格式不匹配");
    const rows = page.items.filter(item => item.kind === "doc");
    modal("选择要推荐的剪藏", `<form id="clip-search" class="filters" data-public role="search"><label>搜索 <input name="query" type="search" value="${esc(query)}"></label>
      <button type="submit">搜索</button></form><p class="muted">选择后先生成公开副本供核对，此时不会发布。${page.next ? "结果较多，请用搜索缩小范围。" : ""}</p>
      <div class="public-choices">${rows.map(item => `<div class="row"><div class="title"><strong>${esc(item.title)}</strong></div>
      ${button("选择", "compose-choose", item.id)}</div>`).join("") || '<p class="empty muted">没有匹配的文稿。</p>'}</div>`, button("取消", "close"));
    $("clip-search").addEventListener("submit", event => {
      event.preventDefault();
      chooseClip(new FormData(event.currentTarget).get("query").trim());
    });
  });
}

function prepareClip(id) {
  return run(async () => {
    const placed = placesPictures();
    let draft;
    try {
      draft = await post("publication_prepare", { id, ...(placed ? { placed } : {}) });
    } catch (error) {
      if (!Object.hasOwn(prepareErrors, error.message)) throw error;
      return notify(prepareErrors[error.message], true);
    }
    const available = capabilities.publicationPictures === true && Array.isArray(draft.pictures) ? draft.pictures : [];
    // Attachments that the public text does not show, such as a picture in a private note. Older services do not tell.
    const shown = new Set(Array.from(draft.text.matchAll(pictureMarker), match => Number(match[1]) - 1));
    const loose = new Set(placed ? available.flatMap(({ name }, index) => shown.has(index) ? [] : [name]) : []);
    compose({ kind: "clip", placed, title: draft.title, text: draft.text, url: draft.url, source: { id, rev: draft.rev },
      notes: draft.notes, images: draft.images, localPaths: draft.localPaths, available, loose });
  });
}

const canSeePublicMarks = reader => canPublic() && capabilities.publicMarks === true && reader.data?.owner === capabilities.member;

async function loadPublicMarks(reader) {
  if (!canSeePublicMarks(reader)) return;
  const ticket = reader.publicTicket = {};
  let marks = null;
  try {
    marks = await post("public_marks", { kind: reader.kind, id: reader.id });
    if (typeof marks.listed !== "boolean" || !Array.isArray(marks.counts) || !Array.isArray(marks.notes)) throw new APIError(502, "公开划线格式不匹配");
  } catch (error) {
    marks = { failed: true };
  }
  if (reading !== reader || reader.publicTicket !== ticket || !reader.data) return;
  reader.public = marks;
  renderPublicMarks(reader);
}

function publicNote(note) {
  // The quoted paragraph is already on screen.
  const text = note.paragraph === null ? note.text : note.text.replace(/^(?:> ?.*(?:\n|$))+/, "").trim();
  return `<div class="public-note"><p>${esc(text || "划线")}</p><small>${esc(note.nickname)}${note.mine ? "（我）" : ""} · ${esc(date(note.created))}</small></div>`;
}

function renderPublicMarks(reader) {
  const box = $("reader-public");
  const state = reader.public;
  if (!box || !state || !canSeePublicMarks(reader)) return;
  if (state.failed) {
    box.innerHTML = `<p class="muted">公开划线暂时读取失败。${button("重试", "reader-public-reload")}</p>`;
    return;
  }
  if (!state.listed && !state.counting) { box.innerHTML = ""; return; }
  const open = box.querySelector("details")?.open;
  const loose = state.notes.filter(note => note.paragraph === null);
  box.innerHTML = `<details class="public-counting"${open ? " open" : ""}><summary>公开划线 · ${state.counting ? "我已参与人数统计" : "我未参与人数统计"}</summary>
    <p>${state.counting ? "这篇文章里我划线或批注的段落会计入「几人划过」。退出后立即删除我的计数，私人划线保留。" :
      "参与后，我在这篇文章正文里划线或批注的段落会计入「几人划过」，以后的修改也会同步。其他成员只看到人数，看不到是谁，也看不到批注内容。成员很少时，别人可能猜到是谁。"}</p>
    <div class="actions">${button(state.counting ? "退出这篇的人数统计" : "参与这篇的人数统计", "reader-public-count", state.counting ? "off" : "on")}</div></details>
    ${loose.length ? `<details><summary>未能对应到段落的公开批注 · ${loose.length}</summary>${loose.map(publicNote).join("")}</details>` : ""}`;
  const counts = new Map(state.counts.map(row => [row.paragraph, row.count]));
  for (const slot of $("dialog").querySelectorAll("[data-beside]")) {
    const index = Number(slot.dataset.beside);
    const notes = reader.section === "body" ? state.notes.filter(note => note.paragraph === index) : [];
    const count = reader.section === "body" ? counts.get(index) : 0;
    if (count || notes.length) slot.closest(".reader-paragraph")?.classList.remove("reader-meta");
    slot.innerHTML = (count ? `<p class="public-count">${Number(count)} 人划过</p>` : "") +
      (notes.length ? `<details><summary>公开批注 · ${notes.length}</summary>${notes.map(publicNote).join("")}</details>` : "");
  }
}

async function changeCounting(reader, count) {
  if (!canSeePublicMarks(reader) || reader.countingBusy) return;
  reader.countingBusy = true;
  const ticket = reader.publicTicket = {};
  try {
    const marks = await post("public_count", { kind: reader.kind, id: reader.id, count });
    if (reading !== reader || reader.publicTicket !== ticket || !reader.data) return;
    reader.public = marks;
    renderPublicMarks(reader);
    notify(count ? "已参与这篇的人数统计。" : "已退出，我的计数已删除。");
  } catch (error) {
    if (reading !== reader) return;
    notify(`人数统计设置没有确认：${errorText(error)}`, true);
    loadPublicMarks(reader);
  } finally {
    reader.countingBusy = false;
  }
}

function publishNote(reader, index) {
  const mark = reader.marks.find(entry => entry.section === reader.section && entry.paragraph === index);
  if (!mark || !canPublic() || reader.data.owner !== capabilities.member) return;
  if (reader.saving || reader.marks !== reader.data.marks || reader.draft.edits.size) {
    return notify("划线或批注还没有保存，请稍后再公开。", true);
  }
  if (capabilities.publicMarks === true && reader.section === "body") return publishBeside(reader, index, mark.note);
  if (!mark.note) return;
  const quote = reader.sections[reader.section][index].split("\n").map(row => "> " + row).join("\n");
  const url = /^(?:链接|原文链接)[:：]\s*(https:\/\/[^\s#]+)/.exec(reader.data.body ?? "")?.[1] ?? "";
  const { title } = reader.data;
  // The reading state is saved. Detach the reader so that the dialog can hold the draft.
  stopReading();
  compose({ kind: "annotation", title: [...title].slice(0, 256).join(""), text: quote + "\n\n" + mark.note, url });
}

// The service returns the paragraph without inline private notes and says whether others read the same article.
function publishBeside(reader, index, note) {
  return run(async () => {
    const anchor = { kind: reader.kind, id: reader.id, rev: reader.data.rev, paragraph: index };
    let draft;
    try {
      draft = await post("publication_prepare", { anchor });
    } catch (error) {
      if (error.message === "private_notes_unresolved") return notify("这一段里有无法可靠分离的私人批注，没有生成公开内容。", true);
      if (error.message === "revision_conflict") return notify("原文已更新，请重新打开后再公开。", true);
      throw error;
    }
    if (reading !== reader || !$("dialog").open) return;
    stopReading();
    const quote = draft.quote.split("\n").map(row => "> " + row).join("\n");
    compose({ kind: "annotation", title: draft.title, text: note ? quote + "\n\n" + note : quote, url: draft.url,
      ...(draft.listed ? { anchor } : {}) });
  });
}

async function loadPreviews(draft) {
  for (const { name } of draft.available) {
    if (draft.previews.has(name)) continue;
    draft.previews.set(name, "");
    let url = "";
    try {
      url = await readPicture({ document: draft.source.id, rev: draft.source.rev, name });
    } catch {
      // Without a preview the picture cannot be chosen.
    }
    if (composer !== draft) return url && URL.revokeObjectURL(url);
    draft.previews.set(name, url || null);
    // Pictures in the text belong to the article, so they are published unless the author takes them out.
    if (url && !draft.loose.has(name) && draft.picked.size < pictureLimit()) draft.picked.add(name);
    showPreviews();
  }
}

function showPreviews() {
  for (const label of $("dialog").querySelectorAll("[data-picture]")) {
    const { name } = composer.available[label.dataset.picture];
    const url = composer.previews.get(name);
    label.querySelector("input").disabled = !url;
    label.querySelector("input").checked = composer.picked.has(name);
    label.querySelector("span").textContent = url === null ? `${name}（无法处理，不能公开）` : !url ? `${name}（正在处理）` :
      composer.loose.has(name) ? `${name}（正文没有引用）` : name;
    if (url) {
      const image = label.querySelector("img");
      if (image.getAttribute("src") !== url) image.src = url;
      image.hidden = false;
    }
  }
}

// The text as it will be published.
function finalText() {
  if (!composer.placed) return composer.text;
  return renumberPictures(composer.text, composer.available.flatMap(({ name }, index) => composer.picked.has(name) ? [index] : []));
}
const onlyPictures = "正文里只有图片，且都没有勾选。请填写正文，或勾选图片。";
const picked = () => composer.available.map(({ name }) => name).filter(name => composer.picked.has(name));

function compose(fields) {
  if (composer && fields && !window.confirm("已有一条未发布的草稿，要用新内容替换吗？")) fields = null;
  if (fields) dropComposer();
  if (!composer) composer = { available: [], loose: new Set(), picked: new Set(), previews: new Map(), kind: "annotation", title: "", text: "", url: "", nickname, request: crypto.randomUUID(),
    attempted: false, ...fields };
  if (composer.attempted) return previewPublication();
  const { kind, source, notes, images, localPaths, available, anchor } = composer;
  publicForm(kind === "clip" ? "推荐剪藏到广场" : "公开一条内容", "compose-form", `
    ${source ? `<p>已去掉 ${notes} 处私人批注或划线标记，${composer.placed ? "「［图片 1］」这样的标记是图片的位置，公开后显示为图片。" : `正文里的 ${images} 处图片引用也已去掉。`}请通读正文，确认没有其他私人内容。</p>` : ""}
    ${localPaths ? '<p class="error">正文里有像本机文件路径的文字，请检查后再公开。</p>' : ""}
    <label>标题<input name="title" maxlength="256" required></label>
    <label>公开昵称<input name="nickname" maxlength="64" required></label>
    <p class="muted">昵称归第一个使用的人，不能和别人相同或相近。</p>
    <label>原文链接（可不填）<input name="url" type="url" placeholder="https://" maxlength="2048"></label>
    <label>正文<textarea name="text" rows="10" required></textarea></label>
    ${anchor ? "<p>其他成员读到同一篇文章时，这条内容也会显示在这一段旁边。</p>" : ""}
    ${available.length ? `<fieldset class="public-pick"><legend>随正文公开的图片（不想公开的取消勾选，最多 ${pictureLimit()} 张）</legend>
      <p class="muted">拍摄地点、设备等附带信息会去掉。画面里的人脸、文字和地点不会处理，请看一遍。</p>
      ${available.map(({ name }, index) => `<label data-picture="${index}"><input type="checkbox" name="picture" value="${index}" disabled${
        composer.picked.has(name) ? " checked" : ""}><img alt="" hidden><span></span></label>`).join("")}</fieldset>` : ""}
    <label class="automation-choice"><input type="checkbox" name="rights" required> 我有权公开这些内容</label>`, "预览");
  const form = $("compose-form");
  const keys = ["title", "nickname", "url", "text"];
  for (const key of keys) form.querySelector(`[name="${key}"]`).value = composer[key];
  if (available.length) {
    showPreviews();
    loadPreviews(composer);
    form.addEventListener("change", event => {
      if (!composer || event.target.name !== "picture") return;
      const { name } = composer.available[event.target.value];
      if (event.target.checked && composer.picked.size >= pictureLimit()) {
        event.target.checked = false;
        return notify(`最多公开 ${pictureLimit()} 张图片。`, true);
      }
      composer.picked[event.target.checked ? "add" : "delete"](name);
    });
  }
  form.addEventListener("input", event => { if (composer && keys.includes(event.target.name)) composer[event.target.name] = event.target.value; });
  form.addEventListener("submit", event => {
    event.preventDefault();
    if (!composer) return;
    for (const key of keys) composer[key] = form.querySelector(`[name="${key}"]`).value;
    if (!form.querySelector("[name=rights]").checked) return notify("请先确认有权公开这些内容。", true);
    if (keys.some(key => key !== "url" && !composer[key].trim())) return notify("请填写标题、公开昵称和正文。", true);
    if (composer.available.some(({ name }) => !composer.previews.has(name) || composer.previews.get(name) === "")) {
      return notify("图片还在处理，请稍候再预览。", true);
    }
    if (!finalText().trim()) return notify(onlyPictures, true);
    const limit = composer.kind === "clip" ? 300000 : 50000;
    if ([...composer.text].length > limit) return notify(`正文最多 ${limit / 10000} 万字。`, true);
    if (composer.url.trim() && !composer.url.trim().startsWith("https://")) return notify("原文链接需要以 https:// 开头，也可以留空。", true);
    previewPublication();
  });
}

function previewPublication() {
  const { kind, title, url, attempted, anchor, previews } = composer;
  const names = picked();
  modal("确认公开内容", `<div data-public><dl class="execution-facts">
    <div><dt>受众</dt><dd>这台 Cloud 的所有成员</dd></div><div><dt>署名</dt><dd>${esc(composer.nickname)}（管理员能看到是你发布的）</dd></div>
    <div><dt>类型</dt><dd>${kind === "clip" ? "剪藏" : "批注"}，${names.length ? `含下面 ${names.length} 张图片，不含其他附件` : "不含图片和附件"}</dd></div>
    ${anchor ? "<div><dt>位置</dt><dd>广场，以及同一篇文章的这一段旁边</dd></div>" : ""}
    ${url.trim() ? `<div><dt>原文</dt><dd>${esc(url.trim())}</dd></div>` : ""}</dl>
    <h3>${esc(title)}</h3>${publicBody(finalText(), names.map(name => previews.get(name)), "将公开的图片")}
    ${attempted ? '<p class="error">上次发布没有收到结果。再次确认会按原内容核对，不会重复发布。</p>' : ""}</div>`,
    button("稍后处理", "close") + (attempted ? "" : button("返回编辑", "compose-edit")) + button("确认公开", "compose-publish", "", "primary"));
}

function publish() {
  if (!composer) return;
  const draft = composer;
  const { request, kind, title, source, anchor } = draft;
  const text = finalText();
  const names = picked();
  const url = draft.url.trim();
  return run(async () => {
    try {
      const receipt = await post("publication_publish", { request, kind, title: title.trim(), text, nickname: draft.nickname.trim(),
        confirm: true, ...(url ? { url } : {}), ...(source ? { source } : {}),
        ...(names.length ? { pictures: names } : {}), ...(anchor ? { anchor } : {}) });
      if (typeof receipt.id !== "string") throw new APIError(502, "发布回执格式不匹配");
    } catch (error) {
      if (connectionFailure(error)) {
        draft.attempted = true;
        previewPublication();
      }
      if (["storage_limit", "nickname_taken", "nickname_reserved", "nickname_limit", "nickname_invalid"].includes(error.message)) {
        // The service looks for an earlier post first, so nothing was published and the draft can be changed again.
        draft.attempted = false;
        previewPublication();
      }
      if (["revision_conflict", "not_found"].includes(error.message)) {
        // The confirmed preview no longer matches the private document.
        delete draft.source;
        delete draft.anchor;
        draft.available = [];
        draft.picked.clear();
        const empty = !finalText().trim();
        if (empty) compose(); else previewPublication();
        return notify(`原文在预览后有修改或已归档，没有发布。${names.length ? "图片已移除。" : ""}${
          anchor ? "这条内容只会显示在广场。" : ""}${empty ? "正文里只有图片，请填写正文或重新选择文稿。" : "请核对正文，再次确认会按上面的内容公开。"}`, true);
      }
      throw error;
    }
    nickname = draft.nickname.trim();
    dropComposer();
    $("dialog").close();
    setView("published");
    square = null;
    await readPublications();
    notify("已公开。可以随时在这里撤回。");
  });
}

function confirmPublic(title, message, label, action, value) {
  modal(title, `<p data-public>${message}</p>`, button("返回", "close") + button(label, action, value, "primary"));
}

function changePublication(operation, data, message) {
  return run(async () => {
    await post(operation, { ...data, confirm: true });
    $("dialog").close();
    await readPublications();
    notify(message);
  }, () => { if ($("dialog").open) $("dialog").close(); return "请刷新核对状态。"; });
}

// Returns true when the action belongs to this section.
function publicAction(action, value) {
  if (!/^(public|square|compose)-/.test(action)) return false;
  if (!canPublic()) return true;
  const source = directory?.sources.find(entry => entry.id === value);
  switch (action) {
    case "public-reload": loadPublicView(); break;
    case "public-items": run(() => readDirectory(value)); break;
    case "public-more":
      run(async () => {
        const page = await readLatest(directory.filter, directory.next);
        const seen = new Set(directory.items.map(item => item.id));
        directory.items.push(...page.items.filter(item => !seen.has(item.id)));
        directory.next = page.next;
      });
      break;
    case "public-follow": changeDirectory("public_follow", { id: value, follow: true }, "已关注。新内容不会自动抓取。"); break;
    case "public-unfollow": changeDirectory("public_follow", { id: value, follow: false }, "已取消关注。已收录的文章和笔记保留。"); break;
    case "public-collect": collectPublic(value); break;
    case "public-suggest": suggestForm(); break;
    case "public-add": publicSourceForm(); break;
    case "public-edit": if (source) publicSourceForm(source); break;
    case "public-check": changeDirectory("public_source_check", { id: value }, "已安排检查，请稍后重新读取。"); break;
    case "public-remove":
      if (source) confirmPublic(`移除 ${source.name}？`, "目录不再显示和更新这个来源。成员已收录的文章保留。", "确认移除", "public-remove-confirm", value);
      break;
    case "public-remove-confirm": if (source) changeDirectory("public_source_remove", { id: value, revision: source.revision }, "已移除。"); break;
    case "public-accept": case "public-decline":
      changeDirectory("public_review", { id: value, accept: action === "public-accept" }, action === "public-accept" ? "已加入目录。" : "已标记为不采纳。");
      break;
    case "square-more": run(() => readPublications(true)); break;
    case "square-hidden": square = { view, hidden: !square?.hidden, items: [], next: null }; loadPublicView(); break;
    case "square-pictures": {
      const page = square, count = square?.items.find(item => item.id === value)?.pictures;
      if (!Number.isSafeInteger(count) || count > 100) break;
      run(async () => {
        const urls = [];
        try {
          for (let position = 0; position < count; position++) urls.push(await readPicture({ id: value, position }));
        } catch (error) {
          urls.forEach(url => URL.revokeObjectURL(url));
          throw error;
        }
        if (square !== page || pictures.has(value)) return urls.forEach(url => URL.revokeObjectURL(url));
        pictures.set(value, urls);
      });
      break;
    }
    case "square-withdraw":
      confirmPublic("撤回这条公开内容？", "广场将不再显示。别人已保存的副本无法收回。原文不受影响。", "确认撤回", "square-withdraw-confirm", value); break;
    case "square-withdraw-confirm": changePublication("publication_withdraw", { id: value }, "已撤回。"); break;
    case "square-hide":
      confirmPublic(square?.hidden ? "恢复显示？" : "下架这条内容？", square?.hidden ? "广场会重新显示这条内容，作者已撤回的除外。" :
        "广场将不再显示，作者会在自己的记录里看到下架状态。", square?.hidden ? "确认恢复" : "确认下架", "square-hide-confirm", value);
      break;
    case "square-hide-confirm": changePublication("publication_hide", { id: value, hidden: !square?.hidden }, square?.hidden ? "已恢复显示。" : "已下架。"); break;
    case "compose-clip": chooseClip(); break;
    case "compose-choose": prepareClip(value); break;
    case "compose-new": compose({}); break;
    case "compose-resume": case "compose-edit": compose(); break;
    case "compose-discard":
      if (window.confirm(composer?.attempted ? "上次发布可能已成功，请先在「我公开的」核对。仍要放弃草稿？" : "放弃这条草稿？")) { dropComposer(); render(); }
      break;
    case "compose-publish": publish(); break;
    case "compose-note": if (reading?.data && !reading.returning) publishNote(reading, Number(value)); break;
  }
  return true;
}

function jobTitle(job) {
  return job.title || inbox.items.find(item => item.job === job.id)?.title || (job.video ? `节目 ${job.video}` : "节目任务 " + job.id.slice(0, 8));
}

function jobProgress(job) {
  const step = job.state === "running" && typeof job.progress === "string" ? job.progress : "";
  return [taskState(job.state), step || taskStage(job.stage)].filter(Boolean).join(" · ");
}

const batchActions = { pause: "暂停", resume: "恢复", cancel: "取消", retry: "重试" };
const batchLimit = 100;
const jobActionForControl = new Map([
  ["pause", "pause"], ["resume", "resume"], ["cancel", "cancel"], ["confirm-cancel", "cancel"],
  ["prepare-retry", "retry"], ["retry", "retry"], ["job-reader", "reader"]
]);

function canJobAction(action, job, batch = false) {
  if (!job || (batch && (!canBatch || (!canProcessEpisodes && action !== "cancel")))) return false;
  if (["pause", "resume"].includes(action) && !canPause) return false;
  if (action === "resume" && !canProcessEpisodes) return false;
  if (action === "retry" && !canRetry) return false;
  // Writing the missing summary of a finished manuscript. It takes the member's own model. Several at once only where the
  // service says how many requests each may send, which the dialog adds up.
  if (action === "retry" && job.canSummarize === true && (!batch || job.mostCalls > 0)) return true;
  if (action === "recollect") return !batch && canProcessEpisodes && job.canRecollect === true;
  if (action === "reader" && (capabilities?.reading !== true || job.state !== "done")) return false;
  if (capabilities?.taskExecution !== true) return action === "status";
  return Array.isArray(job.execution?.actions) && job.execution.actions.includes(action);
}

const canChangeJob = (action, job) => canJobAction(action, job, true);
const listedJob = id => jobs?.find(job => job.id === id) ?? results.jobs.find(job => job.id === id);

// The service runs a paid model only when it is told which one the member saw.
let shownModel = null;
const showModel = terms => { shownModel = ownModel(terms) ? terms.model : null; return shownModel; };

async function requestJob(operation, id) {
  const job = await post(operation, { id, ...(["retry", "recollect"].includes(operation) && shownModel ? { model: shownModel } : {}) });
  if (job.id !== id || typeof job.state !== "string") throw new APIError(502, "任务状态格式不匹配");
  return job;
}

function selectedJobs(visible = visibleJobs()) {
  return visible.filter(job => Number.isInteger(job.revision) && jobSelection.get(job.id) === job.revision);
}

function visibleJobs() {
  const state = $("job-state").value;
  return (jobs ?? []).filter(job => !state || job.state === state);
}

function renderJobs() {
  const lookup = `<form id="job-lookup" class="panel">
    <label for="job-lookup-id">任务 ID</label>
    <input id="job-lookup-id" type="text" required maxlength="128" autocomplete="off" spellcheck="false">
    <button type="submit">查询任务</button>
  </form>`;
  if (jobs === null) return lookup + renderArticles() + empty("尚未读取任务", "可刷新查看服务端的最近任务。");
  if (!jobs.length) return lookup + renderArticles() + empty("暂无任务", "启动的节目任务会出现在这里。");
  const visible = visibleJobs();
  const chosen = selectedJobs(visible);
  const eligible = visible.filter(job => Number.isInteger(job.revision) &&
    Object.keys(batchActions).some(action => canChangeJob(action, job)));
  const all = eligible.length > 0 && eligible.every(job => jobSelection.has(job.id));
  const toolbar = canBatch ? `<div class="batch-bar">
    <p>已选 ${chosen.length} 条</p><div class="actions">
      ${button(all ? "取消可见已选" : "全选可见可操作项", "select-jobs", "", "", !eligible.length || (!all && eligible.length > batchLimit))}
      ${button("清除选择", "clear-jobs", "", "", !chosen.length)}
      ${chosen.length ? Object.entries(batchActions).map(([action, label]) =>
        button("批量" + label, "prepare-batch", action, "", !chosen.every(job => canChangeJob(action, job)))).join("") : ""}
    </div></div>` : "";
  return lookup + renderArticles() + `<section class="bucket"><div class="panel"><h2>最近任务</h2>
    <p class="muted">${visible.length ? `显示 ${visible.length} 条 · 服务端最多返回最近 100 条` : "没有匹配的任务，可切换状态筛选。"}</p></div>
    ${toolbar}
    ${visible.map(job => `<article class="row">
      ${canBatch && eligible.includes(job) ? `<label class="check"><input type="checkbox" data-job-select="${esc(job.id)}"
        aria-label="选择 ${esc(jobTitle(job))}" ${jobSelection.has(job.id) ? "checked" : ""}
        ${!jobSelection.has(job.id) && chosen.length >= batchLimit ? "disabled" : ""}></label>` : ""}
      <div class="title"><strong>${esc(jobTitle(job))}</strong>
      <small>${esc([jobProgress(job), job.updated || job.created ? date(job.updated || job.created) : ""].filter(Boolean).join(" · "))}</small>
      </div>${button("查看任务", "job", job.id)}</article>`).join("")}</section>`;
}

// The form in which the service, the phone and 1.0 write a summary above an article.
const isOrganized = text => /^\*由 [^\n]*\*[ \t]*$[^]*?^## 原文[ \t]*$/m.test(String(text ?? "").replace(/\r\n?/g, "\n"));

const articleFailure = error => ({
  storage_limit: "你的存储空间已满，没有写入。", article_changed: "整理时文章被修改过，没有写入。重试会用新的正文。",
  article_shared: "文章正在共享，没有写入。请先停止共享再重试。", model_unavailable: "整理用的模型已更换或移除，请重试。",
  already_organized: "这篇文章已经有小结了。", article_short: "文章太短，不需要整理。", article_long: "文章太长，不能整理。"
})[error] ?? jobFailure(error).replace(/^文稿已保留。/, "原文没有改动。");

function renderArticles() {
  if (!articles?.items.length) return "";
  const states = { queued: "排队中", running: "正在整理", failed: "没有完成", done: "已整理" };
  return `<section class="bucket" id="article-tasks"><div class="panel"><h2>文章整理</h2>
    <p class="muted">${articles.open ? `还有 ${esc(articles.open)} 篇没有完成 · ` : ""}小结和译文写在文章里</p></div>
    ${articles.items.map(item => `<article class="row"><div class="title"><strong>${esc(item.title)}</strong>
      <small>${esc([item.progress || states[item.state] || item.state, date(item.updated)].filter(Boolean).join(" · "))}</small>
      ${item.state === "failed" ? `<small class="error">${esc(articleFailure(item.error))}</small>` : ""}</div>
      ${["queued", "running"].includes(item.state) ? button("取消", "article-cancel", item.id) : ""}
      ${item.state === "failed" && articleModel() ? button("重试", "article-ask", item.id) : ""}
      ${button("打开文章", "document", item.id)}</article>`).join("")}</section>`;
}

function askArticle(id) {
  run(async () => {
    if (!adoptCapabilities(await post("capabilities"))) return;
    const model = articleModel();
    if (!model) return notify("还没有选模型。请先在「我的 → 整理节目的模型」里选择。", true);
    pendingArticle = { id, model };
    const show = () => modal("翻译并写小结", `<p>由 ${esc(model)} 写小结，外文同时逐段翻译，费用由模型服务商向你收取。</p>
      <p>小结放在文章最前面，译文放在每段下面，原文一字不改。划线和笔记会保留。</p>`,
      button("返回", "close") + button("开始", "article-organize", id, "primary"));
    if (reading?.id === id) returnFromReader(show);
    else show();
  });
}

function organizeArticle(id) {
  if (pendingArticle?.id !== id) return;
  run(async () => {
    await post("article_organize", pendingArticle);
    pendingArticle = null;
    $("dialog").close();
    await loadArticles();
    notify("已开始整理，通常几分钟完成。进度在「任务」里看。");
  });
}

function prepareBatch(action) {
  const chosen = selectedJobs();
  if (!canBatch || !chosen.length || chosen.length > batchLimit || !chosen.every(job => canChangeJob(action, job))) return;
  const payload = { action, items: chosen.map(({ id, revision }) => ({ id, revision })) };
  if (action === "pause" || action === "resume") {
    changeBatch(payload);
    return;
  }
  run(async () => {
    const caps = action === "retry" ? await post("capabilities") : null;
    if (caps && (!adoptCapabilities(caps) || !canBatch || !canProcessEpisodes)) return;
    if (!chosen.every(job => canChangeJob(action, job))) return;
    const known = Number.isInteger(caps?.remaining) && caps.remaining >= 0;
    const enough = known && caps.remaining >= chosen.length;
    const model = caps ? showModel(caps.episodeTerms) : null;
    pendingBatch = model ? { ...payload, model } : payload;
    modal(`确认批量${batchActions[action]}`, `<p>将${batchActions[action]}已选的 ${chosen.length} 条任务。</p>
      ${model ? `<p>由 ${esc(model)} 翻译和写小结，费用由模型服务商向你收取。</p>` : ""}
      ${model && chosen.some(job => job.mostCalls) ? `<p>已有文稿的 ${chosen.filter(job => job.mostCalls).length} 条最多发 ${chosen.reduce((sum, job) => sum + (job.mostCalls ?? 0), 0)} 次模型请求。</p>` : ""}
      ${caps ? `<p>${known ? `当前剩余额度 ${caps.remaining} 次，本批重试需要 ${chosen.length} 次。` : "当前剩余额度无法确认。"}</p>` : ""}`,
      button("返回", "close") + button("确认" + batchActions[action], "confirm-batch", "", "primary", Boolean(caps) && !enough));
  });
}

function changeBatch(payload) {
  if (!canBatch || !payload || (!canProcessEpisodes && payload.action !== "cancel")) return;
  const chosen = selectedJobs();
  const revisions = new Map(chosen.map(job => [job.id, job.revision]));
  if (view !== "jobs" || chosen.length !== payload.items.length ||
      !payload.items.every(({ id, revision }) => revisions.get(id) === revision) ||
      !chosen.every(job => canChangeJob(payload.action, job))) {
    clearJobSelection();
    render();
    notify("任务选择已变化，请重新选择。", true);
    return;
  }
  run(async () => {
    if (!await verifyProcessing(payload.action, chosen.length, true)) return;
    if (!chosen.every(job => canChangeJob(payload.action, job))) return;
    adoptJobs(await post("job_batch", payload));
    jobSelection.clear();
    pendingBatch = null;
    if ($("dialog").open) $("dialog").close();
    notify(`已${batchActions[payload.action]} ${payload.items.length} 条任务。`);
  }, async error => {
    pendingBatch = null;
    if ($("dialog").open) $("dialog").close();
    if (error.status !== 409) return "";
    jobSelection.clear();
    try {
      await loadJobs();
      return "已刷新任务，请重新选择。";
    } catch (refreshError) {
      if ([401, 403].includes(refreshError.status)) disconnect("会话已失效或访问权限已撤销，请重新连接。", true);
      else jobs = null;
      return "任务刷新失败，请手动刷新。";
    }
  });
}

function modal(title, body, actions = button("关闭", "close")) {
  showDialog(false, `<h2 id="dialog-title">${esc(title)}</h2>${body}
    <div class="feedback" role="status" data-dialog-feedback hidden></div><div class="actions">${actions}</div>`);
}

// Under the article page lie the list and the top bar. Only the side bar stays in use.
function setBehind(behind) {
  for (const part of [$("workspace"), document.querySelector(".top")]) part.inert = behind;
}
let turning = false;
function showDialog(asPage, html) {
  const dialog = $("dialog");
  const wasPage = dialog.classList.contains("as-page");
  if (dialog.open && wasPage !== asPage) {
    // The same element changes its place. Nobody has closed anything.
    turning = true;
    dialog.close();
    turning = false;
  }
  dialog.classList.toggle("as-page", asPage);
  setBehind(asPage);
  dialog.innerHTML = html;
  if (dialog.open) dialog.querySelector("button, input, select")?.focus();
  else if (asPage) dialog.show();
  else dialog.showModal();
  keepStep();
}

// The browser's own back button closes what is open first, then goes back through the pages.
// A step names its page. `open` marks the one that an article or a form added on top.
const steps = globalThis.history?.pushState ? globalThis.history : null;
let stepping = false, laterStep = null, backing = null;
// What was chosen on the shelf can name a private source, and steps outlive the account.
// So a step holds a number only. The list goes with the session.
let choices = [];
function place() {
  if (!["shelf", "lookback"].includes(view) || !inbox) return { view };
  const chosen = JSON.stringify((view === "shelf" ? shelf : lookback).choice());
  if (chosen === "{}") return { view };
  if (!choices.includes(chosen)) choices.push(chosen);
  return { view, choice: choices.indexOf(chosen) };
}
const choiceOf = step => { try { return JSON.parse(choices[step.choice]); } catch { return null; } };
const samePlace = (a, b) => a?.view === b?.view && a?.choice === b?.choice;
function keepStep() {
  if (steps && !steps.state?.open) steps.pushState({ ...place(), open: true }, "");
}
// Leaves the step of what was closed. The page may change before the browser gets there.
function dropStep() {
  if (backing) return;
  const { view: from, choice } = steps.state;
  const left = backing = { view: from, choice };
  steps.back();
  // Without an answer from the browser, later steps must not wait for it.
  setTimeout(() => {
    if (backing !== left) return;
    backing = null;
    if (inbox && !$("dialog").open) steps.replaceState(place(), "");
  }, 1000);
}
// A code or key on the page is shown once. Nobody should lose it by one key or by going back.
const leavesSecret = () => !access.secret() || window.confirm("页面上的码或密钥只显示这一次。离开后就看不到了，确定已经存好？");

function stepView(replace = false) {
  if (!steps || stepping || backing) return;
  const { state } = steps;
  if (samePlace(state, place())) {
    if (state.open) dropStep();
  // What was open is gone, so the page takes over its step.
  } else steps[replace || state?.open || !state?.view ? "replaceState" : "pushState"](place(), "");
}

function deviceList(response) {
  const usable = item => item && typeof item.id === "string" && item.id &&
    typeof item.label === "string" && item.label && Number.isInteger(item.expires);
  const list = name => Array.isArray(response?.[name]) ? response[name].filter(usable) : [];
  return {
    items: list("items"),
    requests: list("requests").filter(item => /^[0-9]{4}$/.test(item.digits)),
    loading: false,
    error: ""
  };
}

async function loadDevices() {
  if (!hasMainMemberIdentity(capabilities)) {
    pairedDevices = noDevices;
    pairingTicket = null;
    return;
  }
  const active = session;
  pairedDevices = { ...noDevices, loading: true };
  try {
    const response = await post("devices");
    if (active !== session) return;
    pairedDevices = deviceList(response);
    settleTicket();
  } catch (error) {
    if (active !== session) return;
    if (error.status === 401) return disconnect("会话已失效，请重新连接。", true);
    pairedDevices = { ...noDevices, error: errorText(error) };
  }
}

// A code is used up as soon as a phone answers it, so the picture goes away with it.
function settleTicket() {
  if (!pairingTicket) return;
  const answered = [...pairedDevices.requests, ...pairedDevices.items].some(item => item.id === pairingTicket.id);
  if (answered || pairingTicket.expires * 1000 <= Date.now()) pairingTicket = null;
}

// While a code or a request is on screen, look for the phone's answer. Draw again only when something changed.
let pairingWatch = false;
async function watchPairing() {
  if (pairingWatch || busy || view !== "profile" || (!pairingTicket && !pairedDevices.requests.length)) return;
  const active = session, before = JSON.stringify([pairedDevices, pairingTicket?.id]);
  pairingWatch = true;
  try {
    const response = await post("devices");
    if (active !== session || busy || view !== "profile") return;
    pairedDevices = deviceList(response);
    settleTicket();
    if (JSON.stringify([pairedDevices, pairingTicket?.id]) !== before) render();
  } catch (error) {
    // The regular access check decides whether the session ended.
    if (active === session && pairingTicket && pairingTicket.expires * 1000 <= Date.now()) {
      pairingTicket = null;
      if (view === "profile") render();
    }
  } finally {
    pairingWatch = false;
  }
}
setInterval(watchPairing, 2000);

async function issuePairing() {
  if (!hasMainMemberIdentity(capabilities)) return;
  const active = session;
  await run(async () => {
    if (!adoptCapabilities(await post("capabilities")) || !hasMainMemberIdentity(capabilities)) return;
    const receipt = await post("pair", { confirm: true });
    if (active !== session) return;
    pairingTicket = null;
    if (typeof receipt?.id !== "string" || typeof receipt?.pairing !== "string" || !Number.isInteger(receipt?.expires)) {
      return notify("配对码响应格式不完整。", true);
    }
    const ticket = { id: receipt.id, pairing: receipt.pairing, expires: receipt.expires };
    if (receipt.confirm === true) {
      const maker = globalThis.sparkPairing;
      ticket.at = maker?.addresses(receipt, location) ?? [];
      if (!ticket.at.length) {
        await post("unpair", { id: receipt.id });
        return notify(capabilities.service === "team" ? "手机还连不上这个服务。请退出并重新打开「Spark Team」，在询问是否允许手机连接时输入 y，再回来配对。" :
          "手机连不上当前地址。请用服务的 HTTPS 地址打开本页，再回来配对。", true);
      }
      ticket.cert = typeof receipt.cert === "string" ? receipt.cert : "";
      ticket.link = maker.link(ticket, capabilities.service, ticket.at);
    }
    pairingTicket = ticket;
    notify(ticket.link ? "已生成二维码，5 分钟内有效。" : "已生成一次性配对码，5 分钟内有效。");
  });
}

async function answerPairing(id, allow) {
  if (!hasMainMemberIdentity(capabilities)) return;
  const active = session;
  await run(async () => {
    if (!adoptCapabilities(await post("capabilities")) || !hasMainMemberIdentity(capabilities)) return;
    let message = allow ? "已允许，手机现在可以阅读。" : "已拒绝，那台手机读不到任何资料。如果你的手机提示配对码已被使用，请重新生成。";
    try {
      await post(allow ? "pair_allow" : "pair_deny", { id });
    } catch (error) {
      if (![404, 409].includes(error.status)) throw error;
      message = "这个请求已经过期或已有答复，请核对设备列表。";
    }
    if (active !== session) return;
    await loadDevices();
    notify(message);
  });
}

async function revokeDevice(id) {
  if (!hasMainMemberIdentity(capabilities)) return;
  if (!window.confirm("解绑后该设备将立即失去访问权限，是否继续？")) return;
  const active = session;
  await run(async () => {
    if (!adoptCapabilities(await post("capabilities")) || !hasMainMemberIdentity(capabilities)) return;
    await post("unpair", { id });
    if (active !== session) return;
    if (pairingTicket?.id === id) pairingTicket = null;
    await loadDevices();
    if (view === "profile") render();
    notify("已解绑设备。");
  });
}

async function refreshProfile(manual) {
  const active = session;
  await run(async () => {
    if (!adoptCapabilities(await post("capabilities"))) return;
    await load();
    if (active === session && hasMainMemberIdentity(capabilities)) {
      await loadDevices();
      await research?.loadOrphans();
    }
  }, error => {
    if (!connectionFailure(error)) disconnect("无法核实账号状态，请重新连接。", true);
  });
  if (active === session && view === "profile") {
    render();
    (manual ? document.querySelector('[data-action="profile-refresh"]') : $("navigation").querySelector('[data-value="profile"]'))?.focus();
  }
}

function setView(next) {
  if (!canOpenView(next) || (publicViews.has(next) && !canPublic())) return;
  if (view !== next) {
    if (view === "research") notify();
    recentGeneration++;
    recentReviews = [];
    relay = "";
    reviewTicket++;
    resetFilters();
    shelfPage = null;
    pairingTicket = null;
    access.leave();
    shelf.clear();
    lookback.clear();
    $("shelf-query").value = "";
  }
  view = next;
  stepView();
}

// Loads what the page needs. Pages that only show the subscription list need nothing more.
function enter(name) {
  if (view !== name || !inbox) return true;
  if (publicViews.has(name)) loadPublicView();
  else if (name === "profile") refreshProfile(false);
  else if (name === "review") { listReviews(); verifyReview(); }
  else if (name === "lookback") { render(); shelf.loadFacets(); lookback.load(); }
  else if (name === "research") research.enter();
  else if (name === "members") access.enter();
  else if (name === "trash") editor.loadBin();
  else if (name === "brief") { render(); shelf.loadFacets(); shelf.loadBrief(); }
  else if (name === "browse") { render(); shelf.loadFacets(); shelf.loadHome(); shelf.loadSources(); }
  else if (isShelf()) loadShelf();
  else if (["jobs", "overview", "results"].includes(name)) run(loadJobs);
  else return false;
  return true;
}

function clearJobSelection() {
  jobSelection.clear();
  if (pendingBatch && $("dialog").open) $("dialog").close();
  pendingBatch = null;
}

function resetFilters() {
  clearJobSelection();
  for (const id of ["kind", "group", "source", "state", "job-state", "search"]) $(id).value = "";
}

function changeSelection(id, checked) {
  if (checked && selectable(getItem(id)) && !ignored.has(id)) {
    if (!selected.has(id)) allowAudio = false;
    selected.add(id);
  } else if (selected.delete(id)) allowAudio = false;
}

function reconcile(error, always = false) {
  if (always || !(error instanceof APIError) || [404, 409].includes(error.status) || error.status >= 500) {
    return load().then(() => "已重新读取清单，请核对操作结果。", refreshError => {
      if ([401, 403].includes(refreshError.status)) disconnect("会话已失效或访问权限已撤销，请重新连接。", true);
      return "请先刷新清单核对操作结果。";
    });
  }
  return "";
}

async function check(ids, everything = false) {
  if (!ids.length) return;
  await run(async () => {
    const before = new Set(inbox.items.filter(item => item.state === "new").map(item => item.id));
    for (let offset = 0; offset < ids.length; offset += 6) {
      if (ids.length > 6) notify(`正在检查，已完成 ${offset} / ${ids.length} 个来源…`);
      adopt(await post("subscription_check", { ids: ids.slice(offset, offset + 6), ...(everything ? { everything: true } : {}) }));
      if (!inbox) return;
    }
    const added = inbox.items.filter(item => item.state === "new" && !before.has(item.id)).length;
    const found = `${added ? `新增 ${added} 条` : "没有新增条目"}${added && view !== "inbox" ? "，在「待处理」里" : ""}。`;
    const waiting = inbox.checking?.length ?? 0;
    const short = ids.some(id => inbox.partial?.includes(id)) ? "有的频道往期列表没有读完，可以稍后再试。" : "";
    notify((waiting ? `已检查，${found}${waiting} 个来源仍在后台检查，请稍后刷新清单。` : `检查完成，${found}`) + short);
  }, reconcile);
}

const scheduleIntervals = { 0: "仅手动", 60: "每小时", 360: "每 6 小时", 1440: "每天" };
const runStates = { checked: "已检查", failed: "检查失败", queued: "已排队", quota: "额度不足", disabled: "已停用", storage_limit: "存储空间已满，没有检查" };

function scheduleSummary(source) {
  const next = source.interval && source.nextCheck > 0 ? ` · 下次 ${date(source.nextCheck)}` : "";
  return `${scheduleIntervals[source.interval] ?? "仅手动"}${source.interval && source.autoCollect ? " · 自动加工" : ""}${next} · ${runStates[source.lastRun] ?? "暂无自动运行记录"}`;
}

function scheduleForm(source) {
  if (!source || source.id.startsWith("single-") || !canAutomate(source)) return;
  const podcast = source.kind === "podcast";
  modal("自动更新", `<p>${esc(source.name)} · ${esc(scheduleSummary(source))}</p>
    <details class="automation-record"><summary>最近运行记录</summary>
      <p>${esc(runStates[source.lastRun] ?? "暂无自动运行记录")}</p>
      <p>最近检查 · ${esc(date(source.checked))}</p>
      ${source.lastQueued > 0 ? `<p>最近入队 · ${esc(source.lastQueued)} 条</p>` : ""}
      ${source.error ? `<p class="error">${esc(sourceError(source.error))}</p>` : ""}</details>
    <form id="schedule-form">
      <label>检查频率<select name="interval">${intervalOptions()}</select></label>
      <p class="muted">自动检查发现的新内容保留在待处理列表，供手动选择。</p>
      ${podcast ? `<label class="automation-choice"><input type="checkbox" name="autoCollect" ${source.autoCollect ? "checked" : ""}
        ${!canProcessEpisodes && !source.autoCollect ? "disabled" : ""}>
        自动加工今后发现的新增视频（仅取字幕）</label>
        ${ownModel(capabilities?.episodeTerms) ? "<small>要自动写小结，请在「我的 → 整理节目的模型」里打开。</small>" : ""}
        ${!canProcessEpisodes ? '<small>当前服务未启用节目处理。</small>' : ""}` : ""}
    </form>`, button("返回", "close") + '<button class="primary" form="schedule-form">保存规则</button>');
  const form = $("schedule-form");
  form.querySelector("select").value = String(source.interval ?? 0);
  form.addEventListener("submit", event => {
    event.preventDefault();
    if (!canSchedule || busy) return;
    const interval = Number(form.querySelector("select").value);
    if (!Object.hasOwn(scheduleIntervals, interval)) return;
    const autoCollect = Boolean(interval && podcast && form.querySelector("[name=autoCollect]").checked);
    if (autoCollect && !canProcessEpisodes) { notify("当前服务未启用节目处理。", true); return; }
    const payload = { ids: [source.id], revisions: [source.automationRevision], interval, autoCollect };
    if (autoCollect && !source.autoCollect) {
      pendingSchedule = { payloads: [payload] };
      modal("确认开启自动加工", `<p>${esc(source.name)} 今后发现的新增视频会自动排队加工。只取字幕，不使用音轨。</p>
        <p>自动加工受账户额度限制。</p>`, button("返回设置", "schedule", source.id) +
        button("确认开启", "confirm-schedule", "", "primary"));
      return;
    }
    saveSchedule(payload);
  });
}

function saveSchedule(...payloads) {
  const collects = payloads.some(payload => payload?.autoCollect);
  if (!canSchedule || !payloads.length || !payloads.every(Boolean)) return;
  if (collects && !canProcessEpisodes) return notify("当前服务未启用节目处理，没有保存。", true);
  return run(async () => {
    const caps = await post("capabilities");
    if (!adoptCapabilities(caps)) return;
    if (!canSchedule || (collects && !canProcessEpisodes)) {
      if ($("dialog").open) $("dialog").close();
      return notify(canSchedule ? "当前服务未启用节目处理，没有保存。" : "当前服务不再提供自动更新，没有保存。", true);
    }
    for (const payload of payloads) adopt(await post("subscription_schedule", payload));
    if ($("dialog").open) $("dialog").close();
    const { interval, ids } = payloads[0];
    const count = payloads.reduce((sum, payload) => sum + payload.ids.length, 0);
    notify(`${count > 1 ? `${count} 个来源` : `「${getSource(ids[0])?.name ?? "来源"}」`}已改为${scheduleIntervals[interval]}${interval ? "检查，很快会先检查一次" : ""}。`);
  }, async error => {
    // Of several requests the first ones may be saved already.
    const several = payloads.length > 1;
    if ($("dialog").open && (several || [404, 409].includes(error.status))) $("dialog").close();
    return reconcile(error, several);
  });
}

// The service writes one rule for all sources of a request. Automatic processing stays as each source has it.
function intervalPayloads(sources, interval) {
  const changed = sources.filter(source => canAutomate(source) && minutes(source) !== interval);
  return [false, true].map(autoCollect => {
    const part = changed.filter(source => Boolean(interval && source.autoCollect) === autoCollect);
    return { ids: part.map(source => source.id), revisions: part.map(source => source.automationRevision), interval, autoCollect };
  }).filter(payload => payload.ids.length);
}

function changeInterval(source, interval, back) {
  if (!source || !Object.hasOwn(scheduleIntervals, interval)) return;
  const payloads = intervalPayloads([source], interval);
  if (!payloads.length) return;
  if (!interval && source.autoCollect) return askIntervals([source], interval, back);
  saveSchedule(...payloads)?.then(back);
}

function askIntervals(all, interval, back) {
  // Without episode processing the service refuses rules that collect, so those sources stay as they are.
  const sources = all.filter(source => !interval || !source.autoCollect || canProcessEpisodes);
  const left = all.length - sources.length;
  const payloads = intervalPayloads(sources, interval);
  if (!payloads.length) return left ? notify("当前服务未启用节目处理，开着自动加工的来源不能改频率。", true) :
    notify(`这些来源已经是${scheduleIntervals[interval]}。`);
  const ids = new Set(payloads.flatMap(payload => payload.ids));
  const changed = sources.filter(source => ids.has(source.id));
  const now = Object.entries(scheduleIntervals).map(([value, label]) =>
    [label, changed.filter(source => minutes(source) === Number(value)).length]).filter(([, count]) => count);
  const collecting = changed.filter(source => source.interval && source.autoCollect).length;
  pendingSchedule = { payloads, back };
  modal(`把 ${ids.size} 个来源改为${scheduleIntervals[interval]}？`, `<p>现在：${now.map(([label, count]) => `${label} ${count} 个`).join("，")}。</p>
    ${interval ? "<p>保存后会先检查一次。新内容留在「待处理」，由你选择收录。</p>" : "<p>以后不再自动检查，可以随时手动检查。</p>"}
    ${collecting ? `<p>${interval ? `其中 ${collecting} 个开着自动加工，会保持打开。` : `其中 ${collecting} 个开着自动加工，会一起关闭。`}</p>` : ""}
    ${left ? `<p>另有 ${left} 个开着自动加工。当前服务未启用节目处理，这几个不改。</p>` : ""}`,
    button("取消", "close") + button("确认修改", "confirm-schedule", "", "primary"));
}

const kindOptions = () => `<option value="info">信息</option><option value="podcast">播客</option>${canGather ? '<option value="meeting">会议</option>' : ""}`;
const meetingHelp = "会议填列出全部录像的议程网页，会自动读出分会。也可以填 YouTube 播放列表，会读出整个列表，但没有分会。";

function sourceForm(source) {
  const fields = source ? canGather && source.kind === "podcast" ?
    `<label><input name="meeting" type="checkbox" ${source.meeting ? "checked" : ""}> 这是一场会议</label>` : "" :
    `<label>类别<select name="kind">${kindOptions()}</select></label>
    ${canGather ? `<p class="muted">${meetingHelp}</p>` : ""}
    <label>订阅地址<input name="url" type="url" placeholder="https://" maxlength="2048" required></label>`;
  modal(source ? "编辑来源" : "新增来源", `<form id="source-form">
    <label>名称<input name="name" value="${esc(source?.name)}" maxlength="128" required></label>
    ${fields}<label>分组<input name="group" value="${esc(source?.group)}" maxlength="128"></label>
    </form>`, button("取消", "close") + '<button class="primary" form="source-form">保存来源</button>');
  $("source-form").addEventListener("submit", event => {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    const fields = { name: data.get("name").trim(), group: data.get("group").trim() };
    if (source) Object.assign(fields, { id: source.id, revision: source.revision },
      canGather && source.kind === "podcast" ? { meeting: data.has("meeting") } : {});
    else Object.assign(fields, { ...asKind(data.get("kind")), url: data.get("url").trim() });
    run(async () => {
      await post("subscription_save", fields);
      $("dialog").close();
      await load();
      notify("来源已保存。");
    }, async error => {
      if (source && [404, 409].includes(error.status)) $("dialog").close();
      return reconcile(error);
    });
  });
}

// Pages cost nothing and come to the private shelf, so they are fetched at once. Episodes go through the usual plan.
let clipping = null; // A started plan whose answer did not arrive.
function clipLinks(lines, model = "") {
  const urls = [];
  for (const line of lines) {
    let address;
    try { address = new URL(line); } catch { /* Reported below. */ }
    // The service takes only what stands in a proper address. Signs that people do copy are written out for it.
    const url = line.replace(/#.*$/s, "").replace(/[<>"^`{|}\s]/g, encodeURIComponent);
    if (address?.protocol !== "https:" || address.username || address.password || !/^https:\/\/[^/\\]/i.test(line) ||
        /\\|%(?![0-9a-f]{2})|\p{C}/iu.test(url) || url.length > 2048 || address.hostname.includes("_")) {
      return notify(`这一行不是可以收录的 HTTPS 链接：${line.length > 80 ? line.slice(0, 80) + "…" : line}`, true);
    }
    // The part after # names a place on the page, not another page.
    if (!urls.includes(url)) urls.push(url);
  }
  if (!urls.length) return notify("请先填写链接。", true);
  if (urls.length > 100) return notify(`一次最多收录 100 个链接，现在有 ${urls.length} 个。`, true);
  let episodes = false;
  const wish = JSON.stringify([urls, model]);
  return run(async () => {
    if (clipping?.wish === wish) return await finishClip();
    const reply = await post("subscription_clip", { urls });
    adopt(reply);
    // Only what was asked for. Other new entries wait for their own choice.
    const entries = () => Array.isArray(reply.clipped) ? reply.clipped.map(getItem).filter(Boolean) : null;
    const dropped = entries()?.filter(item => item.state === "ignored").map(item => item.id) ?? [];
    if (dropped.length) {
      // Asking for it by hand takes back that it was ignored.
      const back = await post("subscription_plan", { version: inbox.version, selected: [], ignore: [], restore: dropped, allowAudio: false, podcasts: true });
      await post("subscription_confirm", { plan: back.plan });
      adopt(await post("subscription_inbox"));
    }
    const clipped = entries();
    const documents = clipped?.map(item => item.document).filter(Boolean) ?? [];
    const alive = documents.length ? await post("versions", { ids: documents }) : {};
    const binned = documents.filter(id => !Object.hasOwn(alive, id)).length;
    const found = clipped?.filter(selectable) ?? [];
    const barred = clipped?.filter(item => item.video && runnable.has(item.state) && !hasJob(item) && !selectable(item)).length;
    const unable = barred ? `${barred} 个视频链接留在待处理，这台服务现在不能整理节目。` : "";
    const known = clipped && clipped.length - found.length - barred;
    const kept = binned ? `${binned} 篇以前收录过，现在在废纸篓里，可以从那里恢复。` : known > 0 && found.length ? `${known} 个链接以前收录过。` : "";
    if (!found.length && binned) {
      $("dialog").close();
      return notify(kept, true);
    }
    if (!found.length || found.some(item => isEpisode(item, true))) {
      $("dialog").close();
      setView("inbox");
      resetFilters();
      if (!found.length) return notify(!clipped ? "已加入待处理，请选择后收录。" : unable || "这些链接已收录过或正在处理，沿用已有条目。", Boolean(unable));
      clearDraft(); // Only these links belong to the plan that opens now.
      organize = Boolean(model);
      for (const item of found) changeSelection(item.id, true);
      episodes = true;
      return;
    }
    const ids = found.map(item => item.id);
    notify("正在抓取正文…");
    const plan = await post("subscription_plan", { version: inbox.version, selected: ids, ignore: [], restore: [], allowAudio: false, podcasts: true, ...(model ? { organize: true } : {}) });
    if (!plan.plan || plan.count !== ids.length || plan.service !== inbox.service || plan.expectedCalls > 0) {
      throw new APIError(502, "计划预览与本次选择不一致");
    }
    // Only the model that stood in the form may work on these.
    if (plan.organizing > 0 && plan.model !== model) throw new APIError(409, "terms_changed");
    const saved = await post("subscription_confirm", { plan: plan.plan });
    if (saved.plan !== plan.plan) throw new APIError(502, "服务未返回已保存计划");
    clipping = { wish, ids, plan: saved.plan, unable, note: kept, warn: binned > 0 };
    await finishClip();
  }, reconcile).then(() => { if (episodes) return preview(); });
}
// Asking again with the same plan returns the first answer, so nothing is fetched twice.
async function finishClip() {
  const { ids, plan, unable, note, warn } = clipping;
  let reply;
  try { reply = await post("subscription_start", { plan }); } catch (error) {
    if (!connectionFailure(error)) clipping = null;
    throw error;
  }
  clipping = null;
  const { documents: added, failed = [], leftOut } = reply;
  if (!Array.isArray(added) || !Array.isArray(failed)) throw new APIError(502, "服务未返回任务或文档清单");
  results.documents = [...new Set([...results.documents, ...added])];
  results.failed = [...results.failed.filter(item => !ids.includes(item.id)), ...failed.map(id => ({ id, title: getItem(id)?.title ?? id }))];
  $("dialog").close();
  await load();
  addedToShelf();
  const bad = failed.length ? `${failed.length} 个链接没有抓到，可在「订阅与待处理」重试。` : "";
  const rest = bad + unable + (warn ? note : "");
  notify(leftOut > 0 ? `存储空间不够，有 ${Number(leftOut)} 条没有收录。请腾出空间，或请管理员提高上限后重试。` :
    `${added.length ? `已收录 ${added.length} 篇${reply.organizing > 0 ? "，正在翻译和写小结" : ""}。` : ""}${rest || note}`, Boolean(rest || leftOut));
}

// Shows what was just saved, unless the person is reading another page.
function addedToShelf(id = "") {
  if (!id) {
    shelf.clear();
    $("shelf-query").value = "";
  }
  if (isShelf()) loadShelf();
  else shelf.loadFacets();
  if (view === "lookback") lookback.load();
}

function importForm() {
  modal("批量导入", `<form id="source-import-form">
    <label>类别<select name="kind">${kindOptions()}</select></label>
    <label>分组<input name="group" maxlength="128"></label>
    <label>订阅地址<textarea name="urls" rows="6" placeholder="每行一个 HTTPS 地址" required></textarea></label>
    </form>`, button("取消", "close") + '<button class="primary" form="source-import-form">导入来源</button>');
  $("source-import-form").addEventListener("submit", event => {
    event.preventDefault();
    const form = event.currentTarget;
    const data = new FormData(form);
    const lines = [...new Set(data.get("urls").split(/\r?\n/).map(line => line.trim()).filter(Boolean))];
    let entries;
    try {
      if (!lines.length) throw new Error();
      entries = lines.map(url => {
        const address = new URL(url);
        if (address.protocol !== "https:" || address.username || address.password || address.hash || url.length > 2048) throw new Error();
        return { name: address.hostname, url, ...asKind(data.get("kind")), group: data.get("group").trim() };
      });
    } catch {
      notify("请逐行输入有效的 HTTPS 订阅地址。", true);
      return;
    }
    run(async () => {
      const remaining = entries.slice();
      const refused = [];
      for (const entry of entries) {
        try { await post("subscription_save", entry); }
        catch (error) {
          if (!(error instanceof APIError) || error.message !== "source_unreadable") throw error;
          refused.push(entry.name);
        }
        remaining.shift();
        form.querySelector('[name="urls"]').value = remaining.map(item => item.url).join("\n");
      }
      $("dialog").close();
      await load();
      notify(`已导入 ${entries.length - refused.length} 个来源。` + (refused.length ? `${refused.join("、")} 的内容抓不到，没有导入。` : ""));
    }, async error => "保留了尚未确认导入的地址。" + await reconcile(error));
  });
}

function showPlan() {
  const plan = staged.preview;
  const count = staged.payload.selected.length;
  const items = staged.payload.selected.map(getItem).filter(Boolean);
  const audioEligible = inbox.episode && items.some(mayListen);
  const episodes = items.filter(item => isEpisode(item, plan.allowAudio)).length;
  const rows = plan.groups.map(group => `<li>${esc(getSource(group.source)?.name ?? group.source)} · ${esc(group.count)} 篇</li>`).join("");
  const location = executionLocations.get(plan.service) ?? "服务位置未提供";
  const destination = count ? "当前账号的私人成果，可在工作台的「成果」查看" : "仅更新当前账号的订阅记录";
  const { ignore, restore } = staged.payload;
  modal(count ? `收录 ${count} 条` : "保存忽略与恢复", `${rows ? `<ul>${rows}</ul>` : ""}
    <p>共 ${esc(plan.count)} 篇 · 模型 ${esc(plan.model || "无")}</p>
    <dl class="execution-facts">
      <div><dt>执行位置</dt><dd>${esc(count ? location : "无需执行采集或整理")}</dd></div>
      <div><dt>结果去向</dt><dd>${esc(destination)}</dd></div>
    </dl>
    ${plan.organizing > 0 ? `<p>${esc(plan.organizing)} 篇文章收录后由 ${esc(plan.model)} 写小结，外文同时翻译，费用由模型服务商向你收取。</p>` : ""}
    ${count > episodes && articleModel() ? `<p><label><span><input type="checkbox" id="organize-articles" ${staged.payload.organize ? "checked" : ""}> 文章也翻译并写小结 · 更改后重新预览</span></label></p>` : ""}
    <p>节目任务 ${episodes} 个 · 剩余任务额度 ${esc(plan.remaining)} 次</p>
    ${ownModel(plan) ? callText(plan) : ""}
    ${ignore.length + restore.length ? `<p>${count ? "同时保存：" : ""}忽略 ${ignore.length} 条 · 恢复 ${restore.length} 条</p>` : ""}
    ${episodes ? `<p>${ownModel(plan) ? "翻译和小结由你选的模型完成，费用由模型服务商向你收取" : "模型费用 0"} · 不上传本机音频。优先使用字幕。</p>` : ""}
    ${audioEligible ? `<p><label><span><input type="checkbox" id="allow-audio" ${plan.allowAudio ? "checked" : ""}> 无字幕时允许转写 · 更改后重新预览</span></label></p>${
      items.some(item => item.audio && !item.captions) ? `<p>${plan.allowAudio ? "普通播客由服务器下载音频并转写，一小时的节目可能要转写一小时。" : "没有文字稿的播客，不允许转写就只收录网页正文。"}</p>` : ""}` : ""}`,
    button("返回选择", "close") + button(count ? `开始收录 ${count} 条` : "保存忽略与恢复", "start", "", "primary"));
}

// One entry can be taken by itself. What else is chosen stays as it is.
async function preview(only = "", choice = { allowAudio: only ? false : allowAudio, organize }) {
  const payload = {
    version: inbox.version, selected: only ? [only] : [...selected], ignore: only ? [] : [...ignored], restore: only ? [] : [...restored], allowAudio: choice.allowAudio, podcasts: true,
    ...(articleModel() ? { organize: choice.organize } : {})
  };
  if (!(payload.selected.length + payload.ignore.length + payload.restore.length)) return;
  staged = null;
  await run(async () => {
    const plan = await post("subscription_plan", payload);
    if (!plan.plan || !Array.isArray(plan.groups) || plan.allowAudio !== payload.allowAudio || plan.count !== payload.selected.length) {
      throw new APIError(502, "计划预览与本次选择不一致");
    }
    const videos = payload.selected.filter(id => isEpisode(getItem(id), payload.allowAudio)).length;
    if (plan.service !== inbox.service || (videos && (!canProcessEpisodes || !localTerms(plan) ||
        plan.expectedCalls !== videos || !Number.isSafeInteger(plan.remaining) || plan.remaining < videos))) {
      throw new APIError(422, "无法确认执行服务、节目额度或费用，请检查服务版本");
    }
    if (plan.organizing > 0 && !ownModel(plan)) throw new APIError(422, "无法确认整理文章的模型，请检查服务版本");
    staged = { preview: plan, payload, videos, only, phase: "preview" };
    // Reading one page costs nothing and leaves nothing to choose, so it starts at once.
    const free = only && !videos && !(plan.organizing > 0) && !articleModel() && !mayListen(getItem(only));
    if (free) await carryOut();
    else showPlan();
  }, planFailed);
}

async function verifyPlanTerms() {
  const count = staged.videos;
  if (!count && !(staged.preview.organizing > 0)) return true;
  const caps = await post("capabilities");
  if (!adoptCapabilities(caps)) return false;
  const agreed = staged && ownModel(staged.preview) === ownModel(caps.episodeTerms) &&
    (!ownModel(caps.episodeTerms) || staged.preview.model === caps.episodeTerms.model);
  if (!agreed || !canProcessEpisodes || !Number.isSafeInteger(caps.remaining) || caps.remaining < count) {
    throw new APIError(409, "执行条件已变化，请重新预览");
  }
  return true;
}

// The plan on screen is saved and started by one press. The terms are read again before each of the two.
async function startPlan() {
  if (staged?.phase === "preview") await run(carryOut, planFailed);
}

function planFailed(error) {
  const saved = staged?.phase === "saved";
  staged = null;
  if ($("dialog").open) $("dialog").close();
  return reconcile(error, saved);
}

async function carryOut() {
  if (!await verifyPlanTerms()) return;
  const saved = await post("subscription_confirm", { plan: staged.preview.plan });
  if (!saved.plan || saved.plan !== staged.preview.plan) throw new APIError(502, "服务未返回已保存计划");
  staged.phase = "saved";
  for (const id of staged.payload.ignore) ignored.delete(id);
  for (const id of staged.payload.restore) restored.delete(id);
  if (!staged.payload.selected.length) {
    clearDraft();
    $("dialog").close();
    await load();
    notify("忽略与恢复记录已保存。");
    return;
  }
  if (!await verifyPlanTerms()) return;
  const response = await post("subscription_start", { plan: staged.preview.plan });
  if (!Array.isArray(response.jobs) || !Array.isArray(response.documents)) throw new APIError(502, "服务未返回任务或文档清单");
  results.jobs = [...new Map([...results.jobs, ...response.jobs].map(job => [job.id, job])).values()];
  results.documents = [...new Set([...results.documents, ...response.documents])];
  const failedIds = new Set(Array.isArray(response.failed) ? response.failed : []);
  results.failed = results.failed.filter(item => !staged.payload.selected.includes(item.id));
  results.failed.push(...staged.payload.selected.filter(id => failedIds.has(id))
    .map(id => ({ id, title: getItem(id)?.title ?? id })));
  for (const id of staged.payload.selected) if (!failedIds.has(id)) selected.delete(id);
  const { only } = staged;
  if (!only) allowAudio = false;
  staged = null;
  if ($("dialog").open) $("dialog").close();
  if (!only) setView("results");
  if (only && !(response.leftOut > 0)) {
    notify(failedIds.size ? "这一条没有抓到，可以稍后再试。" : response.jobs.length ? "已开始处理，可在「任务中心」查看进度。" : "已收录到书架。", Boolean(failedIds.size));
  } else notify(response.leftOut > 0 ? `存储空间不够，有 ${Number(response.leftOut)} 条没有收录。请腾出空间，或请管理员提高上限后重试。` : failedIds.size ? `本次有 ${failedIds.size} 条收录失败，可从结果页重试。` : "处理已启动。", Boolean(failedIds.size));
  await load();
}

function jobFailure(error) {
  return ({ storage_limit: "你的存储空间已满。请腾出空间，或请管理员提高上限后重试。", youtube_access: "YouTube 拒绝访问，可能需要登录验证。未改用音轨。",
    youtube_limited: "YouTube 暂时限流，请稍后重试。",
    captions_pending: "近期发布，字幕可能还在生成，请稍后重试。",
    captions_incomplete: "字幕或转写未覆盖完整节目，未作为完整稿保存。请重试采集。",
    no_captions: "未取得字幕，请检查来源和转写授权。",
    model_unavailable: "文稿已保留。请检查服务端小结模型后重试。",
    model_key: "文稿已保留。模型服务不接受你的密钥，请在「我的」更换后重试。",
    model_credit: "文稿已保留。模型账户余额不足，请充值后重试。",
    model_limited: "文稿已保留。模型服务限流，请稍后重试。",
    model_refused: "文稿已保留。模型服务拒绝了请求，请在「我的」检查模型名称和地址。",
    model_answer: "文稿已保留。模型的回答不合格，可以重试或换一个模型。",
    model_down: "文稿已保留。模型服务连不上，请稍后重试。",
    model_slow: "文稿已保留。模型太久没有答完，没有重发，以免重复计费。可以重试。",
    call_limit: "文稿已保留。模型请求已到确认时的次数，没有再发。重试会先告诉你还要发多少次。",
    asr_missing: "服务器没有安装转写模型，请联系管理员。",
    audio_unavailable: "没有取到完整的音频，或节目超过 10 小时。",
    no_speech: "音频里没有识别到说话声。",
    interrupted: "服务中断，可重试当前步骤。",
    unavailable: "连接超时或服务不可用，请检查网络后重试。",
    stage_failed: "当前步骤失败，请检查服务后重试。" })[error] ?? error;
}

function callText(plan) {
  if (!Number.isSafeInteger(plan.mostCalls)) return "";
  const money = typeof plan.usd === "number" ? `约 $${plan.usd}，最多约 $${plan.mostUsd}` : "这个模型没有价格资料";
  const unknown = plan.unknownLengths > 0 ? ` ${plan.unknownLengths} 期不知道时长，按两小时算。` : "";
  return `<p>节目小结的模型请求约 ${plan.calls} 次，最多 ${plan.mostCalls} 次，到了就停；${money}。文章整理另计。${esc(unknown)}</p>`;
}

function showJob(job) {
  const { id, state, stage } = job;
  activeJob = job;
  const update = entry => entry.id === id ? {
    ...entry, state, stage, revision: job.revision ?? entry.revision, execution: job.execution
  } : entry;
  if (jobs?.some(entry => entry.id === id && (entry.state !== state || entry.stage !== stage ||
      (Number.isInteger(job.revision) && job.revision !== entry.revision)))) jobSelection.delete(id);
  if (jobs) jobs = jobs.map(update);
  results.jobs = results.jobs.map(update);
  const hasExecution = capabilities?.taskExecution === true;
  const execution = hasExecution ? job.execution : null;
  const location = executionLocations.get(execution?.location) ?? "服务未提供";
  const reason = execution?.waitReason;
  const wait = typeof reason === "string" ? (reason ? waitReasons.get(reason) ?? reason : "无") : "服务未提供";
  const actions = [
    ["status", "刷新状态", "job"], ["pause", "暂停任务", "pause"], ["resume", "恢复任务", "resume"],
    ["cancel", "取消任务", "cancel"], ["retry", state === "done" ? "写小结" : "重试", "prepare-retry"],
    ["recollect", "重新取字幕", "prepare-recollect"], ["reader", "打开阅读器", "job-reader"]
  ].filter(([action]) => canJobAction(action, job)).map(([, label, action]) =>
    button(label, action, id, action === "job-reader" ? "primary" : "")).join("");
  modal(jobTitle(job), `<p>${esc(jobProgress(job))}</p>
    <dl class="execution-facts" id="job-execution">
      <div><dt>执行位置</dt><dd>${esc(location)}</dd></div>
      <div><dt>等待原因</dt><dd>${esc(wait)}</dd></div>
    </dl>
    ${state === "pausing" ? "<p>当前采集步骤结束后暂停。</p>" : ""}
    ${job.canRecollect && job.summary && reason ? `<p class="error">没有取到新字幕，已恢复原来的整理稿。${esc(jobFailure(reason))}</p>` : ""}
    ${job.error ? `<p class="error">失败原因 · ${esc(jobFailure(job.error))}</p>` : ""}
    ${job.summary ? `<h3>小结</h3><pre tabindex="0">${esc(job.summary)}</pre>` : ""}
    ${job.transcript ? `<h3>整理稿</h3><pre tabindex="0">${esc(job.transcript)}</pre>` : ""}
    <div class="actions"><span>任务 ID <code>${esc(id)}</code></span>
      ${button("复制 ID", "copy-job-id", id)}</div>
    ${actions ? "" : '<p class="muted">当前没有可用的任务操作。</p>'}`, button("关闭", "close") + actions);
  $("dialog-title").setAttribute("tabindex", "-1");
  $("dialog-title").focus();
}

async function prepareRetry(id, operation = "retry") {
  const current = activeJob;
  const again = operation === "recollect";
  if (current?.id !== id || !canJobAction(operation, current)) return;
  await run(async () => {
    const job = canJobAction("status", current) ? await requestJob("status", id) : current;
    if (!$("dialog").open) return;
    showJob(job);
    if (!canJobAction(operation, job)) {
      notify("任务状态已更新。");
      return;
    }
    const caps = await post("capabilities");
    if (!adoptCapabilities(caps) || !$("dialog").open || !canJobAction(operation, job)) return;
    const known = Number.isInteger(caps.remaining) && caps.remaining >= 0;
    modal(again ? "重新取字幕" : "确认重试任务", `<p>${esc(jobTitle(job))} · ${esc(id)}</p>
      ${again ? "<p>适合字幕语言不对或内容残缺的节目。取到新字幕后会替换现在的整理稿和小结，旧稿上的划线和批注不会带过来。没有取到时，旧稿会恢复。整理期间，这期节目暂时不在书架上。</p>" : ""}
      ${showModel(caps.episodeTerms) ? `<p>由 ${esc(shownModel)} 翻译和写小结，费用由模型服务商向你收取。</p>` :
        again && job.summary ? "<p>现在没有选模型，取到新字幕后只有文字稿，旧的小结和译文会去掉。</p>" : ""}
      ${!again && job.mostCalls ? `<p>最多发 ${job.mostCalls} 次模型请求，到了就停。</p>` : ""}
      <p>${known ? `当前剩余额度 ${caps.remaining} 次。${again ? "重新取字幕" : "重试"}会消耗 1 次额度。` : "当前剩余额度无法确认，请稍后再试。"}</p>`,
      button("返回任务", canJobAction("status", job) ? "job" : "back-job", id) +
      button(again ? "重新取字幕" : "确认重试", operation, id, "primary", !known || caps.remaining === 0));
  });
}

async function recollectFromReader(id) {
  let job = null;
  await run(async () => { showJob(job = await requestJob("status", id)); });
  if (!job) return;
  if (canJobAction("recollect", job)) await prepareRetry(id, "recollect");
  else notify("这期节目现在不能重新取字幕。", true);
}

async function verifyProcessing(action, count = 1, batch = false) {
  const caps = await post("capabilities");
  if (!adoptCapabilities(caps)) return false;
  const valid = (action === "cancel" || (action === "pause" && !batch) || canProcessEpisodes) && (!batch || canBatch) &&
    (!["pause", "resume"].includes(action) || canPause) &&
    (!["retry", "recollect"].includes(action) || (Number.isSafeInteger(caps.remaining) && caps.remaining >= count));
  if (!valid) {
    if ($("dialog").open) $("dialog").close();
    notify("费用、权限或额度已变化，请刷新后重试。", true);
  }
  return valid;
}

async function changeJob(operation, id) {
  const current = activeJob;
  const scope = session;
  if (current?.id !== id || !canJobAction(operation, current)) return;
  await run(async () => {
    if (!await verifyProcessing(operation)) return;
    if (!$("dialog").open || !canJobAction(operation, current)) return;
    modal("任务状态", '<p role="status">正在更新任务。</p>');
    lock(true);
    let job = await requestJob(operation, id);
    if (capabilities?.taskExecution === true && !job.execution && ["pause", "resume"].includes(operation) &&
        canJobAction("status", current) && $("dialog").open) job = await requestJob("status", id);
    if ($("dialog").open) showJob(job);
  }, async () => {
    try {
      if ($("dialog").open && canJobAction("status", current)) {
        const job = await requestJob("status", id);
        if ($("dialog").open) showJob(job);
        return "已刷新任务状态。";
      }
    } catch (error) {
      if ([401, 403].includes(error.status)) disconnect("会话已失效或访问权限已撤销，请重新连接。", true);
    }
    if (scope === session && $("dialog").open) modal("任务状态", "<p>当前状态待核实。</p>", button("关闭", "close") +
      (canJobAction("status", current) ? button("刷新状态", "job", id) : ""));
    return "请重新查看任务核对操作结果。";
  });
}

function adoptCapabilities(caps) {
  if (caps.service === "cloud" && Object.hasOwn(caps, "deletionState") && caps.deletionState !== "active") {
    disconnect("Cloud 账号处于非活动状态，请重新连接。", true);
    return false;
  }
  if (capabilities && ["member", "workspace", "service", "role", "paired"].some(k => capabilities[k] !== caps[k])) {
    disconnect("当前身份或空间已改变，请重新连接。", true);
    return false;
  }
  const guest = caps.role === "guest";
  if (caps.paired || (!guest && caps.subscriptionSources !== true)) {
    disconnect("当前账号或服务不支持私人订阅管理，或订阅权限已变更。", true);
    return false;
  }
  if (guest && caps.reading !== true) {
    disconnect("当前服务不支持访客阅读。", true);
    return false;
  }
  canManage = !guest;
  if (capabilities?.reading === true && caps.reading !== true) {
    disconnect("阅读权限已改变，请重新连接。", true);
    return false;
  }
  const executionChanged = capabilities?.taskExecution !== caps.taskExecution;
  const pauseChanged = canPause !== (caps.jobPause === true);
  const hadReview = syncReview();
  const hadHandoff = relayReview();
  const hadRecent = canUseRecentContinuity();
  capabilities = caps;
  if (!hasMainMemberIdentity(caps)) {
    pairedDevices = noDevices;
    pairingTicket = null;
  }
  if (reading?.personal && !canSyncPersonal()) {
    reading.personal = null;
    renderPersonal(reading);
  }
  if (!canPublic() && (directory || square || composer || publicViews.has(view))) {
    clearPublic();
    render();
  }
  if (!relayReview()) relay = "";
  if (!canUseRecentContinuity()) {
    recentReading = { items: [], loading: false, error: "" };
    recentGeneration++;
    recentReviews = [];
  }
  if ((hadReview && !syncReview()) || (reviewDeadline && !relayReview())) clearPrivateReview();
  else if ((view === "today" && hadRecent && !canUseRecentContinuity()) ||
           (view === "review" && hadHandoff && !relayReview())) render();
  const worker = caps.episode === true && localTerms(caps.episodeTerms);
  const workerChanged = canProcessEpisodes !== worker;
  canProcessEpisodes = worker;
  if (!worker && workerChanged) {
    for (const id of selected) if (getItem(id)?.video) selected.delete(id);
    allowAudio = false;
    if (staged && staged.payload.selected.some(id => getItem(id)?.video)) {
      staged = null;
      if ($("dialog").open) $("dialog").close();
    }
  }
  canBatch = caps.jobBatch === true && caps.taskExecution === true;
  canSchedule = caps.subscriptionAutomation === true;
  canGather = caps.subscriptionMeetings === true;
  if (!canBatch) {
    jobSelection.clear();
  }
  if ($("dialog").open && pendingBatch && (!canBatch || (workerChanged && pendingBatch.action !== "cancel"))) $("dialog").close();
  if ((!canSchedule || workerChanged) && $("dialog").open && (pendingSchedule || $("schedule-form"))) $("dialog").close();
  canPause = caps.jobPause === true;
  canRetry = worker;
  if (activeJob && $("dialog").open && (executionChanged || pauseChanged || workerChanged)) {
    if (!busy && $("job-execution")) showJob(activeJob);
    else for (const control of $("dialog").querySelectorAll('button[data-action]')) {
      const action = jobActionForControl.get(control.dataset.action);
      if (action) control.hidden = !canJobAction(action, activeJob);
    }
  }
  return true;
}

function download(bytes, name, type = "application/zip") {
  const link = document.createElement("a");
  link.href = URL.createObjectURL(new Blob([bytes], { type }));
  link.download = name;
  link.click();
  setTimeout(() => URL.revokeObjectURL(link.href), 60000);
}

access = globalThis.createAccess({
  $, esc, button, option, date, modal, notify, post, run, download,
  fail: (status, message) => new APIError(status, message), offline: connectionFailure,
  capabilities: () => capabilities, adopt: adoptCapabilities, main: hasMainMemberIdentity,
  rerender: render, unsaved: () => hasUnsaved(), isToken: value => value === token,
  current: reader => reading === reader && Boolean(reader.data) && $("dialog").open,
  settled: reader => reader.editing === null && !draftEntries(reader).length && !reader.draft.pending &&
    !reader.draft.edits.size && !personalDrafts.has(reader.key) && exact.resting(reader),
  reading: () => reading, lost: () => disconnect("会话已失效，请重新连接。", true),
  hold: holdReader, reopen: reopenShared, reconnect: connect,
  // Only the token stays. Everything read or written on this page is cleared.
  suspend: state => {
    const held = token;
    disconnect();
    token = held;
    $("disconnect").hidden = false;
    access.suspend(state);
  }
});

exact = globalThis.createExactMarks({
  $, esc, button, notify, post, fail: (status, message) => new APIError(status, message),
  available: () => hasContinuity("exactMarks"), reading: () => reading,
  verified: async () => {
    const current = session, caps = await post("capabilities");
    return current === session && adoptCapabilities(caps);
  },
  lost: (entry, error) => {
    if (error.status === 401) disconnect("会话已失效，请重新连接。", true);
    else discardUnavailableReading(entry.kind, new Set([entry.id]));
  },
  // The paragraph as it is shown, and as the service counts its characters.
  paragraph: (reader, section, index) => {
    const whole = passages(reader.data[section]), outline = outlineOf(reader, section);
    return { whole: whole[index], source: readerView.written(reader.sections[section], index, outline),
      show: source => readerView.text(source, index, outline, reader.pictures) };
  },
  quote: readerView.quote,
  advance: (entry, from, to) => { if (reading?.key === entry.key && reading.personal?.version === from) reading.personal.version = to; },
  side: sideShown, hidden: outOfSight, keepPlace, language: showLanguage,
  restore: (reader, index, box) => { box.innerHTML = readerHTML(reader, index); },
  go: (reader, section, paragraph) => {
    reader.editing = null;
    reader.section = section;
    setReadingPosition(reader, paragraph);
    renderReader(reader);
    saveReading(reader);
  }
});

const digests = globalThis.createDigests({
  $, esc, button, modal, notify, post, run, readingButton, date,
  capabilities: () => capabilities, lost: () => disconnect("会话已失效，请重新连接。", true)
});

shelf = globalThis.createShelf({
  $, esc, button, option, post, notify, errorText, modal, close: () => $("dialog").close(), subscribed: () => inbox?.sources.map(source => source.name) ?? [],
  // A late reply must not redraw a page on which something is being typed.
  rerender: () => { if (inbox) isShelf() || ["brief", "browse", "lookback"].includes(view) ? render() : renderSide(); },
  fillColumn,
  // Subscriptions that are not checked on a schedule, and the daily schedule that starts them again.
  paused: () => canSchedule ? inbox.sources.filter(source => !source.id.startsWith("single-") && canAutomate(source) && !minutes(source)) : [],
  resume: (id, back) => changeInterval(getSource(id), 1440, back),
  sharing, lookback: () => lookback.available(), page: () => view === "lookback" ? lookback.tab() : "",
  capabilities: () => capabilities, marks: canSyncPersonal,
  lost: () => disconnect("会话已失效，请重新连接。", true),
  find: (kind, id) => shelfPage?.items.find(item => item.kind === kind && item.id === id), others: (kind, id) => lookback.find(kind, id),
  items: () => shelfPage?.items ?? [],
  idle: () => (view === "shelf" || view === "lookback") && !busy && !$("dialog").open && !document.activeElement?.closest?.("input, select, textarea"),
  reread: rereadShelf, place: () => [view, shelfPage?.query, shelfPage?.cursors, lookback.choice()],
  canWrite: () => canImport(capabilities), openDoc: id => openReader("doc", linkTo(id)), nameFor: contentName,
  readable: item => item.kind !== "doc" || !documentAccess.unavailable.has(item.id),
  waiting: () => inbox.items.filter(item => item.state === "new" && selectable(item)).length,
  canCheck: () => canManage && inbox.sources.length > 0,
  canCollect: () => canManage, canNote: () => editor.available(), canOpen: name => canOpenView(name),
  desk: () => isGuest() ? [] : [
    ["来源", canOpenView("browse") ? [{ name: "浏览来源", view: "browse", sign: "feed" }] : []],
    ["研究", research?.available() ? [{ name: "研究项目", view: "research", sign: "research" }] : []],
    ["工作台", [{ name: "订阅与待处理", view: "inbox", sign: "feed", count: inbox.items.filter(item => item.state === "new").length },
      { name: "任务中心", view: "jobs", sign: "tasks" },
      ...(editor.available() ? [{ name: "废纸篓", view: "trash", sign: "trash" }] : [])]]],
  // The page and what is chosen on it are one step back.
  show: choose => {
    const before = stepping;
    stepping = true;
    if (view !== "shelf") setView("shelf");
    stepping = before;
    choose();
    $("shelf-query").value = "";
    stepView();
    remember();
  },
  changed: () => { if (view === "shelf") { stepView(true); remember(); } },
  load: () => { if (isShelf()) loadShelf(); else if (view === "lookback") lookback.load(); }
});

lookback = globalThis.createLookBack({
  $, esc, button, option, post, notify, errorText, fillColumn,
  rerender: () => { if (inbox && view === "lookback") render(); },
  capabilities: () => capabilities, lost: () => disconnect("会话已失效，请重新连接。", true),
  day: time => shelf.when(time), row: item => shelf.row(item), opener: item => shelf.opener(item, item.title || "未命名"),
  week: () => shelf.weekTool(), reports: () => shelf.count("报告"), readable: item => item.kind !== "doc" || !documentAccess.unavailable.has(item.id),
  quote: readerView.quote,
  agenda: () => research?.renderToday() ?? "", canAsk: () => canOpenView("review"), ask: askLibrary,
  read: (kind, id, { opener, section, paragraph }) => openReader(kind, { dataset: { value: id } }, null, { opener, section, paragraph }),
  show: choose => {
    const before = stepping;
    stepping = true;
    if (view !== "lookback") setView("lookback");
    stepping = before;
    choose();
    stepView();
    remember();
  }
});

// Stands in for the control that opened a document, so that the focus finds it in the list later.
function linkTo(id) {
  const link = document.createElement("button");
  Object.assign(link.dataset, { action: "document", value: id });
  return link;
}

comfort = globalThis.createComfort({
  contents: () => {
    const first = !$("reader-side")?.hidden && $("reader-outline")?.querySelector("button");
    first?.focus();
    return Boolean(first);
  },
  $, esc, button, option, modal, connected: () => Boolean(inbox),
  busy: () => busy, leaving: () => Boolean(reading?.next || reading?.returning), mayLeave: leavesSecret,
  search: typed => {
    if (!canOpenView("shelf") || busy) return false;
    const go = () => {
      if (!isShelf()) $("navigation").querySelector('[data-value="shelf"]').click();
      if (!isShelf()) return;
      // The step of a closed article is taken back when the page stays the same.
      stepView();
      const { words, sent } = typed();
      if (words) $("shelf-query").value = words;
      $("shelf-query").focus();
      if (!words) $("shelf-query").select?.();
      else if (sent) $("shelf-form").dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }));
    };
    if ($("dialog").open) returnFromReader(go);
    else go();
    return true;
  }
});
answers = globalThis.createAnswers({
  $, esc, button, modal, notify, post, run, errorText, offline: connectionFailure, rerender: () => { if (inbox && view === "review") render(); },
  fail: (status, message) => new APIError(status, message),
  capabilities: () => capabilities, lost: () => disconnect("会话已失效，请重新连接。", true),
  listed: asksHere, gathered, review: () => content, picks: () => picks, sources: reviewSources, paragraphs, quote: readerView.quote, most: mostPicks, pick: addPicks,
  size: words => new TextEncoder().encode(JSON.stringify([reviewSources(), content, words])).length,
  reportKey: text => JSON.stringify([text, reviewSources()]), reading: () => reading, save: (title, text) => saveText(fileStem(title), text), added: addedToShelf,
  expiring: () => reviewDeadline > 0,
  // A last word that needs no answer, also when this session is just ending.
  tell: (operation, data) => {
    if (!token) return;
    fetch(`/v1/${operation}`, { method: "POST", headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify(data), credentials: "omit", cache: "no-store", redirect: "error", keepalive: true }).catch(() => {});
  },
  verify: () => { if (view === "review") verifyReview(); },
  preview: text => editorPreview(text),
  answered: messages => {
    messages.forEach(message => askedHere.add(message.id));
    refused = false;
    // Without a name of its own, the session is found again by its first question.
    if (!content.messages.length && content.title === newReview().title) content.title = [...messages[0].text.replace(/\s+/g, " ").trim()].slice(0, 60).join("") || content.title;
    content.messages.push(...messages);
    reviewStatus = "";
    if (!content.title.trim()) content.title = newReview().title;
    keepAnswer();
    if (view === "review") render();
    else notify("复盘的回答写好了，可以去「复盘」查看。");
  },
  failed: message => {
    reviewStatus = message;
    if (view === "review") render();
    else notify("复盘：" + message, true);
  },
  chooseModel: () => access.act("model-edit"),
  open: id => openReader("doc", linkTo(id)),
  cite: ({ kind, id, rev, section, paragraph, quote }, reader) => returnFromReader(() =>
    openReader(kind, linkTo(id), { kind, id, rev, section, index: paragraph, text: quote }, null, reader.id))
});

function editorPreview(body) {
  const sections = paragraphs(body), outline = { ...readerView.survey(sections), indented: passages(body) };
  return sections.map((_, index) => `<div class="reader-text">${readerView.html(sections, index, outline)}</div>`).join("");
}

const ownArticle = reader => reader?.kind === "doc" && Boolean(reader.data) && reader.data.owner === capabilities?.member && editor.available();
editor = globalThis.createEditor({
  $, esc, button, option, modal, notify, post, run, errorText, offline: connectionFailure, rerender: render,
  capabilities: () => capabilities, articleModel, canClip: () => canManage, canImport: () => canImport(capabilities),
  lost: () => disconnect("会话已失效，请重新连接。", true),
  clip: clipLinks, sources: () => shelf.sources(),
  importFile: () => {
    if ($("dialog").open) $("dialog").close();
    if (view !== "shelf") { setView("shelf"); loadShelf(); }
    render();
    $("import-panel").open = true;
    $("import-file").focus();
  },
  canSubscribe: () => canManage, subscribe: () => sourceForm(),
  preview: editorPreview,
  added: addedToShelf,
  removed: id => { discardUnavailableReading("doc", new Set([id])); addedToShelf(id); },
  restored: id => { documentAccess.unavailable.delete(id); shelf.loadFacets(); },
  reopen: id => openReader("doc", linkTo(id))
});

// investment.js is optional: without it the page works as before.
research = globalThis.createInvestment?.({
  $, esc, button, option, modal, notify, post, errorText, disconnect, paragraphs, download, fileStem,
  offline: connectionFailure, link: (url, label) => externalLink(url, label) || esc(label),
  capabilities: () => capabilities, sources: () => inbox?.sources.filter(source => !source.id.startsWith("single-")) ?? [],
  fillColumn, rerender: render, showing: () => view === "research",
  show: () => {
    if ($("dialog").open) $("dialog").close();
    stopReading();
    setView("research");
  }
}) ?? null;

$("connect").addEventListener("submit", event => {
  event.preventDefault();
  if (busy) return;
  token = $("token").value.trim();
  $("token").value = "";
  remember(""); // Another person may be signing in.
  connect();
});

// A reload keeps the session. The token stays in this tab only and goes when the session ends.
const sessionKey = "spark.session";
function remember(value = token) {
  try {
    if (value) sessionStorage.setItem(sessionKey, JSON.stringify({ token: value, ...place(), choices, seen: Date.now() }));
    else sessionStorage.removeItem(sessionKey);
  } catch { /* No storage: a reload asks for the token, as before. */ }
}
function remembered() {
  try {
    const saved = JSON.parse(sessionStorage.getItem(sessionKey));
    // A browser can bring a closed tab back with everything in it. After half a day that is no longer a reload.
    if (typeof saved?.token === "string" && saved.token && Date.now() - saved.seen < 12 * 3600 * 1000) return saved;
    sessionStorage.removeItem(sessionKey);
    return null;
  } catch { return null; }
}

function connect(last = null) {
  if (!token) return;
  $("disconnect").hidden = false;
  run(async () => {
    const caps = await post("capabilities");
    access.reset();
    if (caps.service === "cloud" && ["pending", "frozen"].includes(caps.deletionState)) {
      showIssued("");
      access.suspend(caps);
      return;
    }
    if (!adoptCapabilities(caps)) return;
    await load();
    if (!inbox) return;
    showIssued("");
    const home = isGuest() ? "shelf" : "today";
    const { view: wanted } = last ?? {};
    choices = Array.isArray(last?.choices) ? last.choices : [];
    const start = (["shelf", "profile", "trash", "lookback", "browse"].includes(wanted) || workbenchViews.has(wanted)) && canOpenView(wanted) ? wanted : home;
    stepping = true;
    if (canOpenView(start)) setView(start);
    if (start === "shelf" && wanted === "shelf") shelf.choose(choiceOf(last));
    if (start === "lookback") lookback.choose(choiceOf(last));
    stepping = false;
    stepView(true); // Also over a step that a reload left open.
    remember();
    const kept = editor.adopt();
    if (kept) notify("找回了断开前没有保存的随手记或文章修改，可在「收录」或文章的「更多」里继续。");
    if (isShelf()) loadShelf();
    else {
      shelf.loadFacets();
      // The page behind an entry loads the way a click on it does, once this connection is settled.
      if (view !== "inbox") setTimeout(() => enter(view));
    }
  }, () => { token = ""; access.reset(); canManage = canPause = canRetry = canBatch = canSchedule = canProcessEpisodes = false; });
}

// The token of a new member is shown once. It stays on screen until the person has entered with it.
let issued = "";
function showIssued(value, guest = false) {
  issued = value;
  $("issued").hidden = !value;
  $("credentials").hidden = Boolean(value);
  $("issued-token").textContent = value;
  $("issued-guest").hidden = !guest;
  if (value) $("issued-title").focus();
}

let joining = null;
function newCredential() {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

// Joining and recovering both exchange a one-time code for a token that this page chose.
// A recovery ends the old token, so the person saves the new one before anything is sent.
function showChosen() {
  const chosen = joining?.recovery ? joining.token : "";
  $("recover-next").hidden = !chosen;
  $("recover-chosen").textContent = chosen;
  $("recover-submit").textContent = chosen ? "我已保存，恢复账号" : "下一步";
}

async function redeem({ operation, bearer, code, fields, payload = {}, refused, retry }) {
  if (busy || !bearer || !code) return;
  const active = session;
  busy = true;
  lock(true);
  notify();
  // Trying the same code again reuses the token, in case the first try did get through.
  const again = joining?.code === code;
  if (!again) joining = { code, token: newCredential() };
  const chosen = joining.token;
  try {
    token = bearer;
    const receipt = await post(operation, { ...payload, next: chosen }).catch(async error => {
      if (active !== session || !(connectionFailure(error) || (again && [403, 409].includes(error.status)))) throw error;
      // A reply was lost. If the service had already let this person in, the chosen token works.
      token = chosen;
      // Without an answer to this question either, the outcome stays unknown and the token is kept.
      const known = await post("capabilities").catch(failure => { throw connectionFailure(failure) ? failure : error; });
      if (typeof known?.member !== "string") throw error;
      return { token: chosen };
    });
    // An older service ignores the chosen token and names its own.
    if (typeof receipt.token !== "string" || !receipt.token) throw new APIError(502, "加入回执格式不匹配");
    for (const id of fields) $(id).value = "";
    joining = null;
    showChosen();
    token = receipt.token;
    showIssued(receipt.token);
    // The code does not tell the role. The new token works even if this question fails.
    const caps = await post("capabilities").catch(() => null);
    if (active === session && caps?.role === "guest") showIssued(receipt.token, true);
  } catch (error) {
    if (active !== session) return;
    joining.unsure = connectionFailure(error);
    notify(error.status === 403 ? refused : connectionFailure(error) ?
      `没有收到服务的答复。请不要关闭或刷新本页，连接恢复后${retry}。` : errorText(error), true);
  } finally {
    if (active === session) {
      token = "";
      busy = false;
      lock(false);
    }
  }
}

$("join").addEventListener("submit", event => {
  event.preventDefault();
  const code = $("invitation").value.trim();
  redeem({ operation: "join", bearer: code, code, fields: ["invitation"], retry: "用同一个邀请码再点一次「加入」",
    refused: "邀请码无效、已使用或已过期，请让所有者重新邀请。如果这是恢复码，请在下方「收到了恢复码」填写。" });
});
$("recover").addEventListener("submit", event => {
  event.preventDefault();
  const code = $("recover-code").value.trim();
  if (busy || !code || !$("recover-token").value.trim()) return;
  if (!joining?.recovery || joining.code !== code) {
    joining = { code, token: newCredential(), recovery: true };
    showChosen();
    return notify("请先保存新令牌。");
  }
  redeem({ operation: "recover_join", bearer: $("recover-token").value.trim(), code, payload: { invitation: code },
    fields: ["recover-token", "recover-code"], retry: "用同样的内容再点一次「恢复账号」，也可以直接用刚才保存的新令牌连接",
    refused: "恢复码无效、已过期，或者与原来的访问令牌不匹配。请核对令牌，或让所有者重新签发恢复码。" });
});
$("recover-copy").addEventListener("click", () => {
  const failed = () => notify("无法自动复制，请手动选择令牌。", true);
  const clipboard = globalThis.navigator?.clipboard;
  if (!clipboard?.writeText) return failed();
  clipboard.writeText($("recover-chosen").textContent).then(() => notify("已复制新令牌。"), failed);
});
$("issued-copy").addEventListener("click", () => {
  const clipboard = globalThis.navigator?.clipboard;
  if (!clipboard?.writeText) return notify("当前环境不支持自动复制，请手动选择令牌。", true);
  clipboard.writeText(issued).then(() => notify("已复制访问令牌。"), () => notify("无法自动复制，请手动选择令牌。", true));
});
$("issued-enter").addEventListener("click", () => {
  if (busy) return;
  token = issued;
  connect();
});

const hasUnsaved = () => composer !== null || answers.asking() || answers.written() || lookback.written() || editor.unsaved() || research?.dirty() || reviewDirty() || personalDrafts.size > 0 || readingDrafts.size > 0 || exact.unsaved();
function leaveSession() {
  if (hasUnsaved() && !window.confirm("有未保存的划线、批注、个人状态、复盘草稿或未发布的内容，断开后会清空。仍要断开？")) return;
  disconnect();
}
$("disconnect").addEventListener("click", leaveSession);
window.addEventListener("beforeunload", event => {
  if (!issued && !joining?.unsure && !editor.holding() && (!token || !hasUnsaved())) return;
  event.preventDefault();
  event.returnValue = true;
});

function discardUnavailableReading(kind, ids) {
  if (kind === "doc") answers.gone(ids);
  invalidatePicks(p => p.kind === kind && ids.has(p.id), readerUnavailable);
  if (kind === "doc") {
    const generation = ++documentAccess.generation;
    for (const id of ids) documentAccess.unavailable.set(id, generation);
  }
  for (const id of ids) {
    readingDrafts.delete(readingKey(kind, id));
    personalDrafts.delete(readingKey(kind, id));
    exact.forget(readingKey(kind, id));
  }
  if (reading?.kind === kind && ids.has(reading.id)) {
    const { id, key, opener } = reading;
    stopReading();
    // Detach the old reader so pending loads and saves cannot restore it.
    reading = { kind, id, key, opener, unavailable: true };
    readerMessage(readerUnavailable);
  } else if (reading) drawRelated(reading);
  if (shelfPage) shelfPage.items = shelfPage.items.filter(item => item.kind !== kind || !ids.has(item.id));
  recentReading = { ...recentReading, loading: false,
    items: recentReading.items.filter(item => item.target.kind !== kind || !ids.has(item.target.id)) };
  render();
  if (busy) lock(true);
}

async function verifyDocumentAccess() {
  const scope = documentAccess;
  const ids = new Set(shelfPage?.items.filter(item => item.kind === "doc").map(item => item.id));
  for (const item of recentReading.items) if (item.target.kind === "doc") ids.add(item.target.id);
  if (reading?.kind === "doc" && !reading.unavailable) ids.add(reading.id);
  for (const item of reading?.related?.items ?? []) if (item.kind === "doc") ids.add(item.id);
  const found = answers.found();
  for (const id of found) ids.add(id);
  if (view === "lookback") for (const id of lookback.documents()) ids.add(id);
  if (!ids.size) return;

  let versions;
  try {
    // The service answers for 500 at once.
    const all = [...ids], parts = [];
    for (let n = 0; n < all.length; n += 500) parts.push(post("versions", { ids: all.slice(n, n + 500) }));
    const replies = await Promise.all(parts);
    versions = replies.length === 1 ? replies[0] : Object.assign({}, ...replies);
  } catch (error) {
    if (scope === documentAccess && [401, 403].includes(error.status)) throw error;
    return;
  }
  if (scope !== documentAccess || typeof versions !== "object" || Array.isArray(versions) ||
      !Object.entries(versions).every(([id, rev]) => ids.has(id) && hasVersion(rev))) return;
  const missing = new Set([...ids].filter(id => !Object.hasOwn(versions, id)));
  if (found.some(id => missing.has(id))) answers.hide();
  if (missing.size) discardUnavailableReading("doc", missing);
  const changed = p => p.kind === "doc" && Object.hasOwn(versions,p.id) && versions[p.id] > p.rev;
  for (const id of new Set(picks.filter(changed).map(p => p.id))) {
    try {
      followText(await post("reader", { kind: "doc", id }));
    } catch (error) {
      if (error.status === 401) throw error;
      if (connectionFailure(error)) return;
    }
    if (scope !== documentAccess) return;
  }
  if (picks.some(changed)) {
    invalidatePicks(changed, "来源已更新，请重新选材。", true);
    render();
  }
  if (reading?.citation && changed(reading.citation)) {
    stopReading();
    $("dialog").close();
    $("dialog").replaceChildren();
  }
}

let checkingAccess = null;
async function verifyAccess() {
  if (!token || !inbox || checkingAccess === session || busy) return;
  const active = session;
  checkingAccess = active;
  if (view === "review") recentGeneration++;
  try {
    const caps = await post("capabilities");
    if (active !== session) return;
    for (const target of [$("feedback"), $("dialog").querySelector("[data-dialog-feedback]")]) {
      if (target?.textContent === offlineNotice) {
        target.textContent = "";
        target.hidden = true;
      }
    }
    if (busy) return;
    const prior = capabilities;
    const batch = canBatch;
    const schedule = canSchedule;
    const worker = canProcessEpisodes;
    if (!adoptCapabilities(caps)) return;
    if (JSON.stringify(prior?.continuity) !== JSON.stringify(caps.continuity) || prior?.version !== caps.version ||
        prior?.publicSources !== caps.publicSources || prior?.publicManage !== caps.publicManage ||
        canImport(prior) !== canImport(caps) || prior?.reading !== caps.reading || prior?.taskExecution !== caps.taskExecution || prior?.jobPause !== caps.jobPause ||
        batch !== canBatch || schedule !== canSchedule || worker !== canProcessEpisodes ||
        (view === "profile" && ["quota","remaining","jobPause"].some(k => prior?.[k] !== caps[k]))) render();
    await verifyDocumentAccess();
    if (active === session) await research?.poll(view === "research");
    if (active === session && view === "review") {
      const generation = recentGeneration;
      if (picks.length) await verifyReview(false, true);
      if (active === session && view === "review" && generation === recentGeneration) listReviews();
    }
  } catch (error) {
    if (active !== session) return;
    if (!connectionFailure(error)) disconnect(isGuest() ? "访问已到期或被收回，页面内容已清空。" : "无法核实订阅权限，请重新连接。", true);
    else if (!busy) notify(offlineNotice, true);
  } finally {
    if (checkingAccess === active) checkingAccess = null;
  }
}
setInterval(verifyAccess, 5000);
setInterval(() => { if (token && inbox) remember(); }, 60000);

// Marks and states of another device appear while the article stays open.
async function refreshMarks() {
  const reader = reading, state = reader?.personal;
  if (document.hidden || busy || !state?.draft || state.busy || reader.returning || !hasContinuity("exactMarks") ||
      !personalScope(reader, state) || !exact.resting(reader)) return;
  try {
    const reply = await post("personal_get", { target: { kind: reader.kind, id: reader.id } });
    if (!personalScope(reader, state) || state.busy || !exact.resting(reader) || reply?.version === exact.version(reader)) return;
    // The form keeps what stands in it. Saving it compares both sides.
    if (reader.panel === "personal" || personalDrafts.has(reader.key)) exact.adopt(reader, reply);
    else await loadPersonal(reader);
  } catch { /* The next check of the access reports a lost connection or right. */ }
}
setInterval(refreshMarks, 30000);
document.addEventListener("visibilitychange", () => {
  if (document.hidden || !reviewAlive()) return;
  verifyAccess();
  refreshMarks();
});
window.addEventListener("pagehide", () => {
  const saved = remembered();
  disconnect("", false, true);
  if (saved) try { sessionStorage.setItem(sessionKey, JSON.stringify({ ...saved, seen: Date.now() })); } catch { /* See remember. */ }
});
// Also when the browser brings the whole page back from its memory.
window.addEventListener("pageshow", () => {
  const saved = !token && remembered();
  if (!saved) return;
  token = saved.token;
  connect(saved);
});
const themeKey = "spark.theme";
function showTheme(value) {
  if (![...$("theme").options].some(entry => entry.getAttribute("value") === value)) return;
  $("theme").value = value;
  document.documentElement.dataset.theme = value;
}
try { showTheme(localStorage.getItem(themeKey)); } catch { /* No storage: the theme lasts as long as the page. */ }
$("theme").addEventListener("change", event => {
  showTheme(event.target.value);
  try { localStorage.setItem(themeKey, event.target.value); } catch { /* See above. */ }
});
for (const [id, labels] of [["state", { attention: "需处理", ...states }], ["job-state", taskStates]]) {
  $(id).innerHTML = option("", "全部状态") + Object.entries(labels).map(([value, name]) => option(value, name)).join("");
  $(id).value = "";
}
for (const id of ["kind", "group", "source", "state"]) $(id).addEventListener("change", render);
$("job-state").addEventListener("change", () => {
  clearJobSelection();
  render();
});
$("search").addEventListener("input", render);
$("main-list").addEventListener("submit", event => {
  if (event.target.id !== "job-lookup") return;
  event.preventDefault();
  const id = $("job-lookup-id").value.trim();
  if (view !== "jobs" || !id || [...id].length > 128) return;
  run(async () => {
    let job;
    try {
      job = await requestJob("status", id);
    } catch (error) {
      if ([403, 404].includes(error.status)) throw new APIError(404, "任务不存在或不可访问");
      throw error;
    }
    if (view !== "jobs") return;
    jobOpener = { id: null, region: "main-list" };
    showJob(job);
  });
});

const readPdf = globalThis.createPdfText();

function canImport(caps) {
  return hasMainMemberIdentity(caps) && caps.documentImport === true && caps.reading === true;
}
// The same content of the same member always gets the same name.
async function contentName(kind, ...content) {
  const input = JSON.stringify([capabilities.service, capabilities.workspace, capabilities.member, ...content]);
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(input));
  return `${kind}-` + Array.from(new Uint8Array(digest), n => n.toString(16).padStart(2, "0")).join("");
}
function clearImport() {
  $("import-file").value = "";
  $("import-panel").open = false;
  $("import-panel").hidden = true;
}
$("import-form").addEventListener("submit", event => {
  event.preventDefault();
  const file = $("import-file").files?.[0];
  if (!file || busy || view !== "shelf" || !canImport(capabilities)) return;
  const isPdf = /\.pdf$/iu.test(file.name);
  let title = file.name.replace(/\.(md|markdown|txt|pdf)$/iu, "").trim();
  if (!/\.(md|markdown|txt|pdf)$/iu.test(file.name) || !title || file.name.startsWith(".") ||
      /[\p{Cc}\p{Cf}]/u.test(file.name) || file.size > (isPdf ? 100 : 2) * 1024 * 1024) {
    notify("请选择不超过 2 MB 的 Markdown 或 TXT 文稿，或不超过 100 MB 的 PDF。", true);
    return;
  }
  const scope = session;
  run(async () => {
    const bytes = await file.arrayBuffer();
    if (scope !== session || view !== "shelf" || $("import-file").files?.[0] !== file) return;
    let body, cut = "";
    if (isPdf) {
      const left = () => scope !== session || view !== "shelf" || $("import-file").files?.[0] !== file;
      let text;
      notify("正在读取 PDF…");
      try { text = await readPdf(new Uint8Array(bytes), (page, pages) => { if (!left()) notify(`正在读取 PDF，第 ${page} / ${pages} 页…`); }, left); }
      catch (error) { if (!left()) notify(error.reason ?? "无法读取这份 PDF。", true); return; }
      if (!text || left()) return;
      body = text.body;
      title = [...(text.title || title)].slice(0, 200).join("");
      cut = [text.read < text.pages ? `文件太长，只导入了前 ${text.read} 页。` : "", text.empty ? `有 ${text.empty} 页没有文字，已略过。` : ""].join("");
    } else {
      try { body = new TextDecoder("utf-8", { fatal: true }).decode(bytes); }
      catch { notify("无法读取，请选择 UTF-8 编码的文稿。", true); return; }
    }
    if (!body.trim() || body.includes("\0")) {
      notify("文件为空或包含二进制内容。", true);
      return;
    }
    const caps = await post("capabilities");
    if (scope !== session || !adoptCapabilities(caps)) return;
    if (!canImport(caps)) { notify("当前服务不支持导入文稿。", true); return; }
    // The same private import must survive a lost reply, reload or reconnect.
    // Keep no filenames, content or credentials in browser storage.
    const id = await contentName("import", title, body);
    if (scope !== session) return;
    const result = await post("put", { id, request:id, base:0, title, body, ...(isPdf && caps.library?.labels === true ? { category: "论文" } : {}) });
    if (scope !== session) return;
    if (result.id !== id || result.rev !== 1) throw new Error("invalid receipt");
    // Replays can return an old receipt after a later edit or archive.
    const versions = await post("versions", {ids:[id]});
    if (scope !== session) return;
    if (versions[id] !== result.rev) {
      notify("这份文稿已导入，之后有变更或已归档。请检查书架和归档，未覆盖已有内容。", true);
      return;
    }
    clearImport();
    $("shelf-query").value = "";
    shelf.clear();
    await loadShelf();
    if (scope === session) notify(isPdf ? `文字已保存到私人书架，归在「论文」，可以改分类。${cut}` : "文稿已保存到私人书架。");
  });
});

$("shelf-form").addEventListener("submit", event => {
  event.preventDefault();
  if (!inbox || busy || !canOpenView("shelf")) return;
  const query = $("shelf-query").value;
  if (!isShelf()) {
    if (!query.trim() || !leavesSecret()) return;
    setView("shelf");
  } else if (view === "today" && shelf.available() && query.trim()) setView("shelf");
  $("shelf-query").value = query;
  loadShelf();
});
// The cross in the field ends the search.
$("shelf-query").addEventListener("search", () => { if (inbox && !busy && isShelf() && !$("shelf-query").value && shelfPage?.query) loadShelf(); });

$("main-list").addEventListener("toggle", event => {
  const saved = event.target.dataset.history;
  if (saved) {
    if (event.target.open) expandedHistory.add(saved);
    else expandedHistory.delete(saved);
  }
  const section = event.target.dataset.section;
  // Drawing an open group fires this event too. Only a change by hand counts.
  if (section && event.target.dataset.shown !== String(event.target.open)) {
    event.target.dataset.shown = String(event.target.open);
    sectionChoices.set(section, event.target.open);
  }
  const id = event.target.dataset.source;
  if (id) {
    if (event.target.open) collapsed.delete(id);
    else collapsed.add(id);
  }
}, true);

$("dialog").addEventListener("cancel", event => {
  if (busy || reading) event.preventDefault();
  if (research?.dirty()) {
    event.preventDefault();
    research.act("inv-cancel", "");
  }
  if (reading && !busy) escapeReader();
});
// Escape closes the open panel first.
function escapeReader() {
  if (reading.data && reading.panel) {
    const { panel } = reading;
    reading.panel = null;
    showPanels(reading);
    const toggle = $(`reader-${panel}-toggle`);
    (toggle?.closest("#reader-more") ? $("reader-more-toggle") : toggle)?.focus();
  } else returnFromReader();
}
$("dialog").addEventListener("close", () => {
  if (turning || $("dialog").open) return;
  const reader = reading;
  setBehind(false);
  $("dialog").classList.remove("as-page");
  document.body.classList.remove("focused");
  // Going back arrives later and would undo what opens right now, so that takes over this step.
  const onward = inbox ? reader?.next : null;
  if (steps?.state?.open && !onward) dropStep();
  stopReading();
  if (reader) exact.closed(reader);
  // Where the person left off and what is recommended may have changed.
  if (reader?.data && inbox && isShelf() && !shelfPage?.query) shelf.loadHome();
  if (reader?.data && inbox && view === "lookback") lookback.load();
  research?.closed();
  activeJob = null;
  pendingBatch = pendingSchedule = null;
  $("dialog").replaceChildren();
  if (staged?.phase === "preview") staged = null;
  if (detailOpener !== null) {
    const opener = [...$("main-list").querySelectorAll('[data-action="detail"]')].find(el => el.dataset.value === detailOpener);
    detailOpener = null;
    opener?.focus();
  }
  if (jobOpener !== null) {
    const { id, region } = jobOpener;
    const opener = [...$(region).querySelectorAll('[data-action="job"]')].find(el => el.dataset.value === id);
    jobOpener = null;
    (opener ?? (view === "jobs" ? $(id === null ? "job-lookup-id" : "job-state") : currentTab()))?.focus();
  }
  if (reader?.opener) {
    const { opener } = reader;
    const replacement = [...$("workspace").querySelectorAll("button[data-action]")].find(el =>
      el.dataset.action === opener.dataset.action && el.dataset.value === opener.dataset.value);
    const target = opener.isConnected ? opener : replacement;
    (target ?? (isShelf() ? $("shelf-query") : currentTab()))?.focus();
  }
  // The page says that an unpublished draft waits.
  if (composer && publicViews.has(view) && !busy) render();
  if (typeof onward === "function") onward();
  else if (onward) {
    const { action, value } = onward;
    [...$("sidebar").querySelectorAll("button")].find(el => el.dataset.action === action && el.dataset.value === value)?.click();
    stepView();
  }
});

// Not a modal dialog, so the browser reports no Escape for it.
document.addEventListener("keydown", event => {
  if (event.key !== "Escape" || event.isComposing || event.keyCode === 229 || event.defaultPrevented || !$("dialog").open || !$("dialog").classList.contains("as-page")) return;
  event.preventDefault();
  if (busy || !reading) return;
  if (document.body.classList.contains("focused")) setFocus(false);
  else escapeReader();
});

function setFocus(on) {
  if (!reading?.data) {
    if (!on) document.body.classList.remove("focused");
    return;
  }
  const panel = on && $("reader-more").contains(document.activeElement);
  changeSide(reading, () => {
    document.body.classList.toggle("focused", on);
    if (on) reading.panel = null;
  });
  if (panel) $("reader-more-toggle").focus({ preventScroll: true });
  $("reader-focus").setAttribute("aria-pressed", String(on));
}

window.addEventListener("popstate", event => {
  if (backing) {
    const left = backing;
    backing = null;
    if (!inbox) return;
    // Something new may have opened since, or another page. Elsewhere, an earlier Back is still to be followed.
    if ($("dialog").open) keepStep();
    else if (samePlace(event.state, left)) stepView();
    else stepTo(event.state);
    return;
  }
  if (!inbox) return;
  if ($("dialog").open) {
    // Closing takes the step away again. Until then, as with unsaved work, everything stays in place.
    keepStep();
    if (reading && $("dialog").classList.contains("as-page")) returnFromReader();
    else if ($("dialog").dispatchEvent(new Event("cancel", { cancelable: true }))) $("dialog").close();
    return;
  }
  stepTo(event.state);
});
// While something runs, a page could not load. The step is taken when that has ended.
function stepTo(next) {
  if (busy) { laterStep = next; return; }
  if (!next?.view || samePlace(next, place()) || $("dialog").open) return;
  if (!leavesSecret()) {
    steps.pushState(place(), "");
    return;
  }
  stepping = true;
  try {
    if (view !== next.view) setView(next.view);
    if (view === next.view) {
      if (view === "shelf") {
        shelf.choose(choiceOf(next));
        $("shelf-query").value = "";
      }
      if (view === "lookback") lookback.choose(choiceOf(next));
      remember();
      if (!enter(view)) render();
    }
  } finally { stepping = false; }
}

$("dialog").addEventListener("submit", event => {
  if (event.target.id === "reader-share-form") {
    event.preventDefault();
    access.share(reading);
    return;
  }
  if (event.target.id === "reader-personal-form") {
    event.preventDefault();
    savePersonal(reading);
    return;
  }
  if (event.target.id !== "reader-note-form") return;
  event.preventDefault();
  if (!reading?.data || reading.returning || reading.editing == null) return;
  const note = $("reader-note").value.trim();
  if ([...note].length > 2000) return notify("批注最多 2000 字。", true);
  changeMark(reading, reading.editing, note, false, true);
});

$("dialog").addEventListener("input", event => {
  if (event.target.dataset.layout) {
    if (reading?.data) changeLayout(reading, event.target.dataset.layout, event.target.value);
    return;
  }
  if (event.target.closest("#reader-personal-form") && reading?.personal?.draft && !reading.personal.busy) {
    updatePersonalDraft(reading, reading.personal);
    return;
  }
  if (event.target.id !== "reader-note" || !reading?.data || reading.returning || reading.editing == null) return;
  const { section, editing: paragraph, draft, data: { rev, version } } = reading;
  draft.edits.set(markKey(section, paragraph), { section, paragraph, rev, version, note: event.target.value });
  retainDraft(reading);
});

document.addEventListener("change", event => {
  if (event.target.dataset.material !== undefined) return changeMaterial(event.target.dataset.material, event.target.checked);
  if (busy || !inbox) return;
  const jobId = event.target.dataset.jobSelect;
  if (canBatch && jobId !== undefined) {
    const job = visibleJobs().find(entry => entry.id === jobId);
    if (event.target.checked && Number.isInteger(job?.revision) && jobSelection.size < batchLimit) {
      jobSelection.set(jobId, job.revision);
    } else {
      jobSelection.delete(jobId);
    }
    render();
    [...$("main-list").querySelectorAll("[data-job-select]")].find(el => el.dataset.jobSelect === jobId)?.focus();
  }
  const filter = event.target.dataset.shelfFilter;
  if (filter && isShelf()) {
    shelf.pick(filter, event.target.value);
    $("main-list").querySelector(`[data-shelf-filter="${filter}"]`)?.focus();
    return;
  }
  const { interval: timed, intervalGroup } = event.target.dataset;
  if (timed !== undefined || intervalGroup !== undefined) {
    const chosen = event.target.value;
    render(); // The list shows what is saved. A new choice appears once the service has it.
    if (chosen === "") return;
    const back = () => [...$("main-list").querySelectorAll("[data-interval], [data-interval-group]")]
      .find(el => timed !== undefined ? el.dataset.interval === timed : el.dataset.intervalGroup === intervalGroup)?.focus();
    back(); // A dialog that opens now returns here.
    if (timed !== undefined) changeInterval(getSource(timed), Number(chosen), back);
    else askIntervals(shownInGroup(intervalGroup), Number(chosen), back);
    return;
  }
  const id = event.target.dataset.select;
  if (id !== undefined) {
    changeSelection(id, event.target.checked);
    render();
    [...$("main-list").querySelectorAll("[data-select]")].find(el => el.dataset.select === id)?.focus();
  }
  const agreed = { "organize-articles": "organize", "allow-audio": "allowAudio" }[event.target.id];
  if (agreed && staged) {
    // What is agreed for one entry holds for that entry only.
    const { only, payload } = staged;
    const choice = { allowAudio: payload.allowAudio, organize: Boolean(payload.organize), [agreed]: event.target.checked };
    if (!only) ({ allowAudio, organize } = choice);
    preview(only, choice);
  }
});

document.addEventListener("click", event => {
  const control = event.target.closest("button[data-action]");
  if (!control || control.disabled || control.hidden || busy || !inbox) return;
  const { action, value } = control.dataset;
  if (reading && $("dialog").open && $("sidebar").contains(control)) {
    // The article is left the usual way, with everything saved, and the entry opens afterwards.
    returnFromReader({ action, value });
    return;
  }
  const item = getItem(value);
  const source = getSource(value);
  if (publicAction(action, value) || access.act(action, value) || exact.act(action, value) || research?.act(action, value) || shelf.act(action, value) || digests.act(action, value) || lookback.act(action, value, control) || answers.act(action, value) || comfort.act(action) || editor.act(action, value)) return;
  switch (action) {
    case "profile-disconnect": leaveSession(); return;
    case "profile-tab":
      profileTab = value; render();
      $("main-list").querySelector(`[data-action="profile-tab"][data-value="${value}"]`)?.focus();
      return;
    case "profile-refresh":
      refreshProfile(true); return;
    case "device-pair":
      issuePairing(); return;
    case "devices-refresh":
      run(async () => { await loadDevices(); if (view === "profile") render(); }); return;
    case "pair-allow":
    case "pair-deny":
      if (value) answerPairing(value, action === "pair-allow"); return;
    case "device-unpair":
      if (value) revokeDevice(value); return;
    case "clear-pairing":
      pairingTicket = null; if (view === "profile") render(); return;
    case "copy-pairing":
      if (pairingTicket?.pairing) {
        const clipboard = globalThis.navigator?.clipboard;
        if (clipboard?.writeText) {
          const link = pairingTicket.link;
          clipboard.writeText(link || pairingTicket.pairing)
            .then(() => notify(link ? "已复制配对信息，请在手机的 Spark 里粘贴。" : "已复制一次性配对码。"))
            .catch(() => notify(link ? "无法自动复制，请用手机扫码。" : "无法自动复制，请手动选择配对码。", true));
        } else {
          notify(pairingTicket.link ? "当前环境不支持自动复制，请用手机扫码。" : "当前环境不支持自动复制，请手动选择配对码。");
        }
      }
      return;
    case "view":
      if (readingViews.has(value) && capabilities?.reading !== true) return;
      setView(value);
      if (view !== value) return;
      remember();
      if (isShelf()) {
        shelf.clear();
        $("shelf-query").value = "";
        stepView();
        remember();
      }
      if (view === "lookback") { lookback.clear(); stepView(); remember(); }
      if (enter(value)) return;
      break;
    case "shelf-retry":
      if (isShelf() && shelfPage) loadShelf(shelfPage.cursors, shelfPage.query, shelfPage.today);
      return;
    case "shelf-prev":
      if (isShelf() && shelfPage?.cursors.length > 1) loadShelf(shelfPage.cursors.slice(0, -1), shelfPage.query, shelfPage.today);
      return;
    case "shelf-next":
      if (isShelf() && shelfPage?.next) loadShelf([...shelfPage.cursors, shelfPage.next], shelfPage.query, shelfPage.today);
      return;
    case "reload-jobs": run(loadJobs); return;
    case "article-ask": askArticle(value); return;
    case "article-organize": organizeArticle(value); return;
    case "article-cancel":
      run(async () => {
        await post("article_cancel", { id: value });
        await loadArticles();
        notify("已取消整理，原文没有改动。");
      });
      return;
    case "clip": editor.capture(value); return;
    case "nav": case "column": {
      toggleColumn(action === "nav" ? "nav" : "side");
      if (isShelf()) renderShelf();
      else if (inbox && hasSideColumn()) render();
      return;
    }
    case "reader-edit":
      if (ownArticle(reading)) returnFromReader(() => editor.edit(value));
      return;
    case "reader-label":
      if (ownArticle(reading)) { const { labels } = reading.data; returnFromReader(() => editor.labelForm(value, labels)); }
      return;
    case "reader-archive":
      if (ownArticle(reading)) { const { data } = reading; returnFromReader(() => editor.askArchive({ id: value, ...data })); }
      return;
    case "reader-download": downloadText(reading, value === "notes"); return;
    case "reader-pick-all":
      if (reading?.data && !reading.returning) pickArticle(reading);
      return;
    case "reader-to-report":
      returnFromReader(() => openReader("doc", linkTo(value)));
      return;
    case "reload": run(async () => { await load(); if (view === "overview") await loadJobs(); }); return;
    case "attention":
      setView("inbox"); resetFilters(); $("state").value = "attention"; break;
    case "failed-jobs":
      setView("jobs"); clearJobSelection(); $("job-state").value = "failed"; run(loadJobs); return;
    case "select-jobs": {
      if (!canBatch) return;
      const eligible = visibleJobs().filter(job => Number.isInteger(job.revision) &&
        Object.keys(batchActions).some(action => canChangeJob(action, job)));
      if (eligible.every(job => jobSelection.has(job.id))) {
        for (const job of eligible) jobSelection.delete(job.id);
      } else if (eligible.length <= batchLimit) {
        for (const job of eligible) jobSelection.set(job.id, job.revision);
      }
      break;
    }
    case "clear-jobs": clearJobSelection(); break;
    case "prepare-batch": prepareBatch(value); return;
    case "confirm-batch": changeBatch(pendingBatch); return;
    case "schedule": pendingSchedule = null; scheduleForm(source); return;
    case "confirm-schedule": if (pendingSchedule) {
      const { payloads, back } = pendingSchedule;
      saveSchedule(...payloads)?.then(back);
    } return;
    case "check": check(checkTargets().map(entry => entry.id)); return;
    case "check-group": check(shownInGroup(value).map(entry => entry.id)); return;
    case "source-more": if (source) sourceMenu(source); return;
    case "collect": if (selectable(item)) preview(value); return;
    case "check-one": if (source) check([source.id]); return;
    case "check-all": if (source) { $("dialog").close(); check([source.id], true); } return;
    case "retry-check": check(inbox.sources.filter(entry => entry.error).map(entry => entry.id)); return;
    case "history": resetFilters(); $("state").value = "backlog"; break;
    case "failed-items":
      setView("inbox"); $("state").value = "failed";
      for (const failure of results.failed) if (getItem(failure.id)?.state === "failed") changeSelection(failure.id, true);
      break;
    case "reset-filters": resetFilters(); break;
    case "source-items":
      $("dialog").close();
      setView("inbox");
      render();
      $("source").value = value;
      break;
    case "detail":
      if (!item) return;
      focused = value;
      if (matchMedia("(max-width: 840px)").matches) {
        detailOpener = value;
        modal(item.title, detail(item).replace(/^<h2>[^]*?<\/h2>/, ""));
      }
      break;
    case "select-visible": {
      const visible = visibleItems().filter(entry => selectable(entry) && !ignored.has(entry.id));
      const all = visible.every(entry => selected.has(entry.id));
      for (const entry of visible) changeSelection(entry.id, !all);
      break;
    }
    case "ignore":
      if (!runnable.has(item?.state)) return;
      if (!ignored.delete(value)) { changeSelection(value, false); ignored.add(value); }
      break;
    case "restore":
      if (item?.state !== "ignored") return;
      if (!restored.delete(value)) restored.add(value);
      break;
    case "clear": clearDraft(); break;
    case "add": if (canManage) sourceForm(); return;
    case "edit": if (canManage && source) sourceForm(source); return;
    case "import": if (canManage) importForm(); return;
    case "unsubscribe":
      if (canManage && source) {
        modal(`退订 ${source.name}？`, "<p>停止此来源的后续检查。已收录的文章会保留。</p>",
          button("取消", "close") + button("确认退订", "unsubscribe-confirm", source.id, "primary"));
      }
      return;
    case "unsubscribe-confirm":
      if (canManage && source) run(async () => {
        await post("subscription_unsubscribe", { id: source.id, revision: source.revision });
        $("dialog").close();
        await load();
        notify("已退订。");
      }, async error => {
        if ([404, 409].includes(error.status)) $("dialog").close();
        return reconcile(error);
      });
      return;
    case "preview":
      if (!inbox.items.some(entry => mayListen(entry) && selected.has(entry.id))) allowAudio = false;
      preview(); return;
    case "start": startPlan(); return;
    case "close":
      if (reading) returnFromReader();
      else $("dialog").close();
      return;
    case "document": openReader("doc", control); return;
    case "episode-reader": openReader("job", control); return;
    case "reader-related": {
      const [kind, id] = JSON.parse(value), { opener } = reading ?? {};
      returnFromReader(() => {
        openReader(kind, linkTo(id));
        // Closing the last one leads back to where the first was opened.
        if (reading) reading.opener = opener ?? null;
      });
      return;
    }
    case "reader-panel":
      if (!reading?.data) return;
      keepPlace(reading, () => {
        reading.panel = reading.panel === value ? null : value;
        showPanels(reading);
      });
      if (reading.panel === "share") access.openShare(reading);
      return;
    case "reader-focus": setFocus(!document.body.classList.contains("focused")); return;
    case "reader-flag": toggleFlag(reading, value); return;
    case "reader-heading": {
      if (reading?.data && !reading.returning) goToHeading(reading, value);
      return;
    }
    case "reader-remark": {
      const [section, paragraph] = value.split(":");
      if (!reading?.data || reading.returning || !reading.sections[section]?.[paragraph]) return;
      reading.editing = null;
      reading.section = section;
      setReadingPosition(reading, Number(paragraph));
      renderReader(reading, [action, value]);
      return;
    }
    case "reader-notes":
      if (!reading?.data) return;
      // The same button leads back to the place in the text.
      if (reading.peeking !== undefined) {
        $("reader-scroll").scrollTop = reading.scrollTop = reading.peeking;
        reading.peeking = undefined;
        showPlace(reading);
        return;
      }
      reading.peeking = $("reader-scroll").scrollTop;
      $("reader-notes").scrollIntoView?.({ block: "start" });
      $("reader-notes").querySelector("button")?.focus({ preventScroll: true });
      return;
    case "reader-nav":
      if (!reading?.data) return;
      changeSide(reading, () => toggleColumn("nav"));
      if (isShelf()) renderShelf();
      $("reader-nav").setAttribute("aria-pressed", String(!document.body.classList.contains("alone")));
      return;
    case "reader-ask":
      if (!reading?.data || reading.returning) return;
      if (!picks.some(({ kind, id }) => kind === reading.kind && id === reading.id) && !pickArticle(reading)) return; // The message says why.
      returnFromReader({ action: "view", value: "review" });
      return;
    case "reader-side":
      if (!reading?.data || !sideFits()) return;
      changeSide(reading, () => { layout.side = layout.side === "on" ? "off" : "on"; });
      readerView.save(layout);
      return;
    case "reader-language":
      if (reading?.data) changeLayout(reading, "language", value);
      return;
    case "reader-layout-reset":
      if (!reading?.data) return;
      for (const [key, entry] of Object.entries(readerView.defaults())) if (!["language", "side"].includes(key)) changeLayout(reading, key, entry);
      return;
    case "reader-footnote": {
      const note = nearestShown(paragraphBlock(Number(value)));
      if (!reading?.data || !note) return;
      note.tabIndex = -1;
      note.scrollIntoView({ block: "center" });
      note.focus({ preventScroll: true });
      return;
    }
    case "job-reader":
      if (activeJob?.id === value && canJobAction("reader", activeJob)) openReader("job", control);
      return;
    case "reader-project": {
      if (!reading?.data || reading.returning) return;
      const reader = reading, { kind, id, section, opener, data: { rev, title } } = reader, paragraph = Number(value);
      const text = reader.sections[section][paragraph];
      const begin = () => {
        if (reading !== reader || reader.returning || !$("dialog").open) return false;
        stopReading();
        return true;
      };
      research.capture({ kind, id, rev, title, section, paragraph, text }, begin, (message, project) =>
        openReader(kind, { dataset: { value: id } }, null, { opener, section, paragraph, message, project }));
      return;
    }
    case "reader-pick":
      if (reading?.data && !reading.returning) togglePick(reading,Number(value),control);
      return;
    case "review-open": case "review-save": case "review-delete": case "review-issue": case "review-resolve":
      reviewAction(action,value); return;
    case "review-build": verifyReview(true); return;
    case "review-clear":
      if (answering()) return;
      if (reviewDirty() && !window.confirm("清空选材和未保存的标题、草稿？")) return;
      resetReview(); listReviews(); render(); $("workspace-title").focus(); return;
    case "review-remove":
      if (!mayDrop()) return;
      if (content.messages.length) detachKeepingDraft();
      invalidatePicks(p => p === picks[Number(value)], "");
      render();
      $("workspace-title").focus();
      return;
    case "review-cite": {
      const pick = picks[Number(value)];
      citeReview(pick, control);
      return;
    }
    case "reader-personal-reload": if (reading && !reading.personal?.busy) loadPersonal(reading); return;
    case "reader-reload": if (reading) loadReader(reading); return;
    case "reader-public-reload": if (reading) loadPublicMarks(reading); return;
    case "reader-public-count": if (reading) changeCounting(reading, value === "on"); return;
    case "reader-retry-save": retryReadingSave(reading); return;
    case "reader-clear-copies":
      if (reading?.data && window.confirm("清除保留的未发送记录？")) {
        reading.draft.copies = [];
        retainDraft(reading);
        renderReader(reading);
      }
      return;
    case "reader-section":
    case "reader-position":
    case "reader-mark":
    case "reader-note":
    case "reader-cancel-note": {
      const reader = reading;
      if (!reader?.data || reader.returning) return;
      if (action === "reader-section") {
        if (reader.section === value || !reader.sections[value]?.length) return;
        reader.editing = null;
        reader.section = value;
        setReadingPosition(reader, reader.positions[value]);
        renderReader(reader, [action, value]);
        return;
      }
      const index = Number(value);
      if (!reader.sections[reader.section][index]) return;
      if (action === "reader-position") {
        setReadingPosition(reader, index);
        renderReader(reader, [action, index]);
        saveReading(reader);
      } else if (action === "reader-mark") {
        const mark = reader.marks.find(entry => entry.section === reader.section && entry.paragraph === index);
        if (mark?.note && !window.confirm("移除这一段的划线和批注？")) return;
        changeMark(reader, index, "", Boolean(mark));
      } else {
        if (action === "reader-cancel-note") {
          reader.draft.edits.delete(markKey(reader.section, index));
          retainDraft(reader);
        }
        setReadingPosition(reader, index);
        reader.editing = action === "reader-note" ? index : null;
        renderReader(reader, reader.editing === null ? ["reader-note", index] : ["editor"]);
      }
      return;
    }
    case "job": {
      const wasOpen = $("dialog").open;
      const current = wasOpen && activeJob?.id === value ? activeJob : listedJob(value);
      const region = $("detail").contains(control) ? "detail" : "main-list";
      run(async () => {
        const canFetch = !Array.isArray(current?.execution?.actions) || canJobAction("status", current);
        const job = canFetch ? await requestJob("status", value) : current;
        if (wasOpen && !$("dialog").open) return;
        if (!wasOpen) jobOpener = { id: value, region };
        showJob(job);
      });
      return;
    }
    case "copy-job-id":
      if ($("dialog").open && activeJob?.id === value) {
        const scope = session;
        const job = activeJob;
        const feedback = (message, error) => {
          if (scope === session && activeJob === job && $("dialog").open) notify(message, error);
        };
        const clipboard = globalThis.navigator?.clipboard;
        if (!clipboard?.writeText) {
          feedback("当前环境不支持自动复制，请手动选择任务 ID。", true);
          return;
        }
        clipboard.writeText(value)
          .then(() => feedback("已复制任务 ID。"))
          .catch(() => feedback("无法自动复制，请手动选择任务 ID。", true));
      }
      return;
    case "back-job": if (activeJob?.id === value) showJob(activeJob); return;
    case "prepare-retry": prepareRetry(value); return;
    case "prepare-recollect": prepareRetry(value, "recollect"); return;
    case "reader-recollect": returnFromReader(() => recollectFromReader(value)); return;
    case "cancel":
      if (activeJob?.id !== value || !canJobAction("cancel", activeJob)) return;
      modal("确认取消任务", "<p>取消后，此任务将停止后续处理。</p>",
        button("返回任务", canJobAction("status", activeJob) ? "job" : "back-job", value) +
        button("确认取消", "confirm-cancel", value, "primary"));
      return;
    case "confirm-cancel": changeJob("cancel", value); return;
    case "pause": case "resume": case "retry": case "recollect": changeJob(action, value); return;
    default: return;
  }
  render();
  if (control.isConnected) control.focus();
  else if (!$("dialog").open) {
    const next = [...$("workspace").querySelectorAll("button[data-action]")].find(el =>
      el.dataset.action === action && el.dataset.value === value);
    next?.focus();
  }
});
