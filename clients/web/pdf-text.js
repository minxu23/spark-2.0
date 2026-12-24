// Takes the text out of a PDF in this browser. The file itself is never sent anywhere.
globalThis.createPdfText = ({ load = () => import("/pdf.mjs"), maps = () => fetch("/pdf-maps.json").then(reply => reply.json()) } = {}) => {
  const mostPages = 500, mostText = 4_000_000;
  let library = null, tables = null;

  // Loaded only when somebody picks a PDF. A failed try must not stand in the way of the next one.
  async function reader() {
    library ??= load().catch(error => { library = null; throw error; });
    const pdf = await library;
    pdf.GlobalWorkerOptions.workerSrc = "/pdf-worker.mjs";
    return pdf;
  }
  class Tables {
    async fetch({ filename }) {
      tables ??= maps().catch(error => { tables = null; throw error; });
      const found = (await tables).maps[filename.replace(/\.bcmap$/, "")];
      if (!found) throw new Error("unknown table");
      return Uint8Array.from(atob(found), letter => letter.charCodeAt(0));
    }
  }

  const chinese = /[\u2e80-\u30ff\u3400-\u9fff\uf900-\ufaff\uff00-\uffef]/;
  function join(text, next) {
    // A word divided at the end of a line becomes whole again. Chinese needs no space between lines.
    if (/\p{Ll}-$/u.test(text) && /^\p{Ll}/u.test(next)) return text.slice(0, -1) + next;
    return text + (chinese.test(text.at(-1)) || chinese.test(next[0]) ? "" : " ") + next;
  }

  // A PDF knows lines and places only. Lines that follow closely and are full belong to one paragraph.
  function paragraphs(items) {
    const lines = [];
    let line = null;
    for (const { str = "", transform, width = 0, height = 0, hasEOL } of items) {
      if (str.trim()) {
        const [, , , , left, bottom] = transform;
        line ??= { text: "", left, right: left, bottom, height: 0 };
        // Words are often placed one by one, without the space between them.
        const apart = line.text && !/\s$/.test(line.text) && !/^\s/.test(str) && left - line.right > .2 * (height || line.height);
        line.text += (apart ? " " : "") + str;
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
      const text = line.text.replace(/\s+/g, " ").trim();
      if (!text) continue;
      const gap = last ? last.bottom - line.bottom : 0;
      const same = last && Math.abs(last.height - line.height) < .15 * last.height && last.right - last.left >= full &&
        // The text goes on at the top of the next column only in the middle of a sentence.
        (gap >= 0 ? gap < 1.9 * last.height : !/[.!?:。！？：]["”’)）]?$/.test(found.at(-1)));
      if (same) found[found.length - 1] = join(found.at(-1), text);
      else found.push(text);
      last = line;
    }
    // Nothing in the text is meant as Markdown. An escaped bracket would start a formula, so brackets stay.
    return found.map(text => text.replace(/[\\<|`*_]/g, "\\$&").replace(/^(#{1,6}\s|>|~~~|[-+]\s|={3,}$|-{3,}$)/, "\\$1"));
  }

  const nameless = /^(?:untitled|无标题|microsoft word|powerpoint|幻灯片|slide \d|.*\.(?:docx?|pptx?|xlsx?|pdf|dvi|tex|indd|qxd|wps))/i;

  // Gives { title, body, pages, read }. Throws an error with a message for the person as `reason`.
  return async function read(bytes, progress = () => {}, stopped = () => false) {
    const refuse = reason => Object.assign(new Error(reason), { reason });
    let pdf;
    try { pdf = await reader(); }
    catch { throw refuse("没能载入读取 PDF 的部分，请检查网络后重试。"); }
    const task = pdf.getDocument({ data: bytes, BinaryDataFactory: Tables, cMapUrl: "maps/", cMapPacked: true, useWorkerFetch: false,
      disableFontFace: true, useSystemFonts: false, enableXfa: false, stopAtErrors: false, verbosity: 0 });
    // Asking for a password would wait forever.
    try {
      const file = await task.promise;
      const parts = [];
      let size = 0, page = 0, empty = 0;
      while (page < Math.min(file.numPages, mostPages)) {
        if (stopped()) return null;
        const place = await file.getPage(++page);
        const text = paragraphs((await place.getTextContent()).items).join("\n\n");
        place.cleanup();
        if (!text) empty++;
        else if (size + text.length > mostText) { page--; break; }
        else { parts.push(`## 第 ${page} 页\n\n${text}`); size += text.length; }
        progress(page, file.numPages);
      }
      if (!parts.length) throw refuse("这份 PDF 没有文字层，可能是扫描件，没有可以导入的文字。");
      const { info } = await file.getMetadata().catch(() => ({ info: null }));
      const named = String(info?.Title ?? "").replace(/[\p{Cc}\p{Cf}\s]+/gu, " ").trim();
      return { title: named.length > 3 && !nameless.test(named) ? named : "", body: parts.join("\n\n") + "\n", pages: file.numPages, read: page, empty };
    } catch (error) {
      if (error.reason) throw error;
      throw refuse(error.name === "PasswordException" ? "这份 PDF 有密码，请先去掉密码再导入。" : "无法读取这份 PDF，文件可能已损坏。");
    } finally {
      task.destroy();
    }
  };
};
