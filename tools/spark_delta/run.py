"""Explicit preview token, crash journal, checked rollback. No writes to the old vault."""

from __future__ import annotations

import fcntl
import json
import os
import shutil
import sqlite3
import stat
import tempfile
import uuid
from contextlib import closing, contextmanager
from pathlib import Path

from .engine import Plan
from .markdown import digest, pack
from .store import check_root, read, require, resolve, separate


@contextmanager
def locked(state):
    check_root(state)
    require(
        not state.stat().st_mode & 0o077 and state.stat().st_uid == os.getuid(),
        "数据库目录必须由本人私有",
    )
    file = state / "ledger.sqlite3"
    require(
        file.is_file() and not file.is_symlink() and file.stat().st_nlink == 1, "缺少独立迁移数据库"
    )
    with os.fdopen(
        os.open(state / "lock", os.O_CREAT | os.O_WRONLY | os.O_NOFOLLOW, 0o600), "wb"
    ) as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        db = sqlite3.connect(file)
        try:
            config = dict(db.execute("SELECT key,value FROM config"))
            require(config["format"] == "1", "需要兼容版本的基线")
            old, new = Path(config["source"]), Path(config["target"])
            separate(old, new, state)
            yield db, old, new
        finally:
            db.close()


def safe_write(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, path)


def status(root, path):
    f = resolve(root, path)
    if not f.exists():
        return None
    require(f.is_file() and f.stat().st_nlink == 1, "拒绝改写链接文件")
    return digest(read(root, path))


def replace_checked(root, path, prior, data, mode=0o600):
    dest = resolve(root, path)
    dest.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.NamedTemporaryFile(prefix=".spark-stage-", dir=dest.parent, delete=False) as tmp:
        os.fchmod(tmp.fileno(), mode & 0o777)
        tmp.write(data)
        tmp.flush()
        os.fsync(tmp.fileno())
    temp = Path(tmp.name)
    try:
        require(status(root, path) == prior, "预览后文稿发生变化，终止写入")
        if prior is None:
            os.link(temp, dest)
        else:
            os.replace(temp, dest)
    finally:
        temp.unlink(missing_ok=True)


def save_review(folder, plan):
    if plan.review:
        safe_write(folder / "pending.json", pack(plan.review).encode())
    if plan.conflicts:
        safe_write(
            folder / "conflicts.diff",
            "\n".join(f"\n{uid}  {key}\n{d}" for uid, key, d in plan.conflicts).encode(),
        )


def prepare(folder, plan):
    folder.mkdir(mode=0o700)
    # Backup just the metadata ledger. File bytes are kept only for touched paths.
    # The caller has a transaction. Use a distinct read connection to see the last commit.
    with (
        closing(sqlite3.connect(folder / "before.sqlite3")) as snapshot,
        closing(sqlite3.connect(folder.parent / "ledger.sqlite3")) as prior,
    ):
        prior.backup(snapshot)
    changes = []
    for i, (path, b) in enumerate(sorted(plan.writes.items(), key=lambda x: x[0].endswith(".md"))):
        sha = plan.current.get(path)
        require(status(plan.new, path) == sha, "提交前新库已变化")
        mode = 0o600
        if sha:
            old = plan.current_read(path)
            safe_write(folder / f"{i}.before", old)
            mode = stat.S_IMODE(resolve(plan.new, path).stat().st_mode)
        changes.append([path, sha, digest(b), mode])
    save_review(folder, plan)
    safe_write(folder / "edits.json", pack(changes).encode())
    safe_write(folder / "pending", b"ready")
    return changes


def restore(folder, new, partial=False):
    changes = json.loads((folder / "edits.json").read_text())
    for i, (p, before, after, mode) in enumerate(changes):
        actual = status(new, p)
        require(actual == after or partial and actual == before, "批次后文稿已变化，拒绝覆盖新修改")
        if before:
            require(digest((folder / f"{i}.before").read_bytes()) == before, "批次备份校验失败")
    safe_write(folder / "pending", b"undo")
    for i in reversed(range(len(changes))):
        p, before, after, mode = changes[i]
        if status(new, p) == before:
            continue
        require(status(new, p) == after, "恢复时目标已变化")
        if before is None:
            # Retain the generated file outside the vault instead of permanently deleting it.
            shutil.move(str(resolve(new, p)), str(folder / f"{i}.returned"))
        else:
            replace_checked(new, p, after, (folder / f"{i}.before").read_bytes(), mode)
        require(status(new, p) == before, "批次恢复失败")


def rollback(state, batch, recover=False):
    with locked(state) as (db, _, new):
        require(uuid.UUID(batch).hex == batch, "批次号无效")
        folder = state / batch
        check_root(folder)
        latest = db.execute("SELECT id FROM batches ORDER BY rowid DESC LIMIT 1").fetchone()
        pending = folder / "pending"
        require(
            not (folder / "undone").exists()
            and (
                latest == (batch,)
                or recover
                and pending.exists()
                and not db.execute("SELECT 1 FROM batches WHERE id=?", (batch,)).fetchone()
            ),
            "只能从最后一个批次恢复",
        )
        require(recover == pending.exists(), "请按实际批次状态选择恢复或回滚")
        require((folder / "before.sqlite3").is_file(), "缺少批次数据库")
        with closing(sqlite3.connect(folder / "before.sqlite3")) as before:
            require(
                before.execute("PRAGMA integrity_check").fetchone()[0] == "ok", "回滚基线校验失败"
            )
            restore(folder, new, recover)
            before.backup(db)
        pending.rename(folder / "undone")
        return {"rolled_back": batch}


def conflict_list(state, keep=None):
    """Acknowledge one reviewed field by batch, without rewriting its document."""
    with locked(state) as (db, _, new):
        require(not list(state.glob("*/pending")), "请先恢复中断的批次")
        if keep is not None:
            _, uid, _ = keep
            row = db.execute("SELECT path FROM docs WHERE uid=? AND deleted=0", (uid,)).fetchone()
            require(row and resolve(new, row[0]).is_file(), "请先核对目标文稿")
            with db:
                changed = db.execute(
                    "DELETE FROM conflicts WHERE batch=? AND uid=? AND field=?", keep
                )
                require(changed.rowcount == 1, "冲突已变化，重新查看 conflicts")
        return [
            {"batch": b, "uid": u, "field": k, "path": p}
            for b, u, k, p in db.execute(
                "SELECT batch,uid,field,path FROM conflicts JOIN docs USING(uid) ORDER BY batch,uid,field"
            )
        ]


def links(state, output):
    """Write down which article each old text became, so that Spark can take its own records along.

    Spark keeps reading positions, marks and what the phones have by path. It reads this list once, when
    the new library is opened in place of the old one. Neither library is written to."""
    with locked(state) as (db, old, new):
        require(not list(state.glob("*/pending")), "请先恢复中断的批次")
        folder = output.parent
        require(output.is_absolute() and folder.resolve() == folder and folder.is_dir(), "输出目录不存在或含链接")
        require(not any(root == folder or root in folder.parents for root in (old, new)), "对照表不能放进资料库")
        plan = Plan(db, old, new, uuid.uuid4().hex).run()
        db.rollback()
        require(not plan.writes, "旧库还有内容没有补进新库，请先执行 apply")
        present = {uid for uid, path in db.execute("SELECT uid,path FROM docs") if resolve(new, path).is_file()}
        numbers, skipped = {}, []
        for (path,) in db.execute("SELECT path FROM sources WHERE uid IS NULL AND absent=0 ORDER BY path"):
            if path.endswith(".md"):
                skipped.append(path)
        unassigned = len(skipped)
        for path, uid in db.execute("SELECT path,uid FROM sources WHERE uid IS NOT NULL ORDER BY path"):
            if not path.endswith(".md"):
                continue
            if uid in present:
                numbers[path] = uid
            else:
                skipped.append(path)
        # Spark remembers a page for a PDF and nothing for other files.
        files = {
            path: json.loads(places)
            for path, places in db.execute("SELECT path,destinations FROM assets ORDER BY path")
            if path.lower().endswith(".pdf")
        }
        data = {"version": 1, "from": str(old), "to": str(new), "numbers": numbers, "files": files, "skipped": skipped}
        safe_write(output, pack(data).encode())
        return {
            "texts": len(numbers),
            "articles": len(set(numbers.values())),
            "missing_in_new": len(skipped) - unassigned,
            "unassigned": unassigned,
            "pdfs": len(files),
        }


def run(state, token=None):
    with locked(state) as (db, old, new):
        require(not list(state.glob("*/pending")), "上批次中断，请先执行 recover")
        db.execute("BEGIN IMMEDIATE")
        batch = uuid.uuid4().hex
        plan = Plan(db, old, new, batch).run()
        preview = plan.fingerprint()
        result = plan.summary() | {"preview": preview}
        if token is None:
            db.rollback()
            result["files"] = sorted(plan.writes)
            if plan.review or plan.conflicts:
                folder = state / ("preview-" + preview[:16])
                folder.mkdir(exist_ok=True, mode=0o700)
                save_review(folder, plan)
                result["review"] = folder.name
            return result
        require(token == preview, "变更与预览不一致，请重新预览")
        if not db.total_changes and not plan.writes:
            db.rollback()
            return result | {"batch": None}
        return commit(state, db, plan, result)


def commit(state, db, plan, result):
    """Commit one preflighted plan while holding the ledger lock and transaction."""
    batch, new = plan.batch, plan.new
    folder = state / batch
    changes = prepare(folder, plan)
    try:
        for p, sha, after, mode in changes:
            replace_checked(new, p, sha, plan.writes[p], mode)
            require(status(new, p) == after, "写入后校验失败")
        db.execute("INSERT INTO batches VALUES(?,?)", (batch, pack(result)))
        db.commit()
    except BaseException:
        db.rollback()
        restore(folder, new, True)
        (folder / "pending").rename(folder / "undone")
        raise
    (folder / "pending").rename(folder / "committed")
    return result | {"batch": batch}
