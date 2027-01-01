"""Legacy source identity, V42 fields and lossless, section-level three-way merge."""

from __future__ import annotations

import json
import re
import unicodedata
import uuid
from dataclasses import dataclass
from datetime import date
from difflib import SequenceMatcher
from hashlib import sha256
from pathlib import PurePosixPath as Path
from urllib.parse import parse_qsl, urlencode, urlsplit

import yaml


def digest(value):
    return sha256(value.encode() if isinstance(value, str) else value).hexdigest()


def nfc(s):
    return unicodedata.normalize("NFC", str(s))


def pack(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"), default=str)


def stable_id(key):
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "spark-v2:native-library/" + nfc(key)))


def safe_name(name):
    name = re.sub(r'[\x00-\x1f|\\/:?*"<>#\[\]\^%()]', " ", name)
    return " ".join(name.split()).encode()[:190].decode(errors="ignore").strip(". ") or "无题"


def keytext(s):
    return re.sub(r"[\W_]", "", unicodedata.normalize("NFKC", str(s))).casefold()


def normalized_url(url):
    u = urlsplit(str(url))
    if u.scheme not in ("http", "https") or not u.hostname:
        return ""
    host = u.hostname.removeprefix("www.").removeprefix("m.")
    q = dict(parse_qsl(u.query))
    if host in ("youtube.com", "youtu.be"):
        v = q.get("v") or (
            u.path.strip("/").split("/")[-1]
            if host == "youtu.be" or u.path.startswith(("/shorts/", "/live/", "/embed/"))
            else ""
        )
        if re.fullmatch(r"[\w-]{11}", v):
            return "yt:" + v
    if host == "podcasts.apple.com" and q.get("i"):
        return "apple:" + q["i"]
    keys = sorted(
        (k, v)
        for k, v in q.items()
        if not k.startswith("utm_") and k not in ("si", "fbclid", "gclid")
    )
    return host + u.path.rstrip("/") + ("?" + urlencode(keys) if keys else "")


def aliases(h, body=""):
    """No naked URLs, show homepages or titles as sole identity."""
    keys = set()
    url = normalized_url(h.get("url", ""))
    if h.get("spark_id"):
        keys.add("id:" + str(h["spark_id"]))
    if h.get("video_id"):
        keys.add("yt:" + str(h["video_id"]))
    if url.startswith(("yt:", "apple:")):
        keys.add(url)
    if h.get("kind") == "论文":
        doi = str(h.get("doi") or (url[8:] if url.startswith("doi.org/") else "")).casefold()
        arxiv = str(h.get("arxiv") or (url[14:] if url.startswith("arxiv.org/abs/") else ""))
        if doi:
            keys.add("doi:" + doi.removeprefix("https://doi.org/"))
        if arxiv:
            keys.add("arxiv:" + re.sub(r"v\d+$", "", arxiv))
    title = keytext(h.get("title", ""))
    day = str(h.get("published", ""))[:10]
    if title and url:
        keys.add("web:" + digest(pack([url, title, day])))
    if h.get("kind") in ("播客", "会议") and day and title and h.get("source"):
        keys.add("episode:" + digest(pack([h["kind"], h["source"], title, day])))
    text = re.sub(r"\s+", " ", body.strip())
    if len(text) >= 180 and h.get("kind") not in ("播客", "会议"):
        keys.add("body:" + digest(text))
    return keys


def front(text):
    match = re.match(r"\A---[ \t]*\r?\n(.*?)^---[ \t]*\r?\n", text, re.MULTILINE | re.DOTALL)
    if not match:
        if text.startswith(("---\n", "---\r\n")):
            raise ValueError("YAML 未结束")
        return {}, "", text
    raw = match[1]
    try:
        h = yaml.load(raw, Loader=getattr(yaml, "CSafeLoader", yaml.SafeLoader)) or {}
    except yaml.YAMLError as exc:
        raise ValueError("无法安全解析 YAML") from exc
    if not isinstance(h, dict):
        raise TypeError("YAML 格式异常")
    return h, raw, text[match.end() :]


def blocks(raw, pattern, first, markdown=False):
    result = {}
    name = first
    start = 0
    fence = ""
    for line in re.finditer(r"(?m)^.+$", raw):
        if markdown:
            marker = re.match(r" {0,3}(`{3,}|~{3,})", line[0])
            if marker:
                if not fence:
                    fence = marker[1]
                elif marker[1].startswith(fence):
                    fence = ""
                continue
            if fence:
                continue
        m = re.match(pattern, line[0])
        if m:
            result[name] = raw[start : line.start()]
            start = line.start()
            name = m[1].strip()
            if name in result:
                name += "~" + str(start)
    result[name] = raw[start:]
    return result


def sections(body):
    return blocks(body, r"(## [^\r\n]+|# |\[逐字字幕\]|\[原始链接\])", "intro", True)


def yaml_line(k, v):
    if k in ("published", "体检日期", "clipped", "date") and re.fullmatch(
        r"\d{4}-\d\d-\d\d", str(v)
    ):
        return f"{k}: {v}\n"
    return f"{k}: {json.dumps(v, default=str, ensure_ascii=False)}\n"


def parts(text):
    h, raw, body = front(text)
    fields = blocks(raw, r"^([^\s:#][^:\n]*):(?:\s|$)", "")
    return h, {"@" + k: v for k, v in fields.items()} | sections(body)


def assemble(fields):
    header = "".join(v for k, v in fields.items() if k.startswith("@"))
    body = "".join(v for k, v in fields.items() if not k.startswith("@"))
    return "---\n" + header + "---\n" + body


def chunks(text):
    return re.findall(r".+?(?:\n[ \t]*\n+|\Z)", text, re.DOTALL)


def marks(fields):
    # Retain fingerprints only, never an extra plaintext copy of the entire vault.
    return {
        k: [digest(v), [] if k.startswith("@") else [digest(c) for c in chunks(v)]]
        for k, v in fields.items()
    }


def merge_body(base, current, incoming):
    """Apply non-overlapping edits. Overlapping edits leave the local section intact."""
    if not base:
        return None
    edits = []
    for version in (current, incoming):
        seq = chunks(version)
        cmp = SequenceMatcher(None, base, [digest(c) for c in seq], autojunk=False)
        for op, i, j, x, y in cmp.get_opcodes():
            if op == "equal":
                continue
            change = (i, j, seq[x:y])
            if change in edits:
                continue
            if any(i == a or max(i, a) < min(j, b) for a, b, _ in edits):
                return None
            edits.append(change)
    # Unchanged intervals come from the local version. Edits use base indices.
    edits.sort()
    source = chunks(current)
    aligned = {}
    for a, b, n in SequenceMatcher(
        None, base, [digest(c) for c in source], autojunk=False
    ).get_matching_blocks():
        aligned.update((a + i, source[b + i]) for i in range(n))
    result = []
    last = 0
    for a, b, value in edits:
        result.extend(aligned[i] for i in range(last, a))
        result.extend(value)
        last = b
    result.extend(aligned[i] for i in range(last, len(base)))
    return "".join(result)


def add_field(fields, key, value):
    if key in fields or key.startswith("@"):
        fields[key] = value
        return
    # Keep footer, manuscript and local annotations after the abstract.
    insert = ("## 我的批注", "## 批注")
    if key != "## 整理稿":
        insert += ("## 整理稿",)
    if key not in ("[原始链接]", "[逐字字幕]", "## 整理稿"):
        insert += ("[原始链接]", "[逐字字幕]")
    tail = {}
    for name in list(fields):
        if tail or name in insert:
            tail[name] = fields.pop(name)
    previous = next((k for k in reversed(fields) if not k.startswith("@")), None)
    if previous and fields[previous] and not fields[previous].endswith("\n\n"):
        fields[previous] += "\n" if fields[previous].endswith("\n") else "\n\n"
    fields[key] = value.rstrip() + ("\n\n" if tail else "\n")
    fields.update(tail)


@dataclass
class Legacy:
    path: str
    kind: str
    role: str
    meta: dict
    fields: dict
    keys: set
    caption: bytes = b""


def native(path, kind, h, text):
    """An episode that Spark 2.0 collected itself is one whole file already."""
    meta = {k: h[k] for k in ("title", "source", "spark_id") if h.get(k)}
    if not {"title", "source"} <= meta.keys():
        raise ValueError("2.0 文稿缺少标题或来源")
    meta["kind"] = kind
    meta["published"] = str(h.get("published", ""))[:10]
    if h.get("url"):
        meta["url"] = str(h["url"])
        link = normalized_url(meta["url"])
        if link.startswith("yt:"):
            meta["video_id"] = link[3:]
    # A newsletter can carry the same title, day and address as the episode it goes with.
    keys = {k for k in aliases(meta) if not k.startswith("web:")}
    return Legacy(path, kind, "native", meta, parts(text)[1], keys)


def legacy(path, text):
    """Format one old source. The planner joins notes, speech and subtitle files by ID."""
    p = Path(path)
    dirs = p.parts
    kind = dirs[1] if dirs[0] == "Spark" else dirs[0]
    kind = {"笔记": "随手记", "Podcast": "播客", "高价值文章": "剪藏", "高价值论文": "论文"}.get(
        kind, kind
    )
    h, _, raw = front(text.replace("\r\n", "\n"))
    role = p.parent.name if kind in ("播客", "会议") else "article"
    if kind in ("播客", "会议") and h.get("spark_id") and h.get("spark_subscription_key"):
        return native(path, kind, h, text)
    if dirs[0] == "Podcast":
        role = "transcripts" if "_transcripts" in dirs else "early"
    info = dict(re.findall(r"(?m)^- ([^：\n]{1,14})：([^\n]+)", raw[:2200].split("\n## ")[0]))
    title = re.search(r"(?m)^# (.+)", raw[:1800])
    title = str(h.get("title") or (title[1] if title else p.stem)).strip()
    title = re.sub(r"\s+", " ", title)
    site = h.get("source") or info.get("来源")
    if kind in ("会议", "播客"):
        site = (
            site
            or h.get("节目")
            or info.get("所属节目")
            or info.get("所属播客")
            or info.get("所属会议")
            or dirs[2]
        )
        if site == "零星学习" and (h.get("频道") or info.get("上传频道")):
            site = h.get("频道") or info.get("上传频道")
            h["播放列表"] = ["零星学习"]
    site = str(
        site or {"剪藏": "个人剪藏", "随手记": "个人笔记", "论文": "学术论文"}.get(kind, "Spark")
    ).strip("[] ")
    url = next(
        (
            str(h.get(k) or info.get(k))
            for k in ("url", "链接", "视频链接", "原始链接", "原文链接", "原链接")
            if h.get(k) or info.get(k)
        ),
        "",
    )
    meta = {"title": title, "source": site, "kind": kind}
    if url:
        meta["url"] = url
        link = normalized_url(url)
        if link.startswith("yt:"):
            meta["video_id"] = link[3:]
    for key in (
        "published",
        "published_at",
        "author",
        "authors",
        "tldr",
        "doi",
        "arxiv",
        "clipped",
        "clipped_at",
        "captured_at",
        "subject",
        "tags",
        "guests",
        "starred",
        "note",
        "later",
        "pinned",
        "created_at",
        "updated_at",
        "video_id",
        "channel_id",
        "spark_id",
        "pdf",
        "cover",
        "video_file",
        "speaker",
        "duration",
        "report_type",
        "播放列表",
    ):
        if h.get(key) not in ("", None, []):
            meta[key] = h[key]
    for key, val in [
        ("tags", h.get("话题")),
        ("guests", h.get("嘉宾")),
        ("duration", h.get("时长") or info.get("时长")),
    ]:
        if val:
            meta.setdefault(key, val)
    if kind == "剪藏" and not meta.get("published"):
        from .byline import wechat_byline

        lead = re.sub(r"(?ms)^.*?^## (?:正文|原文)\s*\n", "", raw, count=1)
        byline = wechat_byline(lead)
        if byline and site in ("个人剪藏", "mp.weixin.qq.com", byline["source"]):
            meta["source"] = byline["source"]
            for k, v in byline.items():
                meta.setdefault(k, v)
    for value in [
        h.get("published_at"),
        h.get("播出"),
        info.get("发布日期"),
        info.get("发布时间"),
        info.get("播出时间"),
        h.get("created_at"),
        p.name,
        h.get("clipped"),
    ]:
        m = re.search(r"((?:19|20)\d\d)[-/年.]?(\d{1,2})[-/月.]?(\d{1,2})", str(value))
        if m:
            try:
                meta.setdefault("published", date(*map(int, m.groups())).isoformat())
                break
            except ValueError:
                continue
    raw = re.sub(r"^\s*# [^\n]+\n*", "", raw, count=1).strip()
    caption = b""
    body = ""
    if role == "transcripts":
        t = re.split(r"(?m)^## (?:文字记录|逐字转录)\s*$", raw, maxsplit=1)
        if len(t) == 2:
            caption = (
                re.sub(r"(?m)^\*\*\[([\d:]+)\]\([^\n]*?\)\*\*[ \t]*\n?", r"[\1] ", t[1].strip())
                + "\n"
            ).encode()
            meta.update(
                spark_transcript="attachments/subtitles/" + digest(caption) + ".spark.txt",
                spark_subtitles=True,
                字幕来源=info.get("字幕来源") or info.get("文字记录来源") or "原有逐字记录",
            )
    elif role == "speech":
        pre, _, speech = raw.partition("## 演讲稿")
        if not speech:
            pre, _, speech = raw.partition("## 整理稿")
        if kind == "会议" and "## 议题小结" in pre:
            body = "## 内容摘要\n\n" + pre.split("## 议题小结", 1)[1].strip() + "\n\n"
        if speech:
            body += "## 整理稿\n\n" + re.sub(r"(?m)^(#{1,2}) ", r"##\1 ", speech.strip())
    elif role == "notes":
        raw = re.sub(r"(?m)^- (?:发布时间|收录时间|播出时间|原始链接|原文链接)：[^\n]+\n?", "", raw)
        raw = re.sub(
            r"(?m)^(?:---[ \t]*\n)?\[(?:整理稿|完整文字记录|原链接)\]\([^\n]+(?:\n|$)", "", raw
        )
        body = re.sub(
            r"(?m)^### (本期要点|分段|观点与分歧|值得记下的话|预测与判断)[ \t]*$", r"## \1", raw
        )
        body = re.sub(r"(?m)^#### ", "### ", body).strip().rstrip("-").strip()
    elif role == "early":
        body = "## 本期要点\n\n" + raw.split("## 摘要", 1)[-1].strip().replace(
            "\n## 观点\n", "\n## 观点与分歧\n"
        )
    elif role == "article":
        body = raw
        if kind in ("信息", "论文", "剪藏"):
            if body.startswith("- 来源：") and "\n## 小结" in body:
                body = "## 小结" + body.split("\n## 小结", 1)[1]
            body = re.sub(r"(?m)^## 小结[ \t]*$", "## 摘要", body, count=1)
            body = re.sub(r"(?m)^## 原文[ \t]*$", "## 正文", body, count=1)
            if not body.startswith(("## 正文", "## 摘要")):
                body = "## 正文\n\n" + body
            if "## 摘要" not in body and meta.get("tldr"):
                body = "## 摘要\n\n" + str(meta["tldr"]) + "\n\n" + body
    fields = {"@" + k: yaml_line(k, v) for k, v in meta.items()}
    if body:
        fields.update({k: v for k, v in sections(body.strip() + "\n").items() if v})
    return Legacy(
        path, kind, role, meta, fields, aliases(meta, fields.get("## 正文", body)), caption
    )
