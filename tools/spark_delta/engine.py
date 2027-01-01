"""Plan a one-way migration inside a SQLite transaction. Never write the vault here."""

from __future__ import annotations

import difflib
import json
import posixpath
import re
import uuid
from collections import Counter, defaultdict
from datetime import date
from pathlib import PurePosixPath as Path
from urllib.parse import quote, unquote

from .markdown import (
    add_field,
    aliases,
    assemble,
    digest,
    legacy,
    marks,
    merge_body,
    nfc,
    pack,
    parts,
    safe_name,
    stable_id,
    yaml_line,
)
from .quality import collect_images, refresh_episode
from .store import compress, read, require, scan, source_marks, unpack

EXT = {
    "jpg": "images",
    "jpeg": "images",
    "gif": "images",
    "webp": "images",
    "png": "images",
    "pdf": "pdfs",
    "mp4": "videos",
    "mov": "videos",
    "pptx": "slides",
    "html": "slides",
}
CATEGORIES = {
    "随手记": "个人笔记",
    "剪藏": "文章",
    "信息": "文章",
    "论文": "研究论文",
    "会议": "会议发言",
    "播客": "播客节目",
    "报告": "专题研究",
    "简报": "简报",
}
LINK = re.compile(
    r"(\]\(<?)([^<>()\n]+?\.(?:md|jpg|jpeg|gif|webp|png|pdf|mp4|mov|pptx|html))(?=[>#)])",
    re.IGNORECASE,
)
OUTSIDE = re.compile(r"(?<!!)\[([^\[\]\n]*)\]\(<?([^<>()\n]+?\.md)(?:#[^<>()\n]*)?>?\)", re.IGNORECASE)
PROTECTED = {
    "@spark_id",
    "@kind",
    "@source",
    "@subject",
    "@note",
    "@later",
    "@starred",
    "@pinned",
    "@资料分类",
    "@收录方式",
    "@播放列表",
    "@title",
    "@url",
    "@video_id",
    "@channel_id",
}


def destination(item, programmes):
    m = item.meta
    kind = item.kind
    if item.role == "native":
        # Where its subscription goes on writing.
        folders = Path(item.path).parts[2:-1]
        if folders and folders[-1] in ("transcripts", "speech", "notes"):
            folders = folders[:-1]
        require(folders, "缺少节目或会议名称")
        return "/".join((kind, *folders, Path(item.path).name))
    site = safe_name(m["source"])
    dp = str(m.get("published", ""))[:10]
    year = dp[:4] if re.fullmatch(r"\d{4}-\d\d-\d\d", dp) else "年份未详"
    stamp = dp.replace("-", "") if year.isdigit() else ""
    prefix = stamp + (" " if kind == "播客" else "_") if stamp else ""
    title = m["title"]
    if kind == "播客":
        if m["source"] in programmes:
            folder = programmes[m["source"]]
        else:
            require(site != "零星学习", "缺少真实节目或上传频道")
            folder = f"播客/单集收录/{year}"
            prefix += site + " · "
    elif kind == "会议":
        folder = "会议/" + site
        if len(Path(item.path).parts) > 5:
            folder += "/" + safe_name(Path(item.path).parts[3])
        index = re.match(r"(\d+)[ _]", Path(item.path).stem)
        prefix = f"{int(index[1]):03d} " if index else ""
    elif kind == "信息":
        folder = kind + "/" + site
    elif kind == "报告":
        group = Path(item.path).parts[2]
        folder = "报告/" + safe_name("专题研究" if group == "洞察分析" else group)
    else:
        folder = kind + "/" + year
    return folder + "/" + safe_name(prefix + title) + ".md"


def route(fields, key, value):
    if key in fields:
        if not key.startswith("@"):
            value = value.rstrip("\n") + fields[key][len(fields[key].rstrip("\n")) :]
        fields[key] = value
    else:
        add_field(fields, key, value)


def promote_doc(uid, path, item):
    meta = {
        "spark_id": uid,
        "title": item.meta["title"],
        "kind": item.kind,
        "资料分类": CATEGORIES[item.kind],
        "source": item.meta["source"],
        "资料体检": "可用",
        "体检日期": date.today().isoformat(),
    }
    if path.startswith("播客/单集收录/"):
        meta["收录方式"] = "单集收录"
    if path.startswith("报告/简报/"):
        meta.update(kind="简报", 资料分类="简报")
    if item.path.startswith(("高价值论文/", "高价值文章/")):
        meta["精选"] = True
    return {"@" + k: yaml_line(k, v) for k, v in meta.items()} | {
        "intro": "\n",
        "#": "# " + meta["title"] + "\n\n",
    }


def same_id(keys, existing):
    # Conflicting exact identifiers must not be merged just because a title matched.
    for prefix in ("yt:", "apple:", "doi:", "arxiv:", "id:"):
        a, b = ({x for x in group if x.startswith(prefix)} for group in (keys, existing))
        if a and b and not a.intersection(b):
            return False
    return True


class Plan:
    def __init__(self, db, old, new, batch):
        self.db, self.old, self.new, self.batch = db, old, new, batch
        self.count = Counter()
        self.writes = {}
        self.conflicts = []
        self.review = []
        self.changed = set()
        self.index = defaultdict(set)
        self.where = {}
        self.programmes = {}
        self.mapping = {}
        self.identities = defaultdict(set)

    def remember(self, uid, keys):
        self.identities[uid].update(keys)
        for key in keys:
            self.index[key].add(uid)

    def check_target(self):
        by_path = {}
        saved = dict(self.db.execute("SELECT path,sha FROM verified"))
        for uid, p, keys, deleted in self.db.execute(
            "SELECT uid,path,identities,deleted FROM docs"
        ):
            self.remember(uid, json.loads(keys))
            by_path[p] = (uid, deleted)
        reserved = set()
        for p, sha in self.current.items():
            if not p.lower().endswith(".md"):
                continue
            if p in by_path and saved.get(p) == sha:
                uid = by_path[p][0]
            else:
                h, fields = parts(self.current_read(p).decode())
                uid = str(h.get("spark_id", ""))
                if not uid:
                    # Unmanaged files still occupy their names and their source identifiers.
                    uid = "external:" + digest(p)
                self.remember(uid, aliases(h, fields.get("## 正文", "")))
            require(uid not in reserved, "新库有重复 spark_id，已停止")
            reserved.add(uid)
            self.where[uid] = p
        for p, (uid, deleted) in by_path.items():
            actual = self.where.get(uid)
            if not actual:
                if not deleted:
                    self.count["deleted_protected"] += 1
                    self.db.execute("UPDATE docs SET deleted=1 WHERE uid=?", (uid,))
            elif actual != p or deleted:
                self.count["relocated"] += 1
                self.db.execute("UPDATE docs SET path=?, deleted=0 WHERE uid=?", (actual, uid))
        for uid, p in self.where.items():
            if (
                p.startswith("播客/")
                and not p.startswith("播客/单集收录/")
                and len(Path(p).parts) == 3
            ):
                self.programmes[Path(p).parts[1]] = str(Path(p).parent)
        self.taken = {x.casefold() for x in self.current}
        # Keep the last known identity even after deletion or a move on either side.
        self.mapping = dict(self.db.execute("SELECT path,uid FROM sources WHERE uid IS NOT NULL"))

    def current_read(self, p):
        data = read(self.new, p)
        require(digest(data) == self.current[p], "新库正在编辑")
        return data

    def read_source(self, p):
        data = read(self.old, p, True)
        require(digest(data) == self.upstream[p], "旧版仍在写入")
        return data

    def hold(self, path, why):
        self.review.append([path, why])
        self.count["pending"] += 1

    def flag(self, uid, key, local, value):
        self.conflicts.append(
            (
                uid,
                key,
                "".join(
                    difflib.unified_diff(
                        local.splitlines(keepends=True),
                        value.splitlines(keepends=True),
                        fromfile="保留的 2.0",
                        tofile="1.0 传入",
                        n=2,
                    )
                ),
            )
        )
        self.db.execute(
            "INSERT OR REPLACE INTO conflicts VALUES(?,?,?,?)",
            (uid, key, digest(value), self.batch),
        )
        self.count["conflicts"] += 1

    def changed_inputs(self):
        before = {
            p: (sha, uid, absent)
            for p, sha, uid, absent in self.db.execute("SELECT path,sha,uid,absent FROM sources")
        }
        gone = defaultdict(list)
        for p, (sha, uid, absent) in before.items():
            if p not in self.upstream:
                if not absent:
                    self.db.execute("UPDATE sources SET absent=1 WHERE path=?", (p,))
                    self.count["old_missing"] += 1
                if uid:
                    gone[sha].append(p)
        changed = set()
        for p, sha in self.upstream.items():
            if p in before and before[p][0] == sha:
                if before[p][2]:
                    self.db.execute("UPDATE sources SET absent=0 WHERE path=?", (p,))
                    self.count["old_restored"] += 1
                continue
            if p not in before and len(gone[sha]) == 1 and p.endswith(".md"):
                prev = gone[sha].pop()
                self.db.execute(
                    "INSERT INTO sources SELECT ?,sha,uid,fields,0 FROM sources WHERE path=?",
                    (p, prev),
                )
                self.mapping[p] = self.mapping[prev]
                self.count["old_renamed"] += 1
                continue
            if p.endswith(".md"):
                changed.add(p)
            elif Path(p).suffix.lower()[1:] in EXT:
                self.changed.add(p)
            elif Path(p).name.endswith((".log", ".json")):
                self.db.execute("INSERT OR REPLACE INTO sources VALUES(?,?,NULL,NULL,0)", (p, sha))
                self.count["auxiliary"] += 1
            else:
                self.hold(p, "不支持的文件格式")
        return changed

    def group(self, changed):
        groups = defaultdict(list)
        new_ids = set()
        for p in sorted(changed):
            if Path(p).name in ("index.md", "README.md", "索引.md") or self.mapping.get(
                p
            ) == self.mapping.get("Spark/index.md", "-"):
                self.hold(p, "旧导航由新库首页接替")
                continue
            try:
                z = legacy(p, self.read_source(p).decode())
            except (ValueError, TypeError, KeyError, IndexError, AttributeError):
                self.hold(p, "旧版文稿元数据需核对")
                continue
            if z.kind not in CATEGORIES or (
                z.kind in ("播客", "会议")
                and z.role not in ("speech", "transcripts", "early", "notes", "native")
            ):
                self.hold(p, "综述或特殊格式需确认")
                continue
            if (
                z.role == "transcripts"
                and not z.caption.strip()
                or z.role == "speech"
                and not z.fields.get("## 整理稿", "").partition("\n")[2].strip()
            ):
                self.hold(p, "等待完整的分稿")
                continue
            candidate = set().union(*(self.index[key] for key in z.keys))
            uid = self.mapping.get(p)
            if uid:
                candidate.add(uid)
            if len(candidate) > 1 or (
                candidate and not same_id(z.keys, self.identities[next(iter(candidate))])
            ):
                self.hold(p, "多项身份指向不同资料")
                continue
            if candidate:
                uid = next(iter(candidate))
                if uid.startswith("external:"):
                    self.hold(p, "新库已有疑似同稿，缺少稳定身份")
                    continue
                if uid not in self.where and uid not in new_ids:
                    self.count["suppressed"] += 1
                    continue
                if z.role == "native":
                    self.hold(p, "新库已有同一期，2.0 的文稿需人工核对")
                    continue
            else:
                uid = str(z.meta.get("spark_id") or stable_id(p))
                try:
                    uuid.UUID(uid)
                except ValueError:
                    self.hold(p, "无效的文档 ID")
                    continue
                if uid in self.identities or uid in self.where:
                    self.hold(p, "沿用了另一份文档的旧路径或身份")
                    continue
                new_ids.add(uid)
            self.remember(uid, z.keys)
            groups[uid].append(z)
        for uid in list(groups):
            if uid not in new_ids:
                continue
            rows = groups[uid]
            if len(rows) > 1 and any(z.role == "native" for z in rows):
                for z in rows:
                    self.hold(z.path, "同一期有 2.0 文稿和旧版分稿，需人工核对")
                del groups[uid]
                continue
            rows.sort(
                key=lambda x: {"notes": 0, "article": 0, "early": 0, "speech": 1}.get(x.role, 2)
            )
            if all(z.role == "transcripts" for z in rows):
                self.hold(rows[0].path, "等待摘要或整理稿")
                del groups[uid]
                continue
            try:
                dest = destination(rows[0], self.programmes)
            except ValueError as exc:
                self.hold(rows[0].path, str(exc))
                del groups[uid]
                continue
            if dest.casefold() in self.taken:
                dest = dest[:-3] + " · " + uid[:8] + ".md"
            require(dest.casefold() not in self.taken, "目标同名")
            self.taken.add(dest.casefold())
            self.where[uid] = dest
        for uid, items in groups.items():
            for z in items:
                self.mapping[z.path] = uid
        return groups, new_ids

    def attach(self, source, dest, z):
        if not source or source.startswith(("#", "/")) or re.match(r"^[a-zA-Z][\w+.-]*:", source):
            return source
        key = nfc(posixpath.normpath(posixpath.join(posixpath.dirname(z.path), unquote(source))))
        if key in self.mapping:
            target = self.where.get(self.mapping[key])
            require(target, "文档引用已移除")
            return posixpath.relpath(target, posixpath.dirname(dest))
        ext = Path(key).suffix.lower()[1:]
        require(key in self.upstream and ext in EXT, "本地附件或原文链接未定位")
        return self.store_asset(key, dest, ext)

    def store_asset(self, key, dest, ext):
        sha = self.upstream[key]
        bucket = EXT[ext]
        prior = self.db.execute("SELECT destinations FROM assets WHERE path=?", (key,)).fetchone()
        paths = json.loads(prior[0]) if prior else []
        folder = posixpath.dirname(dest)
        path = next(
            (
                p
                for p in paths
                if self.current.get(p) == sha and p.startswith(folder + "/attachments/")
            ),
            None,
        )
        if not path:
            path = folder + f"/attachments/{bucket}/{sha[:24]}.{ext}"
            if path not in self.current:
                self.writes[path] = self.read_source(key)
            else:
                require(self.current[path] == sha, "附件在新库已修改")
            if path not in paths:
                paths.append(path)
        self.db.execute("INSERT OR REPLACE INTO assets VALUES(?,?)", (key, pack(paths)))
        self.db.execute("INSERT OR REPLACE INTO sources VALUES(?,?,NULL,NULL,0)", (key, sha))
        self.changed.discard(key)
        return posixpath.relpath(path, folder)

    def merged(self, uid, z, fields, base, fresh):
        row = self.db.execute("SELECT fields FROM sources WHERE path=?", (z.path,)).fetchone()
        old = unpack(row[0]) if row else {}
        dest = self.where[uid]
        added = not row and not fresh
        if added:
            self.count["matched"] += 1
        for k, v in z.fields.items():
            if (
                old.get(k) == digest(v)
                or k == "@spark_id"
                or k.startswith("## 我的批注")
                or k in ("@spark_transcript", "@字幕来源", "@spark_subtitles")
            ):
                continue
            if k in PROTECTED and (k in fields or not fresh):
                if (
                    not fresh
                    and k in ("@title", "@url")
                    and old.get(k)
                    and fields.get(k, "").strip() != v.strip()
                ):
                    self.flag(uid, k, fields.get(k, ""), v)
                continue
            if not fresh and (k in ("@published", "@published_at") and z.kind == "播客"):
                continue
            if k == "intro" and not v.strip():
                continue
            if k == "intro":
                # Body text preceding the first H2 belongs after (not before) the H1.
                k = "#"
                require(k in fields, "新库标题被移除")
                header = fields[k].split("\n", 1)[0]
                v = header + "\n\n" + v
            if (
                k.startswith("#~")
                or k == "#"
                and ("#" not in fields or not v.startswith(fields["#"].split("\n", 1)[0] + "\n"))
            ):
                self.flag(uid, k, fields.get(k, ""), v)
                continue
            prior = fields.get(k, "")
            placeholder = (
                k in ("## 本期要点", "## 内容摘要") and "原句摘录，未生成独立摘要" in prior
            )
            if added and (k in fields or k in base) and not placeholder:
                continue
            if k in ("@pdf", "@cover", "@video_file"):
                v = yaml_line(k[1:], self.attach(str(z.meta[k[1:]]), dest, z))
            elif not k.startswith("@"):
                v = self.relink(v, dest, z)
            if prior.strip() == v.strip():
                continue
            if fresh and k == "#" and not prior.partition("\n")[2].strip():
                fields[k] = v
                continue
            if fresh and k in fields and prior.strip():
                if k.startswith("@"):
                    continue
                self.flag(uid, k, prior, v)
                continue
            saved = base.get(k)
            # Appending a local "我的批注" section only changes the separator of
            # the preceding manuscript. Preserve that separator when updating it.
            current_hashes = {digest(prior)}
            if prior and not k.startswith("@"):
                current_hashes.update(digest(prior.rstrip("\n") + e) for e in ("\n", "\n\n"))
            if not fresh and (
                (saved and saved[0] not in current_hashes) or (not saved and k in fields)
            ):
                merged = None
                if saved and old.get(k) == saved[0] and not k.startswith("@"):
                    merged = merge_body(saved[1], prior, v)
                if merged is None:
                    self.flag(uid, k, prior, v)
                    continue
                fields[k] = merged
                base[k] = marks({k: v})[k]
            else:
                route(fields, k, v)
                base[k] = marks({k: fields[k]})[k]
        if z.caption and old.get("@spark_transcript") != digest(z.fields["@spark_transcript"]):
            self.caption(uid, z, fields, base, added)
        self.db.execute(
            "INSERT OR REPLACE INTO sources VALUES(?,?,?,?,0)",
            (z.path, self.upstream[z.path], uid, source_marks(z)),
        )

    def caption(self, uid, z, fields, base, added):
        path = z.meta["spark_transcript"]
        key = "@spark_transcript"
        current = fields.get(key, "")
        if current and added:
            return
        if (key in base and digest(current) != base[key][0]) or (current and key not in base):
            self.flag(uid, key, current, z.fields[key])
            return
        folder = posixpath.dirname(self.where[uid])
        old = parts(assemble(fields))[0].get("spark_transcript")
        if old:
            prev = posixpath.join(folder, old)
            if prev not in self.current or Path(prev).name.split(".")[0] != self.current[prev]:
                self.flag(uid, key, current, z.fields[key])
                return
        target = posixpath.join(folder, path)
        if target in self.current:
            require(self.current[target] == digest(z.caption), "字幕同名文件内容不同")
        else:
            self.writes[target] = z.caption
        for k in (key, "@spark_subtitles", "@字幕来源"):
            if k in base and digest(fields.get(k, "")) != base[k][0]:
                continue
            fields[k] = z.fields[k]
            base[k] = marks({k: fields[k]})[k]
        if old:
            for k in list(fields):
                if k in ("## 批注", "## 我的批注"):
                    break
                if k == "[逐字字幕]" and fields[k].startswith(f"[逐字字幕]({old})"):
                    untouched = k in base and base[k][0] == digest(fields[k])
                    fields[k] = fields[k].replace(f"[逐字字幕]({old})", f"[逐字字幕]({path})", 1)
                    if untouched:
                        base[k] = marks({k: fields[k]})[k]
        else:
            foot = f"[逐字字幕]({path})"
            require("[逐字字幕]" not in fields, "已有手写字幕引用，保留原稿")
            add_field(fields, "[逐字字幕]", foot)

    def native(self, uid, z):
        """Everything stays as Spark wrote it. Only what the new library has in every file is added."""
        dest = self.where[uid]
        h, fields = parts(self.read_source(z.path).decode())
        require(str(h["spark_id"]) == uid, "文稿 ID 已改变")
        require(not any(k.startswith("@") and "~" in k for k in fields), "YAML 字段重复")
        for k, v in promote_doc(uid, dest, z).items():
            if k in ("@资料分类", "@资料体检", "@体检日期"):
                add_field(fields, k, v)
        caption = h.get("spark_transcript")
        if caption:
            source = nfc(posixpath.normpath(posixpath.join(posixpath.dirname(z.path), caption)))
            require(source in self.upstream and "/attachments/" in source, "2.0 文稿的字幕未找到")
            target = posixpath.normpath(posixpath.join(posixpath.dirname(dest), caption))
            require(target.startswith(posixpath.dirname(dest) + "/"), "字幕位置异常")
            if target in self.current:
                require(self.current[target] == self.upstream[source], "字幕同名文件内容不同")
            else:
                self.writes[target] = self.read_source(source)
            self.db.execute(
                "INSERT OR REPLACE INTO sources VALUES(?,?,NULL,NULL,0)",
                (source, self.upstream[source]),
            )
            held = [row for row in self.review if row[0] == source]
            self.review = [row for row in self.review if row[0] != source]
            self.count["pending"] -= len(held)
        for k, v in fields.items():
            if not k.startswith("@"):
                fields[k] = self.relink(v, dest, z)
        self.db.execute(
            "INSERT OR REPLACE INTO sources VALUES(?,?,?,?,0)",
            (z.path, self.upstream[z.path], uid, source_marks(z)),
        )
        text = assemble(fields)
        require(len(text.encode()) < 8388608 and "\x00" not in text, "超出原生文稿格式范围")
        self.writes[dest] = text.encode()
        self.count["added"] += 1
        self.db.execute(
            "INSERT OR REPLACE INTO docs VALUES(?,?,?,?,0)",
            (uid, dest, compress(marks(fields)), pack(sorted(self.identities[uid]))),
        )

    def relink(self, text, dest, z):
        return LINK.sub(
            lambda m: (
                m[1]
                + (
                    m[2]
                    if re.match(r"^[a-zA-Z]+:|^/", m[2])
                    else quote(self.attach(m[2], dest, z), safe="/-_.~")
                )
            ),
            text,
        )

    def unlinked(self, z):
        """A report may name documents of a project, which are in no library. Their names stay."""

        def name(m):
            key = nfc(
                posixpath.normpath(posixpath.join(posixpath.dirname(z.path), unquote(m[2])))
            )
            if re.match(r"^[a-zA-Z][\w+.-]*:|^/", m[2]) or key in self.upstream or key in self.mapping:
                return m[0]
            self.count["unlinked"] += 1
            return m[1]

        for k, v in z.fields.items():
            if not k.startswith("@"):
                z.fields[k] = OUTSIDE.sub(name, v)

    def document(self, uid, items, fresh):
        if items[0].role == "native":
            self.native(uid, items[0])
            return
        path = self.where[uid]
        kind = items[0].kind
        if fresh:
            before = ""
            fields = promote_doc(uid, path, items[0])
            base = {}
        else:
            before = self.current_read(path).decode()
            h, fields = parts(before)
            require(assemble(fields) == before and h.get("spark_id") == uid, "文稿格式或 ID 已改变")
            require(not any(k.startswith("@") and "~" in k for k in fields), "YAML 字段重复")
            record = self.db.execute("SELECT base FROM docs WHERE uid=?", (uid,)).fetchone()
            # An independently captured 2.0 document has no common ancestor.
            base = unpack(record[0]) if record else {}
            kind = h.get("kind")
        for z in items:
            if z.kind != kind and not (z.kind == "报告" and kind == "简报"):
                self.hold(z.path, "跨类型同源，保留新库版本")
                continue
            if fresh and z.kind == "报告":
                self.unlinked(z)
            self.merged(uid, z, fields, base, fresh)
        if fresh and kind in ("播客", "会议"):
            summary = "## 本期要点" if kind == "播客" else "## 内容摘要"
            if summary not in fields:
                manuscript = fields.get("## 整理稿", "").split("\n", 1)[-1].strip()
                require(manuscript, "等待可用的摘要或整理稿")
                excerpt = next(
                    (x for x in manuscript.splitlines() if x and not x.startswith("#")), ""
                )
                require(excerpt, "整理稿缺少可用段落")
                add_field(
                    fields,
                    summary,
                    summary + "\n\n*整理稿原句摘录，未生成独立摘要。*\n\n> " + excerpt,
                )
            elif kind == "播客":
                fields["@spark_summary"] = yaml_line("spark_summary", "complete")
            url = items[0].meta.get("url")
            if url:
                if "[逐字字幕]" in fields:
                    fields["[逐字字幕]"] = (
                        fields["[逐字字幕]"].rstrip() + " · [原始链接](" + url + ")\n\n"
                    )
                else:
                    add_field(fields, "[原始链接]", "[原始链接](" + url + ")")
        if kind in ("播客", "会议") and (fresh or assemble(fields) != before):
            refresh_episode(fields, base, fresh)
        if fresh and kind in ("剪藏", "信息", "论文") and "## 摘要" not in fields:
            fields["@材料完整性"] = yaml_line("材料完整性", "仅正文")
        if fresh or before != assemble(fields):
            # Only structural health is measurable here. Do not clear existing warnings.
            body = "".join(v for k, v in fields.items() if not k.startswith("@"))
            warnings = []
            if re.search(r"此(?:转录|字幕)在上游采集时被截断", body) or any(
                "采集时被截断".encode() in i.caption for i in items
            ):
                warnings.append("上游转录截断")
            if "\ufffd" in body:
                warnings.append("正文含不可识别字符")
            if (
                fresh
                and kind in ("播客", "会议")
                and "## 整理稿" not in fields
                and "@spark_transcript" not in fields
            ):
                warnings.append("仅有摘要，无法核对原话")
            if warnings and (
                fresh
                or (
                    parts(assemble(fields))[0].get("资料体检") == "可用"
                    and "@体检说明" not in fields
                    and base.get("@资料体检", [None])[0] == digest(fields.get("@资料体检", ""))
                )
            ):
                fields["@资料体检"] = yaml_line("资料体检", "部分可读")
                fields["@体检说明"] = yaml_line("体检说明", warnings)
                base.update(marks({k: fields[k] for k in ("@资料体检", "@体检说明")}))
            if (
                not fresh
                and "原句摘录，未生成独立摘要" in before
                and "## 本期要点" in fields
                and "原句摘录，未生成独立摘要" not in fields["## 本期要点"]
                and "@spark_summary" not in fields
                and "@spark_summary" not in base
            ):
                fields["@spark_summary"] = yaml_line("spark_summary", "complete")
                base.update(marks({"@spark_summary": fields["@spark_summary"]}))
        text = assemble(fields)
        if text != before:
            require(len(text.encode()) < 8388608 and "\x00" not in text, "超出原生文稿格式范围")
            h, canonical = parts(text)
            require(
                str(h.get("spark_id")) == uid
                and h.get("title")
                and h.get("kind")
                and h.get("资料分类")
                and h.get("资料体检"),
                "缺少必要属性",
            )
            require(
                any(
                    v.strip() if k != "#" else v.partition("\n")[2].strip()
                    for k, v in canonical.items()
                    if not k.startswith("@")
                ),
                "正文为空",
            )
            self.writes[path] = text.encode()
            self.count["added" if fresh else "updated"] += 1
            if fresh:
                base = marks(canonical)
        self.db.execute(
            "INSERT OR REPLACE INTO docs VALUES(?,?,?,?,0)",
            (uid, path, compress(base), pack(sorted(self.identities[uid]))),
        )

    def run(self):
        self.upstream = scan(self.old, True)
        self.current = scan(self.new)
        self.check_target()
        groups, created = self.group(self.changed_inputs())
        for uid, items in groups.items():
            self.db.execute("SAVEPOINT document")
            prior = set(self.writes)
            changed = self.changed.copy()
            mark = len(self.conflicts)
            counts = self.count.copy()
            try:
                self.document(uid, items, uid in created)
            except (ValueError, UnicodeError) as e:
                self.db.execute("ROLLBACK TO document")
                for k in set(self.writes) - prior:
                    del self.writes[k]
                self.count = counts
                self.changed = changed
                del self.conflicts[mark:]
                self.hold(items[0].path, str(e))
            finally:
                self.db.execute("RELEASE document")
        collect_images(self)
        for p in sorted(self.changed.difference(row[0] for row in self.review)):
            self.hold(p, "附件变更，没有可安全更新的引用")
        for path, b in self.writes.items():
            if not path.endswith(".md"):
                self.count["attachments"] += 1
                continue
            text = b.decode()
            h, _ = parts(text)
            for key in ("pdf", "spark_transcript", "cover", "video_file"):
                if h.get(key) and not str(h[key]).startswith(("https:", "http:")):
                    ref = nfc(posixpath.normpath(posixpath.join(posixpath.dirname(path), h[key])))
                    require(ref in self.writes or ref in self.current, "资料附件未找到")
            for m in LINK.finditer(text):
                x = m[2]
                if re.match(r"^[a-zA-Z][\w+.-]*:|^/", x):
                    continue
                rel = nfc(posixpath.normpath(posixpath.join(posixpath.dirname(path), unquote(x))))
                require(rel in self.writes or rel in self.current, "新文稿存在断链")
        self.count["open_conflicts"] = self.db.execute("SELECT count(*) FROM conflicts").fetchone()[
            0
        ]
        self.count["files_written"] = len(self.writes)
        return self

    def summary(self):
        return {
            "legacy_files": len(self.upstream),
            "target_files": len(self.current),
            "documents": len(self.where),
            **dict(self.count),
        }

    def fingerprint(self):
        return digest(
            pack(
                [
                    sorted(self.upstream.items()),
                    sorted(self.current.items()),
                    sorted((k, digest(v)) for k, v in self.writes.items()),
                    sorted(self.conflicts),
                    sorted(self.review),
                    sorted(self.summary().items()),
                ]
            )
        )
