"""Build an offline baseline from verified V42 records and two read-only trees."""

from __future__ import annotations

import json
import os
import sqlite3
import stat
import tempfile
import time
import zlib
from pathlib import Path, PurePosixPath

from .markdown import aliases, digest, legacy, marks, nfc, pack, parts

ROOTS = ("Spark", "Podcast", "高价值文章", "高价值论文")
EXCLUDE = {"保险箱", "废纸篓", "回收站", "test_valut", "spark.cloud.admin"}
SIDES = {".tags.json", ".manifest.json", ".remarks.json"}
SCHEMA = """
CREATE TABLE config(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE sources(path TEXT PRIMARY KEY, sha TEXT, uid TEXT, fields BLOB, absent INTEGER DEFAULT 0);
CREATE INDEX by_target ON sources(uid);
CREATE TABLE docs(uid TEXT PRIMARY KEY, path TEXT, base BLOB, identities TEXT, deleted INTEGER DEFAULT 0);
CREATE TABLE assets(path TEXT PRIMARY KEY, destinations TEXT);
CREATE TABLE verified(path TEXT PRIMARY KEY, sha TEXT);
CREATE TABLE batches(id TEXT PRIMARY KEY, summary TEXT);
CREATE TABLE conflicts(uid TEXT, field TEXT, incoming TEXT, batch TEXT, PRIMARY KEY(uid,field));
"""


def require(ok, msg):
    if not ok:
        raise ValueError(msg)


def compress(obj):
    return zlib.compress(pack(obj).encode(), 2)


def unpack(b):
    return json.loads(zlib.decompress(b)) if b else {}


def check_root(root):
    require(root.is_absolute() and root.resolve() == root and root.is_dir(), "目录不存在或含链接")
    require(not any(x in EXCLUDE for x in root.parts), "受保护的路径")


def separate(old, new, state):
    for a in (old, new, state):
        check_root(a)
        for b in (old, new, state):
            if a is not b:
                require(a != b and a not in b.parents, "新旧资料和迁移数据库须分开放置")


def blocked(name, source=False):
    return (
        name in EXCLUDE
        or name in ("", ".", "..")
        or (name.startswith(".") and not (source and name in SIDES))
    )


def resolve(root, rel, source=False):
    p = PurePosixPath(rel)
    require(
        not p.is_absolute() and p.parts and all(not blocked(k, source) for k in p.parts),
        "拒绝越界或隐藏路径",
    )
    if source:
        require(p.parts[0] in ROOTS, "来源不在本轮范围内")
    f = root / p
    require(f.resolve() == f and not f.is_symlink(), "拒绝符号链接")
    return f


def read(root, rel, source=False):
    f = resolve(root, rel, source)
    with os.fdopen(os.open(f, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
        st = os.fstat(stream.fileno())
        require(
            stat.S_ISREG(st.st_mode)
            and not getattr(st, "st_flags", 0) & (getattr(stat, "UF_HIDDEN", 0) | 0x40000000),
            "只读取可用本地文件",
        )
        data = stream.read()
        after = f.stat()
        require(
            (after.st_ino, after.st_size, after.st_mtime_ns)
            == (st.st_ino, len(data), st.st_mtime_ns),
            "扫描时文件发生变化",
        )
        return data


def scan(root, source=False):
    def fail(exc):
        raise exc

    result = {}
    found = set()
    for base in [root / k for k in ROOTS] if source else [root]:
        check_root(base)
        for current, dirs, files in os.walk(base, onerror=fail):
            for name in dirs[:] + files:
                f = Path(current) / name
                if blocked(name, source and name in files) or (
                    getattr(f.lstat(), "st_flags", 0) & getattr(stat, "UF_HIDDEN", 0)
                ):
                    if name in dirs:
                        dirs.remove(name)
                    continue
                require(not f.is_symlink(), "发现符号链接，本次未写入")
                if name in dirs:
                    continue
                rel = nfc(f.relative_to(root))
                require(rel.casefold() not in found, "存在同名文件，停止本次操作")
                found.add(rel.casefold())
                result[rel] = digest(read(root, rel, source))
    return result


def source_marks(item):
    return compress({k: digest(v) for k, v in item.fields.items()})


def initialize(old, new, state, records):
    """Refuse to adopt local edits as an earlier ancestor."""
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    separate(old, new, state)
    require(not (state / "ledger.sqlite3").exists(), "已存在基线，不能重复初始化")
    load = lambda p: json.loads(p.read_text())
    before = load(records / "inventory.json")
    r = records / "当前迁移记录"
    mapping = load(r / "library-mapped.json")
    assets = load(r / "library-assets.json")
    expected = load(r / "verified.json")
    manifest = load(r / "library-manifest.json")
    require(
        scan(old, True) == {k: v[3] for k, v in before.items()},
        "旧库与迁移记录有差异，请使用匹配快照",
    )
    require(scan(new) == expected, "新库与迁移记录有差异，不能将人工修改当作原始基线")
    require(set(mapping) == {p for p in before if p.endswith(".md")}, "缺少文档映射")
    require(
        set(assets) <= before.keys()
        and all(x in expected for paths in assets.values() for x in paths),
        "附件映射已失效",
    )
    ids = {}
    sections = 0
    issued = {}
    fallback = 0
    with tempfile.TemporaryDirectory(dir=state) as scratch:
        path = Path(scratch) / "seed"
        db = sqlite3.connect(path)
        try:
            db.executescript(SCHEMA)
            db.executemany(
                "INSERT INTO config VALUES(?,?)",
                [
                    ("format", "1"),
                    ("source", str(old)),
                    ("target", str(new)),
                    ("created", str(int(time.time()))),
                ],
            )
            for p in sorted(expected):
                if not p.endswith(".md"):
                    continue
                b = read(new, p)
                require(digest(b) == expected[p], "建立基线时新库已变化")
                h, fields = parts(b.decode())
                uid = str(h["spark_id"])
                require(
                    uid and (p == "index.md" or manifest[p]["h"]["spark_id"] == uid),
                    "文档身份与记录不同",
                )
                keys = aliases(h, fields.get("## 正文", ""))
                db.execute(
                    "INSERT INTO docs VALUES(?,?,?,?,0)",
                    (uid, p, compress(marks(fields)), pack(sorted(keys))),
                )
                ids[p] = uid
                issued[uid] = keys
                sections += len(fields)
            for p, info in before.items():
                uid = ids[mapping[p]] if p in mapping else None
                signature = None
                if uid and mapping[p] != "index.md":
                    raw = read(old, p, True)
                    require(digest(raw) == info[3], "建立基线时旧库已变化")
                    try:
                        item = legacy(p, raw.decode())
                    except (ValueError, TypeError, KeyError, IndexError, AttributeError):
                        fallback += 1
                    else:
                        signature = source_marks(item)
                        issued[uid].update(item.keys)
                db.execute("INSERT INTO sources VALUES(?,?,?,?,0)", (p, info[3], uid, signature))
            db.executemany(
                "UPDATE docs SET identities=? WHERE uid=?",
                ((pack(sorted(v)), k) for k, v in issued.items()),
            )
            db.executemany(
                "INSERT INTO assets VALUES(?,?)", ((p, pack(v)) for p, v in assets.items())
            )
            db.executemany("INSERT INTO verified VALUES(?,?)", expected.items())
            links = r / "library-links.json"
            if links.is_file():
                from .quality import seed_images

                seed_images(db, load(links), mapping, manifest, expected, old)
            db.commit()
            require(
                db.execute("PRAGMA integrity_check").fetchone()[0] == "ok", "迁移数据库未通过校验"
            )
        finally:
            db.close()
        os.chmod(path, 0o600)
        os.link(path, state / "ledger.sqlite3")
    return {
        "old": len(before),
        "mapped": len(mapping),
        "current": len(expected),
        "documents": len(ids),
        "asset_sources": len(assets),
        "sections": sections,
        "unparsed": fallback,
    }
