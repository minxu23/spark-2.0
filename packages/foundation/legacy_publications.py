"""停服后导入可信的单文件快照。管理员须先独立核实两端账号属于同一人。"""
import argparse
import fcntl
import os
from pathlib import Path
import re
import sqlite3
import sys
import time
from contextlib import closing

from .workspace import emit, uid


class Refused(Exception):
    pass


def check(ok, message):
    if not ok:
        raise Refused(message)


def regular(path):
    check(not any(p.is_symlink() for p in (path, *path.parents))
          and path.is_file() and path.stat().st_nlink == 1, "文件不存在或路径不安全")


def snapshot(path):
    regular(path)
    check(not any(os.path.lexists(str(path) + suffix)
                  for suffix in ("-wal", "-shm", "-journal")), "请先生成独立快照")
    with path.open("rb") as stream:
        header = stream.read(20)
        check(header.startswith(b"SQLite format 3\0") and header[18:] == b"\x01\x01",
              "拒绝 WAL 或无效快照")


def rows(src, account):
    # 旧库没有文章索引。只取已发布的广场标题，不解析或打开 path。
    query = """
        SELECT n.kind,n.id,n.path,s.title,n.quote,n.text,
               coalesce(n.published_at,n.created_at) AS published,0
        FROM public_notes n LEFT JOIN square_items s ON s.path=n.path AND s.status='active'
        WHERE n.account_id=? AND n.visibility='public' AND n.kind IN ('note','reflection')
        UNION ALL
        SELECT 'recommendation',r.id,r.path,s.title,'',r.note,r.first_at,coalesce(r.withdrawn_at,0)
        FROM recommendations r LEFT JOIN square_items s ON s.path=r.path AND s.status='active'
        WHERE r.account_id=? AND r.hidden_at IS NULL
    """
    for kind, key, path, title, quote, body, created, withdrawn in src.execute("""
            SELECT * FROM (""" + query + """) p
            WHERE NOT EXISTS (SELECT 1 FROM recommend_blocks b WHERE b.path=p.path)
              AND NOT EXISTS (SELECT 1 FROM square_items s WHERE s.path=p.path
                              AND s.status='hidden')
            ORDER BY p.published DESC, p.kind ASC, p.id ASC""", (account, account)):
        title = title or Path(path).stem
        if kind == "note" and quote:
            body = quote + "\n\n" + body
        check(key and title and type(created) is int and created > 0
              and type(withdrawn) is int and withdrawn >= 0, "历史记录无效")
        yield kind, key, title, body, created, withdrawn


def transfer(src, dst, account, member, apply):
    now = int(time.time())
    check(dst.execute("SELECT mode FROM space").fetchall() == [('cloud',)], "仅限 Cloud")
    check(dst.execute("""SELECT 1 FROM members WHERE id=? AND role IN ('owner','member')
        AND active=1 AND (expires=0 OR expires>?)
        AND NOT EXISTS (SELECT 1 FROM account_deletions WHERE member=members.id)""",
                      (member, now)).fetchone(), "目标成员不可用")
    author = src.execute("""SELECT nickname FROM accounts WHERE id=? AND status='active'
        AND role IN ('user','editor') AND disabled_at IS NULL AND closing_at IS NULL
        AND closing_by IS NULL AND purging_at IS NULL AND closed_at IS NULL""", (account,)).fetchone()
    check(author and author[0] and author[0].strip(), "旧账号不可用或缺少署名")
    history = dst.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='legacy_publications'").fetchone()
    if not history and apply:
        from . import publications
        publications.initialize(dst)
        history = True
    bound = dst.execute("""SELECT 1 FROM sqlite_master WHERE type='table'
                          AND name='legacy_publication_bindings'""").fetchone()
    links = []
    if bound:
        links = dst.execute("""SELECT account,member FROM legacy_publication_bindings
                            WHERE account=? OR member=?""", (account, member)).fetchall()
        check(not links or links == [(account, member)], "账号绑定冲突")
    if history and not links:
        check(not dst.execute("SELECT 1 FROM legacy_publications WHERE author=? LIMIT 1",
                              (member,)).fetchone(), "成员历史缺少绑定")
    if apply:
        dst.execute("""CREATE TABLE IF NOT EXISTS legacy_publication_bindings(
            account TEXT PRIMARY KEY NOT NULL, member TEXT UNIQUE NOT NULL REFERENCES members(id))""")
        if not links:
            dst.execute("INSERT INTO legacy_publication_bindings VALUES(?,?)", (account, member))
    # A later hide or privacy change overrides the archived text. Never resurrect
    # a suppressed record by replaying an older snapshot. Missing rows alone do
    # not establish deletion, as the administrator may have an older backup.
    if apply and links:
        for kind, key, withdrawn in src.execute("""
            SELECT kind,id,withdrawn FROM (
                SELECT kind,id,path,visibility<>'public' AS hidden,0 AS withdrawn
                FROM public_notes WHERE account_id=? AND kind IN ('note','reflection')
                UNION ALL
                SELECT 'recommendation',id,path,hidden_at IS NOT NULL,coalesce(withdrawn_at,0)
                FROM recommendations WHERE account_id=?
            ) p WHERE hidden OR EXISTS (SELECT 1 FROM recommend_blocks WHERE path=p.path)
                OR EXISTS (SELECT 1 FROM square_items WHERE path=p.path AND status='hidden')
        """, (account,account)):
            dst.execute("""UPDATE legacy_publications SET suppressed=1,title='',text='',nickname='',
                        withdrawn=CASE WHEN withdrawn=0 THEN ? ELSE withdrawn END
                        WHERE author=? AND source_kind=? AND source_id=?""",
                        (withdrawn,member,kind,key))
    added = skipped = 0
    for kind, key, title, body, created, withdrawn in rows(src, account):
        previous = history and dst.execute("""SELECT author,withdrawn FROM legacy_publications
            WHERE source_kind=? AND source_id=?""", (kind, key)).fetchone()
        if previous:
            check(previous[0] == member and bound and links, "历史归属冲突")
            # Older snapshots must never undo a known withdrawal.
            if apply and withdrawn and not previous[1]:
                dst.execute("""UPDATE legacy_publications SET withdrawn=?
                              WHERE source_kind=? AND source_id=? AND author=?""",
                            (withdrawn, kind, key, member))
            skipped += 1
            continue
        if apply:
            dst.execute("""INSERT INTO legacy_publications
                (id,author,source_kind,source_id,title,text,nickname,created,withdrawn)
                VALUES(?,?,?,?,?,?,?,?,?)""",
                        (uid(), member, kind, key, title, body, author[0], created, withdrawn))
        added += 1
    if apply:
        from . import nicknames
        nicknames.initialize(dst)
        if not nicknames.keep(dst, member, author[0], now):
            print("这个署名在新服务里已归其他成员或为保留名称，本人不能继续使用。需要时请管理员在「成员管理」里更改昵称归属。")
        emit(dst, "admin-cli", "legacy_publications_import", member, at=now)
    return added, skipped


def migrate(source, state, account, member, apply=False):
    check(all(re.fullmatch(r"[A-Za-z0-9_-]{1,128}", v) for v in (account, member)), "账号标识无效")
    source, state = Path(source).absolute(), Path(state).absolute()
    db, lock = state / "service.sqlite", state / "service.lock"
    regular(db)
    regular(lock)
    check(state.stat().st_uid == os.getuid() and not state.stat().st_mode & 0o077,
          "需要私有服务目录")
    snapshot(source)
    check(not source.samefile(db) and not source.samefile(lock), "快照路径冲突")
    with lock.open("rb") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        mode = "rw" if apply else "ro"
        with closing(sqlite3.connect(source.as_uri() + "?mode=ro&immutable=1", uri=True)) as src, \
                closing(sqlite3.connect(db.as_uri() + "?mode=" + mode, uri=True)) as dst, dst:
            for conn in (src, dst):
                conn.execute("PRAGMA trusted_schema=OFF")
                conn.execute("PRAGMA temp_store=MEMORY")
            dst.execute("PRAGMA foreign_keys=ON")
            dst.execute("BEGIN IMMEDIATE" if apply else "BEGIN")
            result = transfer(src, dst, account, member, apply)
            snapshot(source)
            return result


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.exit(2, "参数错误，请查看 --help\n")


def main():
    parser = Parser(description=__doc__, allow_abbrev=False)
    for name in ("source", "state", "account", "member"):
        parser.add_argument("--" + name, required=True)
    parser.add_argument("--apply", action="store_true", help="提交绑定与历史，默认只预览")
    args = parser.parse_args()
    try:
        added, skipped = migrate(**vars(args))
    except Refused as exc:
        print(exc, file=sys.stderr)
        return 1
    except (OSError, sqlite3.Error, ValueError, TypeError, AttributeError):
        print("迁移失败，请检查停服状态、快照和服务表结构", file=sys.stderr)
        return 1
    print("已执行" if args.apply else "预览", f"新增 {added}，已存在 {skipped}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
