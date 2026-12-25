"use strict";
// Shows stored Markdown paragraph by paragraph. Marks, notes, quotes and progress count the stored paragraphs,
// so every paragraph is rendered on its own and keeps its number.
globalThis.createReaderText = () => {
  const languages = [["zh", "中文"], ["en", "英文"], ["both", "双语"]];
  const fonts = {
    song: ["宋体", '"Songti SC", STSong, "Noto Serif CJK SC", "Source Han Serif SC", SimSun, serif'],
    hei: ["苹方（黑体）", '-apple-system, "PingFang SC", "Microsoft YaHei", "Noto Sans CJK SC", sans-serif'],
    kai: ["楷体", '"LXGW WenKai", "霞鹜文楷", "Kaiti SC", STKaiti, KaiTi, serif']
  };
  // The ranges and defaults of the Mac reader, except that the Web starts with PingFang and shows both languages.
  const ranges = { size: [14, 32, 1, 19], line: [1.35, 2.5, .01, 1.88], width: [480, 1000, 2, 840] };
  const choices = {
    body: [Object.entries(fonts).map(([key, [name]]) => [key, name]), "hei"],
    heading: [Object.entries(fonts).map(([key, [name]]) => [key, name]), "hei"],
    scale: [[["0.85", "小"], ["1", "标准"], ["1.2", "大"]], "1"],
    gap: [[["0.55", "小"], ["1", "标准"], ["1.55", "大"]], "1"],
    align: [[["start", "左对齐"], ["justify", "两端对齐"]], "start"],
    language: [languages, "both"],
    // The column with the contents and the notes beside the text.
    side: [[["on", "显示"], ["off", "收起"]], "on"]
  };

  const defaults = () => ({
    ...Object.fromEntries(Object.entries(ranges).map(([key, range]) => [key, range[3]])),
    ...Object.fromEntries(Object.entries(choices).map(([key, [, value]]) => [key, value]))
  });

  function checked(key, value) {
    if (ranges[key]) {
      const [low, high] = ranges[key], number = Number(value);
      return Number.isFinite(number) ? Math.min(high, Math.max(low, number)) : undefined;
    }
    return choices[key]?.[0].some(([id]) => id === value) ? value : undefined;
  }

  // Display preferences only. Nothing about the documents or the account is kept in the browser.
  const storageKey = "spark.reading";
  function load() {
    const settings = defaults();
    try {
      const saved = JSON.parse(globalThis.localStorage.getItem(storageKey)) ?? {};
      // All settings are kept together. This was the width before, so nobody chose it.
      if (!saved.version && saved.width === 666) delete saved.width;
      for (const key of Object.keys(settings)) if (Object.hasOwn(saved, key)) settings[key] = checked(key, saved[key]) ?? settings[key];
    } catch { /* No storage: the settings last as long as the page. */ }
    return settings;
  }
  function save(settings) {
    try { globalThis.localStorage.setItem(storageKey, JSON.stringify({ ...settings, version: 2 })); } catch { /* See load. */ }
  }

  function apply(settings, style) {
    for (const [name, value] of Object.entries({
      size: settings.size + "px", line: settings.line, width: settings.width + "px", scale: settings.scale,
      gap: settings.gap + "em", align: settings.align, body: fonts[settings.body][1], heading: fonts[settings.heading][1]
    })) style.setProperty("--reader-" + name, String(value));
  }

  const fence = /^ {0,3}(`{3,}|~{3,})(.*)$/;
  const definition = /^ {0,3}\[(?!\^)((?:[^\[\]\n\\]|\\.)+)\]:[ \t]*\S.*$/;
  const footnote = /^ {0,3}\[\^([^\]\s]+)\]:/;
  const label = text => text.trim().replace(/\s+/g, " ").toLowerCase();

  // What a paragraph needs from the rest of the document: open code blocks and comments, link addresses and footnotes.
  function survey(paragraphs) {
    const links = new Map(), notes = new Map(), blocks = [];
    let open = "", comment = false;
    paragraphs.forEach((whole, index) => {
      const before = open, commented = comment, end = comment ? whole.indexOf("-->") : 0;
      if (end < 0) return blocks.push(["", "", true, true]);
      const text = comment ? whole.slice(end + 3) : whole;
      let plain = "";
      for (const line of text.split("\n")) {
        const [, marker, info] = fence.exec(line) ?? [];
        if (open) {
          if (marker && marker[0] === open[0] && marker.length >= open.length && !info.trim()) open = "";
          continue;
        }
        if (marker && !(marker[0] === "`" && info.includes("`"))) { open = marker; continue; }
        plain += line.replace(/(`+)[^\n]*?\1/g, "") + "\n";
        const link = definition.exec(line);
        if (link && !links.has(label(link[1]))) links.set(label(link[1]), line);
        const note = footnote.exec(line);
        if (note && !notes.has(note[1])) notes.set(note[1], index);
      }
      const start = plain.lastIndexOf("<!--");
      // A comment that never ends is ordinary text.
      comment = !open && start >= 0 && !plain.includes("-->", start) && paragraphs.slice(index + 1).some(later => later.includes("-->"));
      blocks.push([before, open, commented, comment]);
    });
    return { links, notes, blocks };
  }

  // Code first. The others would be damaged by Markdown, or mean something only in Spark or Obsidian.
  const special = new RegExp([
    /(^ {0,3}(`{3,}|~{3,})[^\n]*\n(?:[\s\S]*?\n)?^ {0,3}\2[`~]*[ \t]*$|(?<!`)(`+)(?!`)[^\n]*?(?<!`)\3(?!`))/,
    /(<!--[\s\S]*?-->)/,
    /(\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([^\n]+?\\\)|(?<![\\$\d])\$(?!\s|\$)[^$\n]+?(?<!\s)\$(?![\d$]))/,
    /(!?\[\[[^\]\n]+\]\])/,
    /(?<!=)==([^=\n](?:=?[^=\n])*)==(?!=)/,
    /\[\^([^\]\s]+)\]/,
    // One tilde is a range such as 3~5, not deleted text.
    /((?<![~\\])~(?!~))/
  ].map(part => part.source).join("|"), "gm");

  const make = (tag, className, text) => {
    const element = document.createElement(tag);
    if (className) element.className = className;
    if (text !== undefined) element.textContent = text;
    return element;
  };

  function external(address, text) {
    const link = make("a", "", text);
    link.setAttribute("href", address);
    link.setAttribute("target", "_blank");
    link.setAttribute("rel", "noopener noreferrer");
    link.setAttribute("referrerpolicy", "no-referrer");
    return link;
  }
  const web = address => /^https?:\/\//i.test(address ?? "");

  function walk(node, visit) {
    for (const child of [...node.childNodes]) {
      if (child.nodeType === 3) visit(child);
      else walk(child, visit);
    }
  }

  let serial = 0;
  function build(source, { notes, picture }) {
    const tokens = [];
    let prefix;
    do prefix = `SPK${++serial}T`; while (source.includes(prefix));
    const keep = (type, value, raw) => `${prefix}${tokens.push({ type, value, raw }) - 1}Z`;
    const text = source.replace(special, (raw, code, _fence, _tick, comment, math, wiki, mark, note, tilde) =>
      code ? raw : comment ? "" : math ? keep("text", raw, raw) : wiki ? keep("wiki", wiki, raw) :
      mark ? keep("mark", mark, raw) : note ? keep("note", note, raw) : tilde ? keep("text", raw, raw) : raw);
    const pattern = new RegExp(prefix + "(\\d+)Z", "g");
    const restore = value => value.replace(pattern, (_, index) => tokens[index].raw);
    // A template does not load pictures while its content is being changed.
    const root = document.createElement("template");
    root.innerHTML = window.markdown(text);
    const content = root.content;
    for (const element of content.querySelectorAll("[href],[src],[alt],[title]")) {
      for (const name of ["href", "src", "alt", "title"]) {
        if (element.hasAttribute(name)) element.setAttribute(name, restore(element.getAttribute(name)));
      }
    }
    // Before the wiki embeds below add pictures that already have their final address.
    for (const image of content.querySelectorAll("img")) image.replaceWith(picture(image.getAttribute("src") ?? "", image.getAttribute("alt") ?? ""));
    walk(content, node => {
      if (!node.data.includes(prefix)) return;
      const parts = document.createDocumentFragment();
      let last = 0;
      for (const match of node.data.matchAll(pattern)) {
        parts.append(node.data.slice(last, match.index));
        last = match.index + match[0].length;
        const { type, value, raw } = tokens[match[1]];
        if (type === "mark") {
          const inner = build(value, { notes, picture });
          const only = inner.childNodes.length === 1 && inner.firstChild.nodeName === "P" ? inner.firstChild : null;
          const mark = make("mark", "", only ? undefined : value);
          if (only) mark.append(...only.childNodes);
          parts.append(mark);
        } else if (type === "wiki") {
          const [target, name] = value.replace(/^!?\[\[|\]\]$/g, "").split("|");
          parts.append(value.startsWith("!") ? picture(target, name || target) : name || target);
        } else if (type === "note") {
          // A definition starts its line and is followed by a colon.
          const defines = notes.has(value) && /(?:^|\n)$/.test(node.data.slice(0, match.index)) && node.data[last] === ":";
          const shown = value.replace(/^note-/, "");
          if (defines) parts.append(make("span", "reader-note-label", shown));
          else {
            const mark = make("sup", "", notes.has(value) ? undefined : raw);
            if (notes.has(value)) {
              const jump = make("button", "", shown);
              for (const [key, entry] of [["type", "button"], ["data-action", "reader-footnote"], ["data-value", notes.get(value)], ["aria-label", `查看注释 ${shown}`]]) {
                jump.setAttribute(key, String(entry));
              }
              mark.append(jump);
            }
            parts.append(mark);
          }
          if (defines) last++;
        } else parts.append(raw);
      }
      parts.append(node.data.slice(last));
      node.replaceWith(parts);
    });
    for (const link of content.querySelectorAll("a")) {
      const address = link.getAttribute("href");
      // Notes and attachments of the library have no address in the browser.
      if (web(address)) {
        const safe = external(address);
        safe.append(...link.childNodes);
        link.replaceWith(safe);
      } else link.replaceWith(...link.childNodes);
    }
    return content;
  }

  // `outline.indented` holds the paragraphs with the spaces they start with, which only matter inside a code block.
  const written = (paragraphs, index, outline) => (outline.blocks[index][0] && outline.indented || paragraphs)[index];

  // `pictures` maps the names of the loaded attachments to their addresses.
  function html(paragraphs, index, outline, pictures) {
    return markup(written(paragraphs, index, outline), index, outline, pictures);
  }

  function markup(source, index, outline, pictures) {
    const picture = (address, alt) => {
      if (web(address)) return external(address, `［图片：${alt || "外部图片"}，在新标签页打开］`);
      let name = address.replace(/^attachments\//, "");
      try { name = decodeURIComponent(name); } catch { /* Not an encoded name. */ }
      const loaded = pictures?.get(name);
      if (!loaded) return document.createTextNode(`［图片：${name}］`);
      const image = make("img");
      image.setAttribute("src", loaded);
      image.setAttribute("alt", alt || name);
      return image;
    };
    const [before, after, commented, comment] = outline.blocks[index];
    if (commented) source = "<!--" + source;
    if (comment) source += "-->";
    if (before) source = before + "\n" + source;
    if (after) source += "\n" + after;
    const needed = outline.links.size && source.includes("[") ? [...outline.links].filter(([name]) => label(source).includes(`[${name}]`)).map(([, line]) => line) : [];
    if (needed.length) source += "\n\n" + needed.join("\n");
    const box = make("div");
    box.append(build(source, { notes: outline.notes, picture }));
    return box.innerHTML.trim();
  }

  // The words of a source as the screen shows them.
  function text(source, index, outline, pictures) {
    const box = document.createElement("template");
    box.innerHTML = markup(source, index, outline, pictures);
    return Array.from(box.content.childNodes, node => node.textContent).join("");
  }

  // The rules of the Mac reader (translations in reader.js): an English block followed by its Chinese quote is a pair.
  const han = /\p{Script=Han}/u;
  const technical = text => text.trim().replace(/^the\s+/i, "").replace(/,\s*~\s*/g, ",").replace(/\s/g, "");
  function pairs(blocks, episode) {
    const is = (element, names) => names.split(",").includes(element.nodeName.toLowerCase());
    const title = element => is(element, "h2") ? element.textContent.trim() : "";
    const speech = episode || blocks.some(block => /^(演讲稿|整理稿)$/.test(title(block)));
    const start = blocks.findIndex(block => (speech ? /^(演讲稿|整理稿|正文)$/ : /^(原文|正文)$/).test(title(block)));
    const found = [];
    let total = 0, count = 0;
    for (let i = start + 1; i < blocks.length; i++) {
      const original = blocks[i];
      if (is(original, "h2") && (title(blocks[start] ?? original) === "原文" || /^(读后感|参考文献|注释|相关链接)$/.test(title(original)))) break;
      if (!is(original, "p,ol,ul,blockquote,h1,h2,h3,h4,h5,h6")) continue;
      // The Mac reader keeps footnotes apart from the text.
      if (original.querySelector(".reader-note-label")) continue;
      // A blank line between two items splits one list into several blocks.
      const group = [original];
      while (is(original, "ol,ul") && blocks[i + 1]?.nodeName === original.nodeName) group.push(blocks[++i]);
      const written = group.map(block => block.textContent.trim()).join("\n");
      const text = speech ? written.replace(/^[^:：\n]{1,50}[:：]\s*(?=\S)/, "") : written;
      if (!text || text === "阅读原文" || !/[a-zA-Z]/.test(text) || (text.match(/\p{Script=Han}/gu) ?? []).length * 5 > text.length) continue;
      if (is(original, "p,ol,ul")) total++;
      const next = blocks[i + 1];
      if (!next || !is(next, "blockquote")) continue;
      if (!han.test(next.textContent) && technical(text) !== technical(next.textContent)) continue;
      for (const block of group) found.push([block, next]);
      count++;
      i++;
    }
    if (!found.some(([, translated]) => han.test(translated.textContent))) return [];
    if (!speech && (count === 1 ? start < 0 || total !== 1 : count < total * .3)) return [];
    return found;
  }

  return { languages, ranges, choices, defaults, checked, load, save, apply, survey, written, html, text, pairs };
};
