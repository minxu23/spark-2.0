#!/usr/bin/env python3
"""Read-only inventory. Writes anonymous JSON to stdout. Redirect outside the vault.
Optional --pdf-text uses the locally installed pypdf. No network or vault writes.
Link results are file-level checks, not a reason to delete or move a note.
"""
import argparse
from collections import Counter, defaultdict
import csv
import hashlib
import io
import json
import logging
import os
import posixpath
import re
import stat
import sys
import unicodedata
from urllib.parse import unquote, parse_qs, quote, urlencode

EXCLUDED = {"保险箱", "回收站", "废纸篓"}
HIDDEN = getattr(stat, "UF_HIDDEN", 0x8000) | getattr(stat, "SF_DATALESS", 0x40000000)
MD = (".md", ".markdown")
FRONT = re.compile(r"\A---[ \t]*\n(.*?)\n(?:---|\.\.\.)[ \t]*(?:\n|\Z)", re.S)
WIKI = re.compile(r"!?\[\[([^\]\n]+)\]\]")
LINK = re.compile(r"!?\[[^\]\n]*\]\((<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)")
FENCE = re.compile(r"(?ms)^[ \t]*(\x60{3,}|~{3,})[^\n]*\n.*?^[ \t]*\1[ \t]*(?:\n|$)")
META = re.compile(r"^([A-Za-z_][\w-]*):[ \t]*(.*)$", re.M)
CONTROL = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f]")
HEADING = re.compile(r"^#{1,6}[ \t]+(.+?)\s*$", re.M)


def normalized(value):
    return unicodedata.normalize("NFC", value)


def key(value):
    return hashlib.sha256(normalized(value).encode()).hexdigest()[:20]


def excluded(name):
    return name.startswith(".") or normalized(name) in EXCLUDED


def regular(info):
    return stat.S_ISREG(info.st_mode) and not getattr(info, "st_flags", 0) & HIDDEN


def read_at(root, name, before, limit):
    fd = os.open(name, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW, dir_fd=root)
    with os.fdopen(fd, "rb") as stream:
        opened = os.fstat(fd)
        if not regular(opened) or not os.path.samestat(before, opened):
            return None
        buf = stream.read(limit + 1)
        end = os.fstat(fd)
        if (len(buf) != before.st_size or len(buf) != end.st_size
                or end.st_mtime_ns != before.st_mtime_ns or len(buf) > limit):
            return None
        return buf


def paper_fields(path, text, fields, body):
    if posixpath.dirname(path) not in ("Spark/论文", "论文") or not fields.get("pdf"):
        return {}
    pdf = normalized(fields["pdf"].strip(" '\""))
    if pdf.startswith("attachments/"):
        pdf = posixpath.join(posixpath.dirname(path), pdf)
    headings = re.split(r"(?m)^## 正文[ \t]*$", body, maxsplit=1)
    article = re.split(r"(?m)^## 追问[ \t]*$|^\[阅读原文\]", headings[-1], maxsplit=1)[0]
    pages = re.findall(r"(?m)^## 第 ?[0-9]+ ?页[ \t]*$", body)
    return dict(paper=dict(pdf=key(pdf), guide=bool(re.search(
        r"(?m)^## (?:摘要|导读|原文摘要)[ \t]*$", headings[0])),
        body=bool(len(headings) == 2 and article.strip()) or bool(pages),
        pages=len(pages), noText="未识别到文本层，请阅读 PDF 原件。" in text))


def inspect_note(data, path=""):
    try:
        text = data.decode("utf-8-sig").replace("\r\n", "\n")
    except UnicodeDecodeError:
        return {"status": "encoding"}, ""
    controls = len(CONTROL.findall(text))
    front = FRONT.match(text)
    body = text[front.end():].strip() if front else text.strip()
    fields = dict(META.findall(front[1])) if front else {}
    paper = paper_fields(path, text, fields, body)
    if "\0" in text:
        return {"status": "nul", "controls": controls, **paper}, ""
    identity = fields.get("spark_id", "").strip(" '\"")
    row = dict(status="ok" if body else "empty", chars=len(body), digest=key(body) if body else None,
               spark=key(identity) if identity else None,
               front=bool(front), openFront=not front and text.startswith("---\n"),
               alias="aliases" in fields, tags="tags" in fields,
               replacement="\ufffd" in text, controls=controls, title="title" in fields,
               source=bool(re.search(r"https?://", text)), dated=bool(
                   {"date", "published_at", "published", "clipped_at", "created_at"} & fields.keys()))
    return {**row, **paper}, body


def group(path):
    parts = path.split("/")
    if parts[0] == "Spark" and len(parts) >= 3 and parts[1] in {
            "播客", "会议", "剪藏", "论文", "信息", "报告", "笔记", "信息跟进"}:
        return "/".join(parts[:2])
    if parts[0] in {"Podcast", "高价值论文", "高价值文章", "Spark", "PPT"}:
        return parts[0]
    return "其他"


def resolve(source, link, paths, by_name, wiki):
    base = link.partition("#")[0]
    raw = normalized(unquote(base.strip()))
    if not raw:
        return "self" if "#" in link else "placeholder", None
    if raw.startswith(("//", "~")) or "://" in raw or re.match(r"^\w+:", raw):
        return "external", None
    raw = raw.lstrip("/")
    candidates = [raw] if raw.lower().endswith(MD) else [raw, raw + ".md", raw + ".markdown"]
    local = posixpath.dirname(source)
    exact = set()
    for item in candidates:
        for folder in ("", local):
            candidate = posixpath.normpath(posixpath.join(folder, item))
            if candidate in paths:
                exact.add(candidate)
    if not exact and wiki:
        for item in candidates:
            for path in by_name.get(posixpath.basename(item), ()):
                if path == item or path.endswith("/" + item):
                    exact.add(path)
    if len(exact) == 1:
        return "resolved", next(iter(exact))
    return ("ambiguous" if exact else "unresolved"), None


def references(source, body, paths, by_name):
    counts, targets, samples = Counter(), set(), []
    cleaned = re.sub(r"\x60[^\x60\n]*\x60", "", FENCE.sub("", body))
    headings = Counter(normalized(h) for h in HEADING.findall(cleaned))
    for wiki, pattern in [(True, WIKI), (False, LINK)]:
        for match in pattern.finditer(cleaned):
            value = match[1].split("|", 1)[0].rstrip("\\ ") if wiki else match[1].strip("<> ")
            if value.startswith("obsidian://search?"):
                query = parse_qs(value.partition("?")[2]).get("query", [""])[0].strip()
                counts["search" if query else "badSearch"] += 1
                for fragment in re.findall(r'(?<!-)path:"([^"]+)"', query):
                    # Validate the folder fragment only, not the whole Obsidian query.
                    if not any(normalized(fragment) in p for p in paths if p.lower().endswith(MD)):
                        counts["missingSearchPath"] += 1
                continue
            status, dest = resolve(source, value, paths, by_name, wiki)
            if status == "external":
                continue
            counts[status] += 1
            if status == "self" and wiki and headings[normalized(unquote(value[1:]))] != 1:
                counts["checkHeading"] += 1
            if status == "unresolved" and re.search(r"\.(?:png|jpg|jpeg|gif|webp|pdf|svg)(#.*)?$", value, re.I):
                counts["checkAttachment"] += 1
            if dest:
                targets.add(key(dest))
            elif status in ("unresolved", "ambiguous"):
                samples.append([key(value), posixpath.splitext(value)[1].lower() in MD, wiki])
    return dict(counts), sorted(targets), samples


def audit(root, pdf_text=False, local_paths=None):
    if pdf_text:
        from pypdf import PdfReader
        logging.getLogger("pypdf").setLevel(logging.ERROR)
    root = os.path.abspath(root)
    if not os.path.isdir(root) or os.path.realpath(root) != root or getattr(
            os.lstat(root), "st_flags", 0) & HIDDEN or any(
            excluded(part) for part in root.split("/") if part):
        raise ValueError("Choose a regular vault root without symbolic links or protected folders")
    counts, files, by_name, notes = Counter(), {}, defaultdict(list), {}

    def failed(_):
        counts["directoryError"] += 1

    for folder, dirs, names, fd in os.fwalk(root, follow_symlinks=False, onerror=failed):
        for name in list(dirs):
            try:
                info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                if (not excluded(name) and stat.S_ISDIR(info.st_mode)
                        and not getattr(info, "st_flags", 0) & HIDDEN
                        and not name.lower().endswith((".app", ".bundle", ".framework", ".pkg"))):
                    continue
            except OSError:
                counts["directoryError"] += 1
            dirs.remove(name)
            counts["ignoredDirectories"] += 1
        for name in names:
            if excluded(name):
                continue
            row = None
            try:
                info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                if not regular(info):
                    counts["notRegularOrHidden"] += 1
                    continue
                path = normalized(os.path.relpath(os.path.join(folder, name), root))
                if path in files:
                    counts["normalizationConflict"] += 1
                    continue
                ext = posixpath.splitext(path)[1].lower()
                md = ext in MD
                kind = "md" if md else ext[1:] if ext in {
                    ".pdf", ".pptx", ".srt", ".vtt", ".txt", ".jpg", ".png", ".mp4"} else "other"
                counts[kind] += 1
                row = dict(id=key(path), area=group(path), size=info.st_size, kind=kind)
                files[path] = row
                if local_paths is not None:
                    local_paths[row["id"]] = path
                by_name[posixpath.basename(path)].append(path)
                if not md and not (kind == "pdf" and pdf_text):
                    continue
                limit = (8 if md else 64) * 1024 * 1024
                if info.st_size > limit:
                    row["status"] = "size"
                    continue
                buf = read_at(fd, name, info, limit)
                if buf is None:
                    row["status"] = "changed"
                    continue
                if md:
                    detail, body = inspect_note(buf, path)
                    row.update(detail)
                    row["indexName"] = name.lower() in ("index.md", "目录.md", "索引.md", "readme.md")
                    if "[" in body:
                        notes[path] = body
                else:
                    try:
                        doc = PdfReader(io.BytesIO(buf), strict=False)
                        sizes = [len((p.extract_text() or "").strip()) for p in doc.pages]
                        row.update(pages=len(sizes), withText=sum(x > 0 for x in sizes), status="readable")
                    except Exception:
                        row["status"] = "unreadable"
            except OSError:
                counts["readError"] += 1
                if row is not None:
                    row["status"] = "readError"
    pdfs = {row["id"] for row in files.values() if row["kind"] == "pdf"}
    for row in files.values():
        if "paper" in row:
            row["paper"]["linked"] = row["paper"]["pdf"] in pdfs
    for path, body in notes.items():
        row = files[path]
        links, targets, issues = references(path, body, files, by_name)
        row["links"] = links
        if issues:
            row["suspects"] = issues
        if path == "index.md":
            row["targets"] = targets
    return dict(schema=1, counts=counts, index=files.get("index.md"),
                files=sorted(files.values(), key=lambda r: r["id"]))


def issues(result):
    """Findings to review, never an instruction to rewrite real notes."""
    digests = Counter(r.get("digest") for r in result["files"] if r.get("digest"))
    targets = set((result["index"] or {}).get("targets", []))
    for row in result["files"]:
        links = row.get("links", {})
        flags = {}
        if row.get("status") not in (None, "ok", "readable"):
            flags[row["status"]] = 1
        for name in ("controls", "replacement", "openFront"):
            if row.get(name):
                flags[name] = int(row[name])
        if digests[row.get("digest")] > 1:
            flags["sameBody"] = digests[row["digest"]]
        if "paper" in row:
            if not row["paper"]["linked"]:
                flags["checkOriginal"] = 1
            if not row["paper"]["body"] or row["paper"]["noText"]:
                flags["checkManuscript"] = 1
        for name in ("checkHeading", "unresolved", "ambiguous", "checkAttachment",
                     "badSearch", "missingSearchPath"):
            if links.get(name):
                flags[name] = links[name]
        if row.get("pages", 0) > row.get("withText", 0):
            flags["pageWithoutText"] = row["pages"] - row["withText"]
        if flags:
            yield row, flags, row["id"] in targets


def summary(result, previous=None):
    docs = [r for r in result["files"] if r["kind"] == "md"]
    links, flags = Counter(), Counter()
    for row in docs:
        links.update(row.get("links", {}))
    for _, findings, _ in issues(result):
        flags.update(findings.keys())
    home = result["index"] or {}
    targets = set(home.get("targets", []))
    papers = [r["paper"] for r in docs if "paper" in r]
    report = dict(counts=result["counts"], markdown=Counter(r["status"] for r in docs),
                  papers=dict(manuscripts=len(papers), linkedPDFs=len({p["pdf"] for p in papers if p["linked"]}),
                              withBody=sum(p["body"] and not p["noText"] for p in papers),
                              withGuide=sum(p["guide"] for p in papers),
                              rawReadIssue=sum(r["status"] != "ok" for r in docs if "paper" in r)),
                  home=dict(status=home.get("status", "missing"), links=home.get("links", {}),
                            uniqueTargets=len(targets), unreadableMarkdown=sum(
                              r["id"] in targets and r["status"] != "ok" for r in docs)),
                  linkOccurrences=links, filesToCheckByReason=flags)
    if previous is not None:
        def snapshot(x):
            return {r["id"]: r for r in x["files"] if r["kind"] == "md"}
        old, new = snapshot(previous), snapshot(result)
        report["change"] = dict(
            newPaths=len(new.keys() - old.keys()), missingPaths=len(old.keys() - new.keys()),
            bodyChanged=sum(new[k].get("digest") != old[k].get("digest") for k in old.keys() & new.keys()
                            if old[k]["status"] == new[k]["status"] == "ok"),
            becameUnreadable=sum(old[k]["status"] == "ok" and new[k]["status"] != "ok"
                                 for k in old.keys() & new.keys()))
    return report


def local_sheet(vault, result, paths):
    writer = csv.writer(sys.stdout)
    writer.writerow(["检查项", "数量", "首页直达", "区域", "本机编号", "在 Obsidian 打开来源"])
    names = {"nul": "含空字节", "controls": "异常控制字符", "replacement": "含替换字符",
             "checkOriginal": "论文附件路径待核", "checkManuscript": "论文正文待补",
             "unresolved": "未匹配的链接", "ambiguous": "同名多解", "checkHeading": "本页标题待核",
             "checkAttachment": "其中疑似附件", "pageWithoutText": "未提取到文字的页",
             "sameBody": "相同正文组大小", "size": "超过体检读取上限", "encoding": "编码待核",
             "empty": "空正文", "openFront": "疑似未闭合元数据"}
    for row, flags, direct in issues(result):
        url = "obsidian://open?" + urlencode({"vault": os.path.basename(os.path.abspath(vault)),
                                             "file": paths[row["id"]]}, quote_via=quote)
        for flag, n in flags.items():
            writer.writerow([names.get(flag, flag), n, "是" if direct else "", row["area"], row["id"], url])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("vault")
    parser.add_argument("--pdf-text", action="store_true")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--summary", action="store_true", help="print aggregate JSON instead of a snapshot")
    mode.add_argument("--local-csv", action="store_true", help="private review list with Obsidian links; keep local")
    parser.add_argument("--compare", help="compare a previous anonymous JSON snapshot with --summary")
    args = parser.parse_args()
    if args.compare and not args.summary:
        parser.error("--compare requires --summary")
    paths = {} if args.local_csv else None
    result = audit(args.vault, args.pdf_text, paths)
    if args.local_csv:
        local_sheet(args.vault, result, paths)
    elif args.summary:
        previous = None
        if args.compare:
            with open(args.compare, encoding="utf-8") as stream:
                previous = json.load(stream)
        print(json.dumps(summary(result, previous), ensure_ascii=False, indent=2))
    else:
        print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))

