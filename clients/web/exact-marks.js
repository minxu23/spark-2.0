"use strict";
// Marks on exact words, shared with the phone and the Mac. The service keeps them as places in the stored Markdown,
// so what is selected on screen is first found there. contracts/api/精确划线.md has the rules.
globalThis.createExactMarks = host => {
  const { $, esc, button, notify, post } = host;
  const most = 500, longest = 5000, noteLimit = 2000;

  // ---- Places. The parser does not say where a character came from, so it is asked: a character that no text
  // contains goes into the source, and the place where it comes out counts if nothing else changed.

  const probe = "\u{E00F}";
  // For one mark. A paragraph can have hundreds of them.
  const askLimit = 1500;

  // `show` gives the text on screen for a source. Places on screen count UTF-16 units, those of the source characters.
  function sourceMap(source, show) {
    const chars = Array.from(source), text = show(source), asked = new Map();
    let questions = 0;
    if (source.includes(probe)) return null;
    // Nothing inside an address reaches the screen, and asking about each of its letters takes most of the time.
    const silent = new Set();
    for (const match of source.matchAll(/\]\(([^()<>\s]{8,})\)/g)) {
      if (text.includes(match[1])) continue;
      const start = Array.from(source.slice(0, match.index)).length + 2;
      for (let at = start + 1; at < start + Array.from(match[1]).length; at++) silent.add(at);
    }

    function place(at) {
      if (asked.has(at)) return asked.get(at);
      if (silent.has(at) || questions++ >= askLimit) return null;
      const shown = show(chars.slice(0, at).join("") + probe + chars.slice(at).join(""));
      const found = shown.indexOf(probe);
      const result = found >= 0 && shown.slice(0, found) + shown.slice(found + 1) === text ? found : null;
      asked.set(at, result);
      return result;
    }

    // The first place of the source that counts and fits. They come in the order of the screen.
    function first(fits) {
      let low = 0, high = chars.length + 1, best = null;
      while (low < high) {
        const middle = (low + high) >> 1;
        let next = middle;
        while (next < high && place(next) === null) next++;
        if (next === high) high = middle;
        else if (fits(place(next))) { best = next; high = middle; }
        else low = next + 1;
      }
      return best;
    }

    function last(before) {
      let next = Math.min(before, chars.length + 1) - 1;
      while (next >= 0 && place(next) === null) next--;
      return next;
    }

    // Where words on screen stand in the source.
    function toSource(start, end) {
      const words = text.slice(start, end), wanted = Array.from(words);
      if (!words.trim()) return null;
      questions = 0;
      // Most words have no marks inside.
      let tries = 0;
      for (let at = source.indexOf(words); at >= 0 && tries < 30; at = source.indexOf(words, at + 1), tries++) {
        const from = Array.from(source.slice(0, at)).length;
        if (place(from) === start && place(from + wanted.length) === end) return [from, from + wanted.length];
      }
      const outerStart = first(value => value >= start), innerStart = last(first(value => value > start) ?? chars.length + 1);
      const innerEnd = first(value => value >= end), outerEnd = last(first(value => value > end) ?? chars.length + 1);
      if ([outerStart, innerEnd].includes(null) || innerStart < 0 || outerEnd < 0 || place(outerStart) !== start || place(innerStart) !== start ||
          place(innerEnd) !== end || place(outerEnd) !== end || innerStart >= innerEnd) return null;
      // Prefer a quote that reads the same by itself, so that no half of a `**` is left over.
      for (const [from, to] of [[innerStart, innerEnd], [innerStart, outerEnd], [outerStart, innerEnd], [outerStart, outerEnd]]) {
        if (show(chars.slice(from, to).join("")).trim() === words.trim()) return [from, to];
      }
      return [innerStart, innerEnd];
    }

    // Which part of the screen shows a part of the source.
    function toScreen(from, to) {
      if (from < 0 || to > chars.length) return null;
      questions = 0;
      let start = from;
      while (start < to && place(start) === null) start++;
      const end = last(to + 1);
      return start < end && place(start) < place(end) ? [place(start), place(end)] : null;
    }

    return { text, toSource, toScreen };
  }

  // The service counts composed characters. `composed[i]` is the number of them before character i of the source.
  function composing(source) {
    if (source.normalize("NFC") === source) return null;
    const composed = [0];
    let count = 0, joined = "";
    for (const [cluster] of source.matchAll(/\P{M}\p{M}*|\p{M}+/gu)) {
      const whole = cluster.normalize("NFC");
      joined += whole;
      count += Array.from(whole).length;
      const size = Array.from(cluster).length;
      for (let i = 1; i < size; i++) composed.push(null);
      composed.push(count);
    }
    return joined === source.normalize("NFC") ? composed : [];
  }

  // One paragraph of the open article: from the screen to what the service stores, and back.
  function paragraphMap(reader, section, index) {
    const { source, whole, show } = host.paragraph(reader, section, index);
    const cache = reader.exactMaps ??= new Map(), key = `${section}:${index}`, text = show(source);
    let known = cache.get(key);
    if (known?.text === text && known.source === source) return known;
    const map = sourceMap(source, show), composed = composing(whole);
    // The paragraph on screen may have lost the spaces it starts with. The service counts them.
    const lead = Array.from(whole.slice(0, whole.indexOf(source))).length;
    known = {
      source, text,
      store(start, end) {
        const range = map?.toSource(start, end)?.map(at => composed ? composed[at + lead] : at + lead);
        if (!range || range.some(at => !Number.isInteger(at))) return null;
        return { section, paragraph: index, start: range[0], end: range[1],
          quote: Array.from(whole.normalize("NFC")).slice(...range).join("") };
      },
      shown({ start, end }) {
        const range = [start, end].map(at => (composed ? composed.indexOf(at) : at) - lead);
        // A mark may begin in the spaces that are left out here.
        return map?.toScreen(Math.max(0, range[0]), Math.min(Array.from(source).length, range[1])) ?? null;
      }
    };
    cache.set(key, known);
    return known;
  }

  // ---- What the service has, and what is on its way there

  // By reading key. An entry outlives the reader while something in it was not saved.
  const entries = new Map();
  const entryOf = reader => reader && host.available() ? entries.get(reader.key) : undefined;
  const shows = entry => host.reading()?.key === entry.key && host.reading().data && $("reader-scroll");
  const fresh = entry => host.reading()?.data?.rev === entry.rev;
  const keeps = entry => entry.ops.length > 0 || entry.kept.length > 0 || dirty(entry);
  const dirty = entry => entry.editing !== null && entry.editing.text.trim() !== entry.editing.base.trim();

  const whole = mark => mark && typeof mark === "object" && ["body", "summary"].includes(mark.section) && typeof mark.note === "string" &&
    ["current", "moved", "changed"].includes(mark.state) && (mark.quote === undefined || typeof mark.quote === "string") &&
    (mark.state === "changed" || [mark.paragraph, mark.start, mark.end].every(Number.isSafeInteger) &&
      mark.paragraph >= 0 && mark.start >= 0 && mark.start < mark.end && typeof mark.quote === "string");
  const place = ({ section, paragraph, start, end, quote }) => ({ section, paragraph, start, end, quote });
  const placed = mark => mark.state !== "changed";

  // The marks as the person left them, whether or not the service has them yet.
  function current(entry) {
    const marks = new Map(entry.marks);
    for (const op of entry.ops) {
      if (op.type === "add") for (const [id, mark] of op.marks) marks.set(id, { ...mark, state: "current", waiting: true });
      else if (op.type === "remove") marks.delete(op.id);
      else if (marks.has(op.id)) marks.set(op.id, { ...marks.get(op.id), waiting: true, ...(op.type === "note" ? { note: op.note } : { state: "current" }) });
    }
    return marks;
  }

  function keep(entry, mark, note = mark?.note ?? "") {
    entry.kept.push({ quote: mark?.quote ?? "", note });
  }

  // Joins what the person did with what another device did since.
  function join(entry) {
    const ops = [], coming = new Map(), apart = new Map();
    for (const op of entry.ops) {
      // The answer to this one decides.
      if (op === entry.sending) {
        ops.push(op);
        if (op.type === "add") for (const [id, mark] of op.marks) coming.set(id, mark);
        if (op.type === "note") coming.set(op.id, { ...(entry.marks.get(op.id) ?? op.mark), note: op.note });
        continue;
      }
      if (op.type === "add") {
        if (op.rev === entry.rev) {
          // Its reply was lost, but it had arrived.
          if (op.tried) for (const id of [...op.marks.keys()]) if (entry.marks.has(id)) op.marks.delete(id);
          if (op.marks.size) ops.push(op);
          for (const [id, mark] of op.marks) coming.set(id, mark);
        } else {
          for (const [id, mark] of op.marks) if (!entry.marks.has(id)) keep(entry, mark);
          entry.problem = "原文刚改过，有划线没能保存。文字留在下面，可以复制后重新划线。";
        }
        continue;
      }
      const mark = coming.get(op.id) ?? entry.marks.get(op.id);
      if (op.type === "remove") {
        if (!mark) continue;
        if (mark.note === op.base) ops.push(op);
        else entry.problem = "另一台设备刚改过这条笔记，所以没有删除，请核对。";
      } else if (op.type === "place") {
        if (mark?.state === "moved") ops.push(op);
      } else if (mark?.note === op.note) {
        continue;
      } else if (mark?.note === op.base) {
        ops.push(op);
        coming.set(op.id, { ...mark, note: op.note });
      } else if (apart.get(op.id)?.note === op.base) {
        // Written further after the note became a mark of its own.
        apart.get(op.id).note = op.note;
      } else {
        // Changed or deleted on another device meanwhile. What was written here stays as a mark of its own.
        const at = mark ? placed(mark) && op.rev === entry.rev && mark : op.rev === entry.rev && placed(op.mark) && op.mark;
        if (at) {
          const own = { ...place(at), note: op.note };
          ops.push({ type: "add", rev: entry.rev, marks: new Map([[mark ? crypto.randomUUID() : op.id, own]]) });
          apart.set(op.id, own);
        } else keep(entry, mark ?? op.mark, op.note);
        entry.problem = mark ? "另一台设备也改过这条笔记，两份都留着，请核对。" : "这条划线在另一台设备上删掉了。你写的笔记还留着，请核对。";
      }
    }
    entry.ops = ops;
    const { editing } = entry;
    if (!editing) return;
    const mark = current(entry).get(editing.id);
    if (!mark && !dirty(entry)) entry.editing = null;
    else if (!mark) {
      const at = editing.rev === entry.rev && placed(editing.mark);
      if (at) entry.ops.push({ type: "add", rev: entry.rev, marks: new Map([[editing.id, { ...place(editing.mark), note: "" }]]) });
      else keep(entry, editing.mark, editing.text.trim());
      if (at) editing.base = "";
      else entry.editing = null;
      entry.problem = "这条划线在另一台设备上删掉了。你写的笔记还留着，请核对。";
    } else if (!dirty(entry)) editing.base = editing.text = mark.note;
  }

  const readable = reply => Number.isSafeInteger(reply?.version) && reply.version >= 0 && reply.fields && typeof reply.fields === "object";

  function take(entry, reply) {
    // Asked for before the last change went through. After a restore from a backup the numbers may go back.
    if (reply.version < entry.version && reply.restored === entry.restored) return;
    entry.restored = reply.restored;
    entry.version = reply.version;
    entry.rev = Number.isSafeInteger(reply.rev) ? reply.rev : entry.rev;
    const marks = reply.fields.marksByID;
    entry.marks = new Map(Object.entries(marks && typeof marks === "object" ? marks : {}).filter(([, mark]) => whole(mark)));
    join(entry);
  }

  // The reply that also fills the form of the personal state.
  function adopt(reader, reply) {
    if (!host.available() || !readable(reply)) return;
    const entry = entries.get(reader.key) ?? { key: reader.key, kind: reader.kind, id: reader.id, rev: reader.data.rev, version: 0,
      marks: new Map(), ops: [], kept: [], editing: null, problem: "", sending: null, running: null };
    entries.set(reader.key, entry);
    take(entry, reply);
    draw(entry);
    flush(entry);
  }

  function failed(entry, error) {
    if (![401, 403, 404].includes(error.status)) return false;
    entries.delete(entry.key);
    host.lost(entry, error);
    return true;
  }

  function payload(entry, op) {
    const common = { target: { kind: entry.kind, id: entry.id }, sourceRev: entry.rev, baseVersion: entry.version };
    const set = marks => ({ ...common, set: { marksByID: marks } });
    if (op.type === "add") return set(Object.fromEntries([...op.marks].map(([id, mark]) => [id, { ...place(mark), note: mark.note }])));
    if (op.type === "remove") return { ...common, remove: ["marksByID." + op.id] };
    if (op.type === "note") return set({ [op.id]: { note: op.note } });
    const mark = entry.marks.get(op.id);
    return set({ [op.id]: { ...place(mark), note: mark.note } });
  }

  function arrived(entry, op) {
    const updatedAt = Math.floor(Date.now() / 1000);
    if (op.type === "add") for (const [id, mark] of op.marks) entry.marks.set(id, { ...mark, state: "current", updatedAt });
    else if (op.type === "remove") entry.marks.delete(op.id);
    else {
      const mark = entry.marks.get(op.id);
      if (mark) entry.marks.set(op.id, { ...mark, updatedAt, ...(op.type === "note" ? { note: op.note } : { state: "current" }) });
    }
    entry.ops = entry.ops.filter(each => each !== op);
  }

  function flush(entry) {
    entry.running ??= send(entry).finally(() => {
      entry.running = null;
      if (entries.get(entry.key) !== entry) return;
      if (!shows(entry) && !keeps(entry)) entries.delete(entry.key);
      draw(entry);
    });
    return entry.running;
  }

  async function send(entry) {
    const alive = () => entries.get(entry.key) === entry && host.available();
    let conflicts = 0;
    while (alive() && entry.ops.length) {
      const op = entry.sending = entry.ops[0];
      try {
        const body = payload(entry, op), key = JSON.stringify(body);
        // The same change is sent again under the same name, so the service makes it once.
        if (op.request?.key !== key) op.request = { key, id: crypto.randomUUID() };
        if (!await host.verified() || !alive()) return;
        op.tried = true;
        const { version } = await post("personal_patch", { ...body, request: op.request.id });
        if (!alive()) return;
        if (!Number.isSafeInteger(version) || version <= body.baseVersion) throw host.fail(502, "划线保存回执格式不匹配");
        host.advance(entry, body.baseVersion, version);
        entry.version = version;
        entry.sending = null;
        arrived(entry, op);
        if (!entry.ops.length && conflicts === 0) entry.problem = "";
      } catch (error) {
        if (!alive() || failed(entry, error)) return;
        entry.sending = null;
        if (error.status === 409 && ++conflicts < 4) {
          try {
            const reply = await post("personal_get", { target: { kind: entry.kind, id: entry.id } });
            if (!alive()) return;
            if (!readable(reply)) throw host.fail(502, "个人状态格式不匹配");
            take(entry, reply);
            continue;
          } catch (failure) {
            if (!alive() || failed(entry, failure)) return;
          }
        } else if (error.status === 400 || error.status === 413) {
          entry.ops = entry.ops.filter(each => each !== op);
          if (op.type === "add") for (const mark of op.marks.values()) keep(entry, mark);
          if (op.type === "note") keep(entry, entry.marks.get(op.id), op.note);
          entry.problem = error.message === "storage_limit" ? "你的存储空间已满，没有保存。文字留在下面，可以复制。" : error.status === 413 ? `每篇最多 ${most} 条划线，这一条没有保存。` : "服务没有接受这处改动，文字留在下面，可以复制。";
          continue;
        }
        entry.problem = "有划线或笔记还没有保存，内容留在这个页面。";
        return;
      } finally {
        entry.sending = null;
      }
      draw(entry);
    }
  }

  function push(entry, op) {
    entry.ops.push({ rev: entry.rev, ...op });
    entry.problem = "";
    // The marks may have been read again since the person began to write.
    if (op.type === "note") join(entry);
    draw(entry);
    flush(entry);
  }

  function setNote(entry, id, note, base) {
    const mark = current(entry).get(id);
    if (!mark || mark.note === note || note === base.trim()) return;
    const waiting = entry.ops.find(op => op !== entry.sending && !op.tried && (op.type === "add" ? op.marks.has(id) : op.type === "note" && op.id === id));
    if (waiting?.type === "add") waiting.marks.get(id).note = note;
    else if (waiting) waiting.note = note;
    else return push(entry, { type: "note", id, note, base, mark });
    draw(entry);
    flush(entry);
  }

  function remove(entry, id) {
    const mark = current(entry).get(id);
    if (!mark || mark.note && !window.confirm("删除这处划线和笔记？所有设备上都会消失。")) return;
    if (entry.editing?.id === id) entry.editing = null;
    const waiting = entry.ops.find(op => op !== entry.sending && !op.tried && op.type === "add" && op.marks.has(id));
    // Never sent, so nothing has to be taken back.
    if (waiting) {
      waiting.marks.delete(id);
      entry.ops = entry.ops.filter(op => op !== waiting || op.marks.size);
      return draw(entry);
    }
    entry.ops = entry.ops.filter(op => op === entry.sending || op.id !== id);
    push(entry, { type: "remove", id, base: entry.sending?.id === id && entry.sending.type === "note" ? entry.sending.note : entry.marks.get(id)?.note ?? mark.note });
  }

  // Writing in one note ends when another one is opened. Its words are saved, not dropped.
  function finish(entry) {
    const { editing } = entry;
    if (!editing) return true;
    const note = editing.text.trim();
    if ([...note].length > noteLimit) {
      notify(`笔记最多 ${noteLimit} 字。`, true);
      return false;
    }
    entry.editing = null;
    setNote(entry, editing.id, note, editing.base);
    return true;
  }

  function edit(entry, id) {
    if (entry.editing?.id !== id) {
      if (!finish(entry)) return;
      const mark = current(entry).get(id);
      if (!mark) return draw(entry);
      entry.editing = { id, base: mark.note, text: mark.note, mark, rev: entry.rev };
    }
    draw(entry);
    $("exact-note")?.focus();
  }

  // ---- The selection

  let chosen = null, timer = 0;
  const textBox = block => block.querySelector(".reader-text");

  // Counts the text before a place in the page.
  function offset(box, node, at) {
    let count = 0, found = false;
    const visit = each => {
      if (found) return;
      if (each === node && each.nodeType === 3) { count += at; found = true; return; }
      if (each.nodeType === 3) { count += each.data.length; return; }
      const children = [...each.childNodes];
      for (let i = 0; i <= children.length; i++) {
        if (each === node && i === at) { found = true; return; }
        if (i < children.length) visit(children[i]);
        if (found) return;
      }
    };
    visit(box);
    return found ? count : null;
  }

  // The same for a selection that ends beside the text: at the start of the next paragraph, or in the notes below.
  function within(box, node, at) {
    const inside = offset(box, node, at);
    if (inside !== null) return inside;
    const before = node.contains(box) ? [...node.childNodes].findIndex(child => child.contains(box)) >= at :
      Boolean(box.compareDocumentPosition(node) & 2);
    return before ? 0 : box.textContent.length;
  }

  function selected(reader) {
    const selection = document.getSelection?.();
    const pane = $("reader-scroll");
    if (!selection || selection.isCollapsed || !selection.rangeCount || !pane) return null;
    const range = selection.getRangeAt(0);
    const blockOf = node => (node.nodeType === 1 ? node : node.parentNode)?.closest("[data-paragraph]");
    const [first, last] = [blockOf(range.startContainer), blockOf(range.endContainer)];
    if (!first || !last || !pane.contains(first) || !pane.contains(last)) return null;
    const parts = [];
    for (let index = Number(first.dataset.paragraph); index <= Number(last.dataset.paragraph); index++) {
      const block = $(`reader-p-${index}`), box = textBox(block), text = box.textContent;
      if (host.hidden(block)) continue;
      let start = block === first ? within(box, range.startContainer, range.startOffset) : 0;
      let end = block === last ? within(box, range.endContainer, range.endOffset) : text.length;
      while (start < end && !text[start].trim()) start++;
      while (end > start && !text[end - 1].trim()) end--;
      if (start < end) parts.push({ index, start, end });
    }
    return parts.length ? { reader, section: reader.section, parts, range } : null;
  }

  function showBar() {
    const reader = host.reading(), entry = entryOf(reader), bar = $("exact-bar");
    if (!bar) return;
    chosen = entry && fresh(entry) && !reader.returning ? selected(reader) : null;
    bar.hidden = !chosen;
    const area = chosen?.range.getBoundingClientRect?.();
    if (!area) return;
    // Below the words, because the menu of a phone or tablet stands above them.
    const { width, height } = bar.getBoundingClientRect(), room = document.documentElement;
    const below = area.bottom + 10, fits = below + height <= room.clientHeight;
    // A long selection may leave the window on both sides.
    const top = Math.min(Math.max(8, fits ? below : area.top - height - 10), room.clientHeight - height - 8);
    bar.style.setProperty("left", Math.min(Math.max(8, area.left + area.width / 2 - width / 2), Math.max(8, room.clientWidth - width - 8)) + "px");
    bar.style.setProperty("top", top + "px");
  }

  function hideBar() {
    chosen = null;
    if ($("exact-bar")) $("exact-bar").hidden = true;
  }

  function mark(entry, writes) {
    const { reader, section, parts } = chosen ?? {};
    hideBar();
    if (reader !== host.reading() || section !== reader.section || !fresh(entry)) return;
    document.getSelection?.()?.removeAllRanges?.();
    const marks = new Map(), known = current(entry);
    let missed = 0, same = null, first = null;
    for (const { index, start, end } of parts) {
      const found = paragraphMap(reader, section, index).store(start, end);
      if (!found || found.end - found.start > longest) { missed++; continue; }
      const twin = [...known].find(([, each]) => placed(each) && ["section", "paragraph", "start", "end"].every(key => each[key] === found[key]));
      if (twin) { same ??= twin[0]; first ??= twin[0]; continue; }
      const id = crypto.randomUUID();
      marks.set(id, { ...found, note: "" });
      first ??= id;
    }
    if (known.size + marks.size > most) return notify(`每篇最多 ${most} 条划线。`, true);
    if (marks.size) push(entry, { type: "add", marks });
    if (missed) notify(marks.size ? "有一部分文字在原文里对不上，没有划线。" : "这些文字在原文里对不上，不能划线。可以少选一些再试。", true);
    if (first && (writes || same && !marks.size)) edit(entry, first);
  }

  document.addEventListener("selectionchange", () => {
    if (!$("exact-bar")) return;
    clearTimeout(timer);
    timer = setTimeout(showBar, 120);
  });
  // Pressing a button must not end the selection.
  $("dialog").addEventListener("mousedown", event => { if (event.target.closest("#exact-bar")) event.preventDefault(); });
  $("dialog").addEventListener("click", event => {
    const piece = event.target.closest("[data-exact]"), entry = entryOf(host.reading());
    if (!piece || !entry || event.target.closest("a, button") || document.getSelection?.()?.isCollapsed === false) return;
    edit(entry, piece.dataset.exact);
  });
  $("dialog").addEventListener("input", event => {
    const entry = entryOf(host.reading());
    if (event.target.id !== "exact-note" || !entry?.editing) return;
    entry.editing.text = event.target.value;
    showToggle(entry);
  });
  $("dialog").addEventListener("submit", event => {
    if (event.target.id !== "exact-form") return;
    event.preventDefault();
    const entry = entryOf(host.reading()), id = entry?.editing?.id;
    if (!id || !finish(entry)) return;
    draw(entry);
    focusMark(id);
  });

  const focusMark = id => ([...$("dialog").querySelectorAll('[data-action="exact-edit"]')].find(each => each.dataset.value === id) ??
    (host.side() ? $("reader-marks").querySelector("button") : $("reader-marks-toggle")))?.focus();

  // ---- Showing

  function paint(box, [start, end], id, noted) {
    let count = 0;
    const pieces = [];
    const visit = node => {
      for (const child of [...node.childNodes]) {
        if (child.nodeType !== 3) { visit(child); continue; }
        const from = Math.max(0, start - count), to = Math.min(child.data.length, end - count);
        count += child.data.length;
        if (from < to && child.data.slice(from, to).trim()) pieces.push([child, from, to]);
      }
    };
    visit(box);
    for (const [node, from, to] of pieces) {
      const { data } = node, piece = document.createElement("mark");
      piece.className = noted ? "exact-mark noted" : "exact-mark";
      piece.setAttribute("data-exact", id);
      piece.textContent = data.slice(from, to);
      node.replaceWith(...[data.slice(0, from), piece, data.slice(to)].filter(part => part !== ""));
    }
  }

  const form = entry => `<form id="exact-form" class="exact-form">
    <label>笔记<textarea id="exact-note" rows="3" maxlength="${noteLimit * 2}"></textarea></label>
    <div class="actions">${button("删除划线", "exact-remove", entry.editing.id)}${button("取消", "exact-cancel")}
      <button type="submit" class="primary">保存笔记</button></div></form>`;
  const quoted = mark => mark.quote ? `<p class="exact-quote">${esc(host.plain(mark.quote))}</p>` : "";

  function card(entry, id, mark) {
    return `<div class="reader-note exact-card">${quoted(mark)}${entry.editing?.id === id ? form(entry) :
      `<p class="exact-words">${esc(mark.note)}</p><div class="actions reader-tools">${button("编辑笔记", "exact-edit", id)}</div>`}</div>`;
  }

  // With the list in the column, the text shows the colour only.
  const inText = (entry, [id, mark]) => !host.side() && (mark.note || entry.editing?.id === id);

  // The marks of the section on screen by paragraph.
  function beside(entry, reader) {
    const result = new Map();
    if (!fresh(entry)) return result;
    for (const [id, mark] of ordered(current(entry))) {
      if (!placed(mark) || mark.section !== reader.section || !reader.sections[mark.section][mark.paragraph]) continue;
      if (!result.has(mark.paragraph)) result.set(mark.paragraph, []);
      result.get(mark.paragraph).push([id, mark]);
    }
    return result;
  }

  function ordered(marks) {
    const rank = ([, mark]) => [placed(mark) ? 0 : 1, mark.section === "summary" ? 0 : 1, mark.paragraph ?? 0, mark.start ?? 0];
    return [...marks].sort((a, b) => {
      const [one, two] = [rank(a), rank(b)];
      return one.map((value, i) => value - two[i]).find(Boolean) ?? 0;
    });
  }

  // Only what changed is drawn again, so a selection and the place in the text survive.
  function draw(entry, all = false) {
    const reader = host.reading();
    if (!shows(entry)) return;
    const marks = beside(entry, reader), drawn = all ? new Map() : reader.exactDrawn ?? new Map(), next = new Map(), changed = [];
    for (const [index, list] of marks) {
      next.set(index, [
        JSON.stringify(list.map(([id, mark]) => [id, mark.start, mark.end, Boolean(mark.note)])),
        JSON.stringify(list.filter(row => inText(entry, row)).map(([id, mark]) => [id, mark.note, entry.editing?.id === id]))
      ]);
    }
    for (const index of new Set([...drawn.keys(), ...next.keys()])) {
      const [text = "[]", cards = "[]"] = drawn.get(index) ?? [], [newText = "[]", newCards = "[]"] = next.get(index) ?? [];
      if (text !== newText || cards !== newCards) changed.push([index, text !== newText, cards !== newCards]);
    }
    reader.exactDrawn = next;
    const field = $("exact-note"), writing = field && document.activeElement === field ? [field.selectionStart, field.selectionEnd] : null;
    const update = () => {
      // After a move between the text and the column, cards of the other place would stay.
      if (all) for (const place of $("reader-scroll").querySelectorAll("[data-exact-notes]")) place.replaceChildren();
      for (const [index, text, cards] of changed) {
        const block = $(`reader-p-${index}`), list = marks.get(index) ?? [];
        if (!block) continue;
        if (text) {
          const box = textBox(block);
          if (!all) host.restore(reader, index, box);
          const map = list.length ? paragraphMap(reader, reader.section, index) : null;
          if (map && map.text.trim() === box.textContent.trim()) {
            for (const [id, mark] of list) {
              const range = map.shown(mark);
              if (range) paint(box, range, id, Boolean(mark.note));
            }
          }
        }
        if (cards) {
          block.querySelector("[data-exact-notes]").innerHTML = list.filter(row => inText(entry, row))
            .map(([id, mark]) => card(entry, id, mark)).join("");
        }
      }
    };
    if (all) update();
    else if (changed.length) host.keepPlace(reader, () => { update(); host.language(reader); });
    showList(entry, reader, marks);
    showToggle(entry);
    const area = $("exact-note");
    if (!area || !entry.editing) return;
    if (area.value !== entry.editing.text) area.value = entry.editing.text;
    if (writing && document.activeElement !== area) {
      area.focus();
      area.setSelectionRange?.(...writing);
    }
  }

  function showList(entry, reader, marks) {
    const panel = $("reader-marks"), side = host.side();
    const here = new Set(side ? [] : [...marks.values()].flat().map(([id]) => id));
    const list = ordered(current(entry)), stale = !fresh(entry);
    // A long list would push itself out of the column. What needs an answer is always there.
    const folds = side && list.length > 4;
    const seen = folds && !entry.all ? list.filter(([id, mark], index) => index < 3 || mark.state !== "current" || entry.editing?.id === id) : list;
    const rows = seen.map(([id, mark]) => {
      // The text shows this one open already.
      const editing = entry.editing?.id === id && !here.has(id);
      const remark = !placed(mark) ? "待核对：原文已经改动，没有找到这一处。" : mark.state === "moved" ? "原文改过，这一处的位置变了，请核对。" : "";
      const words = `${mark.note ? `<span class="exact-words">${esc(mark.note)}</span>` : ""}${mark.quote ? `<small>${esc(host.plain(mark.quote))}</small>` : ""}`;
      return `<li>${placed(mark) && !stale ? `<button type="button" class="side-note" title="看原文" data-action="exact-go" data-value="${esc(id)}">${words}</button>` : `<div class="side-note">${words}</div>`}
        ${remark ? `<p class="exact-remark">${remark}</p>` : ""}
        ${editing ? form(entry) : `<div class="actions reader-tools">${mark.state === "moved" && !stale ? button("位置没错", "exact-confirm", id) : ""}
          ${button(mark.note ? "改笔记" : "写笔记", "exact-edit", id)}</div>`}</li>`;
    }).join("");
    const html = `<h3>笔记${list.length ? ` ${list.length}` : ""}</h3><p role="status" id="exact-status">${stale ? "原文刚更新过，重新打开后才能对上位置。" : esc(entry.problem)}</p>
      <div class="actions">${stale ? button("重新打开", "reader-reload") : ""}${entry.ops.length && !entry.running ? button("重试保存", "exact-retry") : ""}</div>
      ${entry.kept.length ? `<div class="exact-kept">${entry.kept.map(({ quote, note }, index) =>
        `<label>没有保存的文字<textarea rows="2" readonly data-exact-kept="${index}"></textarea></label>`).join("")}
        ${button("清除这些文字", "exact-forget")}</div>` : ""}
      ${rows ? `<ul>${rows}</ul>${folds && (entry.all || seen.length < list.length) ? button(entry.all ? "收起" : `全部 ${list.length} 条`, "exact-all", "", "link") : ""}` : '<p class="muted">在正文里选中文字，就能划线或写笔记。手机和 Mac 上的划线也在这里。</p>'}`;
    if (panel.exactHTML === html && panel.childNodes.length) return;
    const focused = panel.contains(document.activeElement) ? document.activeElement.dataset : null;
    panel.exactHTML = html;
    panel.innerHTML = html;
    for (const field of panel.querySelectorAll("[data-exact-kept]")) {
      const { quote, note } = entry.kept[field.dataset.exactKept];
      field.value = [quote, note].filter(Boolean).join("\n\n");
    }
    if (focused?.action) [...panel.querySelectorAll("[data-action]")].find(each => each.dataset.action === focused.action && each.dataset.value === focused.value)?.focus();
  }

  function showToggle(entry) {
    const toggle = $("reader-marks-toggle");
    if (!toggle) return;
    toggle.hidden = !entry || host.side();
    if (!entry) return;
    const marks = [...current(entry).values()], check = marks.filter(mark => mark.state !== "current").length;
    toggle.textContent = [marks.length ? `划线 ${marks.length}` : "划线", ...(check ? [`待核对 ${check}`] : []),
      ...(entry.kept.length || dirty(entry) || entry.ops.length && !entry.running ? ["未保存"] : [])].join(" · ");
  }

  // After the reader drew its page.
  function render(reader) {
    hideBar();
    const entry = entryOf(reader);
    if (entry) draw(entry, true);
    else showToggle();
  }

  // Pictures arrived, so these paragraphs were drawn anew without their marks.
  function redraw(reader) {
    const entry = entryOf(reader);
    if (!entry) return;
    for (const index of reader.exactDrawn?.keys() ?? []) host.restore(reader, index, textBox($(`reader-p-${index}`)));
    draw(entry, true);
  }

  function act(action, value) {
    if (!action.startsWith("exact-")) return false;
    const reader = host.reading(), entry = entryOf(reader);
    if (!entry || !reader.data || reader.returning) return true;
    if (action === "exact-mark" || action === "exact-write") mark(entry, action === "exact-write");
    else if (action === "exact-edit") edit(entry, value);
    else if (action === "exact-remove") remove(entry, value);
    else if (action === "exact-retry") flush(entry), draw(entry);
    else if (action === "exact-cancel") {
      const id = entry.editing?.id;
      entry.editing = null;
      draw(entry);
      focusMark(id);
    } else if (action === "exact-all") {
      entry.all = !entry.all;
      draw(entry);
    } else if (action === "exact-confirm") {
      if (entry.marks.get(value)?.state === "moved" && !entry.ops.some(op => op.type === "place" && op.id === value)) push(entry, { type: "place", id: value });
    } else if (action === "exact-go") {
      const found = current(entry).get(value);
      if (found && placed(found) && fresh(entry)) host.go(reader, found.section, found.paragraph);
    } else if (action === "exact-forget" && window.confirm("清除这些没有保存的文字？")) {
      entry.kept = [];
      entry.problem = "";
      draw(entry);
    }
    return true;
  }

  return {
    adopt, render, redraw, act, hideBar, sourceMap,
    bar: `<div id="exact-bar" class="exact-bar" role="toolbar" aria-label="所选文字" hidden>
      ${button("划线", "exact-mark")}${button("写笔记", "exact-write")}</div>`,
    available: reader => Boolean(entryOf(reader)), toggle: reader => showToggle(entryOf(reader)),
    list: reader => { const entry = entryOf(reader); return entry ? ordered(current(entry)).map(([, { quote, note }]) => ({ quote: quote ?? "", note: note ?? "" })) : null; },
    version: reader => entryOf(reader)?.version,
    // Another change of the personal state went through and moved the shared number on.
    advance(reader, from, to) {
      const entry = entryOf(reader);
      if (entry?.version === from) entry.version = to;
    },
    idle: reader => entryOf(reader)?.running,
    resting: reader => { const entry = entryOf(reader); return !entry || !entry.running && !entry.ops.length && !entry.editing; },
    unsaved: key => key === undefined ? [...entries.values()].some(keeps) : entries.has(key) && keeps(entries.get(key)),
    closed(reader) {
      hideBar();
      const entry = entries.get(reader.key);
      if (entry && !entry.running && !keeps(entry)) entries.delete(reader.key);
    },
    forget: key => key === undefined ? entries.clear() : entries.delete(key)
  };
};
