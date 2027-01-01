"""Keep withdrawals in force after an older backup is restored.

A backup brings back content. It must not bring back access that was withdrawn after it was made:
removed members, replaced credentials, unpaired devices, ended shares and withdrawn public posts.
"""
from contextlib import closing
import sqlite3

# Rows that give access or count in public. Whatever the previous data no longer had stays gone.
_GONE = {
    "devices": ("id", "secret"),
    "investment_members": ("project", "member"),
    "relays": ("id", "secret"),
    "public_counting": ("member", "item", "kind", "resource"),
    "public_highlights": ("item", "digest", "member"),
}
_STATEMENTS = """
INSERT OR IGNORE INTO retired_tokens SELECT token FROM previous.retired_tokens;
INSERT OR IGNORE INTO retired_tokens SELECT m.token FROM members m JOIN previous.members p USING(id) WHERE m.token!=p.token;
UPDATE members SET active=p.active,expires=p.expires,token=CASE WHEN members.id='owner' THEN members.token ELSE p.token END
  FROM previous.members p WHERE p.id=members.id;
UPDATE member_versions SET rev=max(member_versions.rev,p.rev) FROM previous.member_versions p WHERE p.id=member_versions.id;
UPDATE invites SET closed=1 WHERE secret NOT IN (SELECT secret FROM previous.invites WHERE NOT closed);
INSERT INTO restores VALUES(lower(hex(randomblob(16))));
UPDATE research_tasks SET state='refused',refusal='consent',number=number+1 WHERE state IN ('waiting','running','paused');
DELETE FROM pairing;
DELETE FROM pair_requests;
DELETE FROM handoff_refs;
DELETE FROM account_deletions WHERE member IN (SELECT id FROM previous.members);
INSERT INTO account_deletions(member,due,frozen) SELECT member,due,frozen FROM previous.account_deletions
  WHERE member IN (SELECT id FROM members);
DELETE FROM grants WHERE NOT EXISTS (SELECT 1 FROM previous.grants g JOIN previous.docs p ON p.id=g.doc JOIN docs d ON d.id=g.doc
  WHERE g.doc=grants.doc AND g.member=grants.member AND p.rev=d.rev);
UPDATE grants SET expires=min(grants.expires,g.expires) FROM previous.grants g WHERE g.doc=grants.doc AND g.member=grants.member;
UPDATE docs SET team=0 WHERE team AND NOT EXISTS (SELECT 1 FROM previous.docs p WHERE p.id=docs.id AND p.rev=docs.rev AND p.team);
DELETE FROM investment_members WHERE project IN (SELECT id FROM previous.investment_projects);
INSERT INTO investment_members(project,member,name,access,duties) SELECT project,member,name,access,duties
  FROM previous.investment_members WHERE project IN (SELECT id FROM investment_projects);
UPDATE investment_projects SET lead=p.lead FROM previous.investment_projects p WHERE p.id=investment_projects.id;
UPDATE investment_materials SET withdrawn=p.withdrawn,excerpts=p.excerpts,viewers=p.viewers,model=p.model,export=p.export
  FROM previous.investment_materials p WHERE p.project=investment_materials.project AND p.id=investment_materials.id;
DELETE FROM investment_texts WHERE NOT EXISTS (SELECT 1 FROM investment_materials m
  WHERE m.project=investment_texts.project AND m.digest=investment_texts.digest AND NOT m.withdrawn);
"""
_PUBLIC = """
UPDATE publications SET withdrawn=p.withdrawn,hidden=p.hidden FROM previous.publications p WHERE p.id=publications.id;
UPDATE legacy_publications SET withdrawn=p.withdrawn,suppressed=p.suppressed,title=p.title,text=p.text,nickname=p.nickname
  FROM previous.legacy_publications p WHERE p.id=legacy_publications.id;
INSERT OR REPLACE INTO nicknames SELECT * FROM previous.nicknames;
DELETE FROM storage_limits;
INSERT INTO storage_limits SELECT * FROM previous.storage_limits;
UPDATE public_sources SET active=0 WHERE id IN (SELECT id FROM previous.public_sources WHERE NOT active);
"""


def settle(space, previous):
    """Compare with the data in use before the restore. Return whether it was the same workspace and who stays removed."""
    with closing(sqlite3.connect(space.path, timeout=10)) as c:
        c.execute("ATTACH ? AS previous", (str(previous),))
        with c:
            c.execute("BEGIN IMMEDIATE")
            if c.execute("SELECT id FROM identity").fetchall() != c.execute("SELECT id FROM previous.identity").fetchall():
                return dict(same=False, removed=0)
            removed = c.execute("""SELECT count(*) FROM members JOIN previous.members p USING(id)
                                   WHERE members.active AND NOT p.active""").fetchone()[0]
            tables = {row[0] for row in c.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            for statement in (_STATEMENTS + (_PUBLIC if space.mode == "cloud" else "")).split(";"):
                c.execute(statement)
            for table, columns in _GONE.items():
                if table in tables:
                    same = " AND ".join(f"p.{name}={table}.{name}" for name in columns)
                    c.execute(f"DELETE FROM {table} WHERE NOT EXISTS (SELECT 1 FROM previous.{table} p WHERE {same})")
            return dict(same=True, removed=removed)
