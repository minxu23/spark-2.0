"""Derived quality flags and late-arriving media, independent of the source vault."""
from collections import defaultdict
from pathlib import PurePosixPath
import posixpath

from .markdown import add_field, assemble, digest, marks, parts, yaml_line
from .store import require


def provision(db):
    # V43 ledgers upgrade in the same transaction as the first repair.
    db.execute(
        "CREATE TABLE IF NOT EXISTS waiting_images("
        "source TEXT, uid TEXT, expected TEXT, PRIMARY KEY(source,uid))"
    )


def seed_images(db, links, mapping, manifest, expected, old):
    """Seed only exact missing paths bound to an already verified source mapping."""
    from .store import resolve
    from .markdown import nfc

    provision(db)
    grouped = defaultdict(set)
    for source, ref, target in links:
        if PurePosixPath(ref).suffix.lower() not in {".jpg", ".jpeg", ".png", ".gif", ".webp"}:
            continue
        if mapping.get(source) != target or target not in manifest:
            continue
        path = nfc(posixpath.normpath(posixpath.join(posixpath.dirname(source), ref)))
        if not resolve(old, path, True).exists():
            grouped[target].add(path)
    for target, paths in grouped.items():
        header = manifest[target]["h"]
        if header.get("未定位图片数") == len(paths):
            db.executemany(
                "INSERT INTO waiting_images VALUES(?,?,?)",
                [(p, header["spark_id"], expected[target]) for p in sorted(paths)],
            )


def refresh_episode(fields, base, fresh):
    """Only maintain our own warnings. Leave imported and user-added warnings intact."""
    simple = ["仅有摘要，无法核对原话"]
    summary = "## 本期要点" if "## 本期要点" in fields else "## 内容摘要"
    excerpt = "原句摘录，未生成独立摘要" in fields.get(summary, "")
    manuscript = bool(fields.get("## 整理稿", "").partition("\n")[2].strip())
    captions = bool(fields.get("@spark_transcript", "").partition(":")[2].strip(' \t\r\n"'))

    def owned(key):
        return fresh or (key in base and base[key][0] == digest(fields.get(key, "")))

    def set_value(key, value):
        fields[key] = yaml_line(key[1:], value)
        base.update(marks({key: fields[key]}))

    if owned("@材料完整性"):
        label = "整理稿摘录" if excerpt else "摘要"
        label += "与整理稿" if manuscript else "与字幕" if captions else "（仅摘要）"
        set_value("@材料完整性", label)
    if not all(owned(k) for k in ("@资料体检", "@体检说明")):
        return
    if fields.get("@体检说明") != yaml_line("体检说明", simple):
        return
    if manuscript or captions:
        fields.pop("@体检说明")
        base.pop("@体检说明")
        set_value("@资料体检", "可用")


def add_images(text, images, remaining):
    """Append only verified attachments. Never infer a position in the author's prose."""
    h, fields = parts(text)
    require(assemble(fields) == text, "旧稿排版已变")
    require(h.get("体检说明") == ["部分图片未定位"], "缺图说明已变")
    require(h.get("未定位图片数") == remaining + len(images), "缺图数量已变")
    key = "## 恢复的原文配图"
    block = fields.get(key, key + "\n")
    for link in images:
        if "](" + link + ")" not in block:
            block = block.rstrip() + "\n\n![](" + link + ")\n"
    add_field(fields, key, block)
    if remaining:
        fields["@未定位图片数"] = yaml_line("未定位图片数", remaining)
    else:
        fields.pop("@未定位图片数")
        fields.pop("@体检说明")
        fields["@资料体检"] = yaml_line("资料体检", "可用")
    return assemble(fields)


def collect_images(plan):
    if not plan.db.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='waiting_images'"
    ).fetchone():
        return
    arrivals = defaultdict(list)
    for source, uid, expected in plan.db.execute(
        "SELECT source,uid,expected FROM waiting_images ORDER BY source,uid"
    ):
        doc = plan.where.get(uid)
        if doc in plan.writes and plan.current.get(doc) == expected:
            expected = digest(plan.writes[doc])
            plan.db.execute(
                "UPDATE waiting_images SET expected=? WHERE uid=? AND source=?",
                (expected, uid, source),
            )
        if source in plan.upstream:
            arrivals[uid].append((source, expected))
    for uid, rows in arrivals.items():
        doc = plan.where.get(uid)
        if not doc:
            for source, _ in rows:
                plan.hold(source, "补图目标已删除")
            continue
        original = plan.writes.get(doc)
        before = original if original is not None else plan.current_read(doc)
        if any(digest(before) != sha for _, sha in rows):
            for source, _ in rows:
                plan.hold(source, "补图目标已编辑，需核对")
            continue
        prior = set(plan.writes)
        changed = plan.changed.copy()
        plan.db.execute("SAVEPOINT images")
        try:
            restore_images(plan, uid, doc, before, rows)
        except (ValueError, UnicodeError) as error:
            plan.db.execute("ROLLBACK TO images")
            plan.changed = changed
            for p in set(plan.writes) - prior:
                del plan.writes[p]
            for source, _ in rows:
                plan.hold(source, str(error))
        finally:
            plan.db.execute("RELEASE images")


def restore_images(plan, uid, doc, before, rows):
    links = []
    for source, _ in rows:
        ext = PurePosixPath(source).suffix.lower()[1:]
        require(ext in ("png", "jpg", "jpeg", "webp", "gif"), "不支持的配图格式")
        links.append(plan.store_asset(source, doc, ext))
    remaining = plan.db.execute(
        "SELECT count(*) FROM waiting_images WHERE uid=?", (uid,)
    ).fetchone()[0] - len(rows)
    rebuilt = add_images(before.decode(), links, remaining).encode()
    plan.db.executemany(
        "DELETE FROM waiting_images WHERE source=? AND uid=?",
        [(source, uid) for source, _ in rows],
    )
    plan.db.execute("UPDATE waiting_images SET expected=? WHERE uid=?", (digest(rebuilt), uid))
    plan.count["recovered_images"] += len(rows)
    if doc not in plan.writes:
        plan.count["updated"] += 1
    plan.writes[doc] = rebuilt
