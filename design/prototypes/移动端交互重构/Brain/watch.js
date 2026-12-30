'use strict';

const watchWeekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

function watchSeed() {
  return {
    interests: [
      { name: '算力成本', enabled: true },
      { name: '开源模型', enabled: true },
    ],
    draft: '',
    addError: '',
    frequency: 'daily',
    time: '07:30',
    weekday: 0,
    scope: 'all',
    personalized: false,
    reminders: false,
    quietStart: '22:00',
    quietEnd: '07:00',
    edit: null,
  };
}

function watchSummary() {
  const watch = state.brain?.watch;
  if (!watch || watch.frequency === 'manual') return '手动检查';
  if (watch.frequency === 'weekly') return `每${watchWeekdays[watch.weekday]} ${watch.time}`;
  return `每天 ${watch.time}`;
}

function watchBody(page) {
  if (page !== 'following' && page !== 'settingsBrain') return '';
  const watch = state.brain.watch;
  const panel = (title, content, note = '') => `<section class="bWatchSection">
    <h2>${title}</h2><div class="bWatchPanel">${content}</div>
    ${note ? `<p class="bWatchNote">${note}</p>` : ''}
  </section>`;
  const switchRow = (action, label, checked) => B(action,
    `<span>${esc(label)}</span><span class="bWatchSwitch" aria-hidden="true"></span>`,
    'bWatchRow', '', `type="button" role="switch" aria-checked="${checked}"`);
  const detail = (action, label, value = '', expanded = null) => B(action,
    `<span>${label}</span><span class="bWatchValue">${esc(value)}${ic('go', 13)}</span>`,
    'bWatchRow', '', `type="button"${expanded === null ? '' : ` aria-expanded="${expanded}"`}`);

  if (page === 'following') {
    const topic = '面向 RSI 的基础设施';
    const trackingAction = state.brain.tracking ? '暂停跟踪' : '恢复跟踪';
    const research = B('wTracking', `<span>${topic}</span><span class="bWatchLink">${trackingAction}</span>`,
      'bWatchRow', '', 'type="button"');
    const interests = watch.interests.map(({ name, enabled }, i) => switchRow(`wToggle:${i}`, name, enabled)).join('');
    const add = `<div class="bWatchAdd">
      <input type="text" data-b-watch-field="draft" aria-label="新增关注对象" placeholder="输入关注对象"
        value="${esc(watch.draft)}" maxlength="60" enterkeyhint="done" autocomplete="off">
      ${B('wAdd', '添加', 'bWatchLink', '', 'type="button"')}
    </div>${watch.addError ? `<p class="bWatchError" role="status">${esc(watch.addError)}</p>` : ''}`;

    return `<div class="bWatch">
      ${panel('研究主题', research)}
      ${panel('关注对象', interests + add)}
      ${detail('b:settingsBrain', '跟踪设置', watchSummary())}
    </div>`;
  }

  const choices = (op, label, items, selected) => `<div class="bWatchChoices" role="group" aria-label="${label}">
    ${items.map(([value, text]) => B(`${op}:${value}`, text, '', '',
      `type="button" aria-pressed="${value === selected}"`)).join('')}
  </div>`;
  const timeField = (label, field) => `<label class="bWatchRow"><span>${label}</span>
    <input class="bWatchField" type="time" data-b-watch-field="${field}" value="${esc(watch.edit[field])}" required>
  </label>`;
  const editor = fields => `<div class="bWatchEditor">${fields}
    ${watch.edit.error ? `<p class="bWatchError" role="status">${esc(watch.edit.error)}</p>` : ''}
    <div class="bWatchEditorActions">
      ${B('wCancel', '取消', '', '', 'type="button"')}
      ${B('wSave', '完成', 'bWatchLink', '', 'type="button"')}
    </div>
  </div>`;
  const frequency = choices('wFrequency', '检查频率',
    [['manual', '手动'], ['daily', '每日'], ['weekly', '每周']], watch.frequency);
  const weekly = watch.frequency === 'weekly';
  const editingSchedule = watch.edit?.kind === 'schedule';
  const weekdayField = () => `<label class="bWatchRow"><span>检查日</span>
    <select class="bWatchField" data-b-watch-field="weekday">${watchWeekdays.map((day, index) =>
      `<option value="${index}"${index === watch.edit.weekday ? ' selected' : ''}>${day}</option>`).join('')}
    </select></label>`;
  const schedule = watch.frequency === 'manual' ? '' :
    detail('wEdit:schedule', '检查时刻', weekly ? `${watchWeekdays[watch.weekday]} ${watch.time}` : watch.time, editingSchedule) +
    (editingSchedule ? editor((weekly ? weekdayField() : '') + timeField('时间', 'time')) : '');

  const scope = choices('wScope', '本机资料范围', [['all', '全部资料'], ['starred', '仅星标资料']], watch.scope);
  const deviceRow = `<div class="bWatchRow"><span>检查设备</span><span class="bWatchValue">本机</span></div>`;
  const editingQuiet = watch.edit?.kind === 'quiet';
  const quietEnd = watch.quietEnd < watch.quietStart ? `次日 ${watch.quietEnd}` : watch.quietEnd;
  const quiet = watch.reminders ? detail('wEdit:quiet', '免打扰', `${watch.quietStart}–${quietEnd}`, editingQuiet) +
    (editingQuiet ? editor(timeField('开始时刻', 'quietStart') + timeField('结束时刻', 'quietEnd')) : '') : '';

  return `<div class="bWatch">
    ${panel('检查频率', frequency + schedule, schedule ? '按本机时区的当地时间检查。' : '')}
    ${panel('本机资料范围', scope + deviceRow)}
    ${panel('推荐', switchRow('wPersonalized', '普通推荐个性化', watch.personalized), '此设置不影响重要反证。')}
    ${panel('提醒', switchRow('wReminders', '系统提醒（模拟）', watch.reminders) + quiet)}
    ${detail('b:following', '关注管理')}
    <p class="bWatchNote">离线演示。外部服务与付费已禁用。</p>
  </div>`;
}

function watchAction(op, v) {
  const brain = state.brain;
  const watch = brain.watch;
  switch (op) {
    case 'wTracking':
      brain.tracking = !brain.tracking;
      break;
    case 'wToggle': {
      const interest = /^\d+$/.test(v) && watch.interests[Number(v)];
      if (interest) interest.enabled = !interest.enabled;
      break;
    }
    case 'wAdd': {
      const name = watch.draft.trim();
      const normalized = name.normalize('NFKC').toLowerCase();
      if (!name) {
        watch.addError = '请输入关注对象。';
      } else if (watch.interests.some(interest => interest.name.normalize('NFKC').toLowerCase() === normalized)) {
        watch.addError = '已关注这个对象。';
      } else {
        watch.interests.push({ name, enabled: true });
        watch.draft = '';
        watch.addError = '';
      }
      break;
    }
    case 'wFrequency':
      if (['manual', 'daily', 'weekly'].includes(v)) {
        watch.frequency = v;
        if (watch.edit?.kind === 'schedule') watch.edit = null;
      }
      break;
    case 'wScope':
      if (v === 'all' || v === 'starred') watch.scope = v;
      break;
    case 'wPersonalized':
      watch.personalized = !watch.personalized;
      break;
    case 'wReminders':
      watch.reminders = !watch.reminders;
      if (watch.edit?.kind === 'quiet') watch.edit = null;
      break;
    case 'wEdit':
      if (watch.edit?.kind === v) {
        watch.edit = null;
      } else if (v === 'schedule' && watch.frequency !== 'manual') {
        watch.edit = { kind: v, time: watch.time, weekday: watch.weekday };
      } else if (v === 'quiet' && watch.reminders) {
        watch.edit = { kind: v, quietStart: watch.quietStart, quietEnd: watch.quietEnd };
      }
      break;
    case 'wCancel':
      watch.edit = null;
      break;
    case 'wSave': {
      const edit = watch.edit;
      if (!edit) break;
      const isTime = value => /^([01]\d|2[0-3]):[0-5]\d$/.test(value);
      if (edit.kind === 'schedule') {
        if (!isTime(edit.time)) {
          edit.error = '请选择有效时刻。';
          break;
        }
        watch.time = edit.time;
        watch.weekday = edit.weekday;
      } else {
        if (!isTime(edit.quietStart) || !isTime(edit.quietEnd) || edit.quietStart === edit.quietEnd) {
          edit.error = '请选择不同的开始和结束时刻。';
          break;
        }
        watch.quietStart = edit.quietStart;
        watch.quietEnd = edit.quietEnd;
      }
      watch.edit = null;
      break;
    }
  }
}

document.addEventListener('input', event => {
  const input = event.target;
  const field = input.dataset?.bWatchField;
  if (!field || !input.closest('#screen .bWatch')) return;
  const watch = state.brain.watch;
  if (field === 'draft') {
    watch.draft = input.value;
  } else if (watch.edit && Object.hasOwn(watch.edit, field)) {
    watch.edit[field] = field === 'weekday' ? Number(input.value) : input.value;
  }
});

document.addEventListener('keydown', event => {
  if (event.key !== 'Enter' || event.isComposing || event.keyCode === 229 || event.repeat) return;
  if (event.target.dataset?.bWatchField !== 'draft') return;
  const page = event.target.closest('#screen .bWatch');
  if (!page) return;
  event.preventDefault();
  page.querySelector('[data-act="wAdd"]')?.click();
});
