// Plain words as Markdown that shows exactly these words. Formulas stay formulas, and addresses become links that end where
// the address does. The reader looks for comments, code, double brackets, notes and highlights before Markdown does,
// so the signs of those are entities.
globalThis.plainMarkdown = text => {
  const signs = { "&": "&amp;", "[": "&#91;", "](": "]&#40;", "<": "&lt;", "`": "&#96;", "==": "&#61;&#61;", "~~": "\\~\\~" };
  return text.replace(/(https?:\/\/(?:[^\s<>"'()\u3000-\u9fff\uff00-\uffef]|\([^\s<>"'()\u3000-\u9fff\uff00-\uffef]*\))*(?:[^\s<>"'()\u3000-\u9fff\uff00-\uffef.,;:!?*~\]]|\([^\s<>"'()\u3000-\u9fff\uff00-\uffef]*\)))|((?<!\w)www\.(?:[^\s<>"'()\u3000-\u9fff\uff00-\uffef]|\([^\s<>"'()\u3000-\u9fff\uff00-\uffef]*\))*[^\s<>"'()\u3000-\u9fff\uff00-\uffef.,;:!?*~\]]|\$\$.+?\$\$|(?<![\\$\d])\$(?![\s$])[^$\n]+?(?<!\s)\$(?![\d$])|\\\(.+?\\\)|\\\[.+?\\\])|&(?=#?\w+;)|\[(?=[[^])|\]\(|==|~~|[\\<|`*_]/gi,
    (sign, address, kept) => address ? `<${address}>` : kept ?? signs[sign] ?? `\\${sign}`)
    .replace(/^(\[[^\]]+\]):/, "$1\\:").replace(/^(\d+)([.)])(?=\s|$)/, "$1\\$2").replace(/^(#{1,6}(?:\s|$)|>|~|[-+](?=\s|$)|=+$|-{2,}$)/, "\\$1");
};

// Takes the text out of a PDF in this browser. The file itself is never sent anywhere.
globalThis.createPdfText = ({ load = again => import("/pdf.mjs" + again), maps = () => fetch("/pdf-maps.json", { signal: AbortSignal.timeout(60_000) }).then(reply => { if (!reply.ok) throw new Error("no tables"); return reply.json(); }) } = {}) => {
  const mostPages = 500;
  // As for other texts, so that the article can still be edited and exported.
  const mostText = 2 * 1024 * 1024 - 4096;
  // For the whole file. Nothing else can be done on the page meanwhile.
  const mostSeconds = 180;
  let library = null, tables = null, missed = false, tries = 0;
  const size = text => new TextEncoder().encode(text).length;

  // A connection that hangs must not hold the page forever.
  function within(seconds, promise) {
    let timer;
    return Promise.race([promise, new Promise((_, reject) => { timer = setTimeout(() => reject(new Error("timeout")), seconds * 1000); })])
      .finally(() => clearTimeout(timer));
  }

  // Loaded only when somebody picks a PDF. A browser remembers a module that failed, so another try needs another address.
  const again = () => tries ? `?${tries}` : "";
  const forget = () => { library = null; tries++; };
  async function reader() {
    library ??= within(60, load(again())).catch(error => { forget(); throw error; });
    const pdf = await library;
    pdf.GlobalWorkerOptions.workerSrc = "/pdf-worker.mjs" + again();
    return pdf;
  }
  class Tables {
    async fetch({ filename }) {
      // Fonts are asked for here too, but only their pictures would need them.
      if (!filename.endsWith(".bcmap")) throw new Error("not needed");
      // Without its table a font silently gives no text, so a failure is remembered.
      tables ??= maps().catch(error => { tables = null; missed = true; throw error; });
      const found = (await tables).maps[filename.replace(/\.bcmap$/, "")];
      if (!found) throw new Error("unknown table");
      return Uint8Array.from(atob(found), letter => letter.charCodeAt(0));
    }
  }

  const chinese = /[\u2e80-\u30ff\u3400-\u9fff\uf900-\ufaff\uff00-\uffef]/;
  function join(text, next) {
    // An address goes on with its hyphen. Other words divided at the end of a line become whole again.
    if (/(?:https?:\/\/|www\.)\S*-$/i.test(text)) return text + next;
    if (/\p{Ll}[-\u00ad\u2010]$/u.test(text) && /^\p{Ll}/u.test(next)) return text.slice(0, -1) + next;
    // Chinese needs no space between lines.
    return text + (chinese.test(text.at(-1)) || chinese.test(next[0]) ? "" : " ") + next;
  }

  const listed = /^(?:[•·▪◦●○■*–—-]|\d{1,3}(?:[.)](?!\d)|、)|[(（]?[一二三四五六七八九十]{1,3}[)）、.])\s*\S/;

  // A PDF knows lines and places only. Lines that follow closely and are full belong to one paragraph.
  function paragraphs(items) {
    const lines = [];
    let line = null;
    for (const { str = "", transform, width = 0, height = 0, hasEOL } of items) {
      if (str.trim()) {
        // On a turned page the text still runs along its own line.
        const [a, b, , , x, y] = transform, length = Math.hypot(a, b) || 1;
        const left = (a * x + b * y) / length, bottom = (a * y - b * x) / length;
        line ??= { text: "", left, right: left, bottom, height: 0, parted: false };
        // Words are often placed one by one, without the space between them.
        const gap = line.text ? Math.max(left - line.right, line.left - left - width) : 0, letter = height || line.height;
        const apart = !/\s$/.test(line.text) && !/^\s/.test(str) && gap > .2 * letter;
        // Cells of a table stand far apart.
        line.parted ||= gap > 2 * letter;
        line.text += (apart ? " " : "") + str;
        line.left = Math.min(line.left, left);
        line.right = Math.max(line.right, left + width);
        line.height = Math.max(line.height, height);
      } else if (line && str) line.text += " ";
      if (hasEOL && line) { lines.push(line); line = null; }
    }
    if (line) lines.push(line);
    const widths = lines.map(({ left, right }) => right - left).sort((a, b) => a - b);
    const full = .8 * (widths[Math.floor(widths.length * .8)] ?? 0);
    const found = [];
    let last = null;
    for (const line of lines) {
      // Faulty files have control characters and halves of letters in the text, which no article may contain.
      const text = line.text.replace(/[\p{Cc}\p{Cs}\p{Co}\s]+/gu, " ").replace(/\u00ad(?!$)/g, "").trim();
      if (!text) continue;
      const gap = last ? last.bottom - line.bottom : 0;
      const same = last && !(line.parted && last.parted) && !listed.test(text) && Math.abs(last.height - line.height) < .15 * last.height && last.right - last.left >= full &&
        // The text goes on at the top of the next column only in the middle of a sentence.
        (gap >= 0 ? gap < 1.9 * last.height : !/[.!?:。！？：]["”’)）]?$/.test(found.at(-1)));
      if (same) found[found.length - 1] = join(found.at(-1), text);
      else found.push(text);
      last = line;
    }
    return found.map(text => plainMarkdown(text.replace(/\u00ad$/, "")));
  }

  // Old Chinese tools write a title in an encoding that no one can tell, which gives rows of accented letters.
  const garbled = /[\u00a1-\u00ff]{4}/;
  const nameless = /^(?:\(?(?:anonymous|unspecified)\)?$|untitled|无标题|microsoft word|powerpoint|幻灯片|slide \d|.*\.(?:docx?|pptx?|xlsx?|pdf|dvi|tex|indd|qxd|wps))/i;

  // Gives { title, body, pages, read }. Throws an error with a message for the person as `reason`.
  return async function read(bytes, progress = () => {}, stopped = () => false) {
    const refuse = reason => Object.assign(new Error(reason), { reason });
    let pdf;
    missed = false;
    try { pdf = await reader(); }
    catch { throw refuse("没能载入读取 PDF 的部分，请检查网络后重试。"); }
    const task = pdf.getDocument({ data: bytes, BinaryDataFactory: Tables, cMapUrl: "maps/", cMapPacked: true, useWorkerFetch: false,
      disableFontFace: true, useSystemFonts: false, enableXfa: false, stopAtErrors: false, verbosity: 0 });
    // Asking for a password would wait forever.
    try {
      const file = await within(120, task.promise);
      const parts = [];
      const begun = Date.now();
      let filled = 0, page = 0, empty = 0;
      while (page < Math.min(file.numPages, mostPages)) {
        if (stopped()) return null;
        if (Date.now() - begun > mostSeconds * 1000) throw new Error("timeout");
        const place = await within(60, file.getPage(++page));
        const text = paragraphs((await within(60, place.getTextContent())).items).join("\n\n");
        place.cleanup();
        if (missed) throw refuse("没能载入这份 PDF 要用的字符表，请检查网络后重试。");
        if (!text) empty++;
        else {
          const part = `## 第 ${page} 页\n\n${text}`;
          filled += size(part) + 2;
          if (filled > mostText) { page--; break; }
          parts.push(part);
        }
        progress(page, file.numPages);
      }
      if (!parts.length && filled) throw refuse("这份 PDF 一页里的文字太多，超过了 2 MB。");
      if (!parts.length) throw refuse("这份 PDF 没有文字层，可能是扫描件，没有可以导入的文字。");
      const { info } = await file.getMetadata().catch(() => ({ info: null }));
      const named = String(info?.Title ?? "").replace(/[\p{Cc}\p{Cf}\s]+/gu, " ").trim();
      return { title: (chinese.test(named) ? named.length > 1 : named.length > 3) && !nameless.test(named) && !garbled.test(named) ? named : "", body: parts.join("\n\n") + "\n", pages: file.numPages, read: page, empty };
    } catch (error) {
      if (error.reason) throw error;
      if (/fake worker/i.test(error.message)) {
        forget();
        throw refuse("没能载入读取 PDF 的部分，请检查网络后重试。");
      }
      if (error.message === "timeout") throw refuse("读取这份 PDF 用的时间太长，已停止。");
      throw refuse(error.name === "PasswordException" ? "这份 PDF 有密码，请先去掉密码再导入。" : "无法读取这份 PDF，文件可能已损坏。");
    } finally {
      task.destroy();
    }
  };
};
