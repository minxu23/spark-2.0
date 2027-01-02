"""How much one Cloud member may store.

Sizes come from indexes on expressions. SQLite keeps those current on every write, whichever tool makes it,
so a total never reads the texts themselves and cannot drift from what is really stored.
"""
from .workspace import Problem, emit, require

OPERATIONS = {"storage", "storage_limit"}
# For members without a limit of their own, until the owner sets another one.
DEFAULT = 2 * 1024 ** 3
MOST = 1 << 50
# Reading goes on when the space is used up, so places, marks and notes may always take this much.
PERSONAL = 64 * 1024 ** 2
# The receipts of those requests are small, but nobody deletes them.
PERSONAL_RECEIPTS = 256 * 1024 ** 2
# Every row also takes space for its keys and indexes.
ROW = 512
SCHEMA = """
CREATE TABLE IF NOT EXISTS storage_limits(member TEXT PRIMARY KEY, bytes INTEGER NOT NULL);
"""
# What members write themselves: table, member, contents.
_OWN = (
    ("docs", "owner", ("title", "body")),
    ("jobs", "owner", ("payload", "transcript", "summary", "highlights")),
    ("writes", "owner", ("request", "result")),
    ("publications", "author", ("title", "text", "url", "picked")),
    ("reading_state", "member", ("content", "state")),
    ("earlier_marks", "member", ("quote", "note")),
    ("exact_marks", "member", ("quote", "before", "after", "note")),
    ("personal_state", "member", ("fields",)),
    ("personal_writes", "member", ("request", "result")),
    ("review_sessions", "member", ("snapshot",)),
    ("review_receipts", "member", ("request", "result")),
    ("subscription_sources", "owner", ("name", "url", "group_name")),
    ("digest_tasks", "owner", ("payload",)),
    ("digest_pages", "owner", ("items", "merged", "topics")),
    ("feed_history", "owner", ("id", "document")),
    ("feed_plans", "owner", ("version", "changes", "receipt")),
    ("investment_projects", "lead", ("data",)),
    ("investment_records", "author", ("data",)),
    ("investment_receipts", "member", ("request", "result")),
    ("research_tasks", "member", ("task",)),
)
# What belongs to one of those rows: table, key, contents, keys of the member's rows.
_PARTS = (
    ("assets", "doc", ("body",), "SELECT id FROM docs WHERE owner=:me"),
    ("reports", "id", ("sources",), "SELECT id FROM docs WHERE owner=:me"),
    ("job_captions", "job", ("body",), "SELECT id FROM jobs WHERE owner=:me"),
    ("job_steps", "job", ("key", "value"), "SELECT id FROM jobs WHERE owner=:me"),
    ("job_former", "job", ("transcript", "summary", "highlights", "body", "starts"), "SELECT id FROM jobs WHERE owner=:me"),
    ("article_steps", "doc", ("key", "value"), "SELECT id FROM docs WHERE owner=:me"),
    ("digest_steps", "task", ("key", "value"), "SELECT id FROM digest_tasks WHERE owner=:me"),
    ("job_media", "job", ("starts",), "SELECT id FROM jobs WHERE owner=:me"),
    ("publication_pictures", "publication", ("body",), "SELECT id FROM publications WHERE author=:me"),
    ("job_podcast", "job", ("audio", "captions"), "SELECT id FROM jobs WHERE owner=:me"),
    ("feed_audio", "source", ("audio", "captions"),
     "SELECT id FROM subscription_sources WHERE owner=:me UNION SELECT source FROM feed_single WHERE owner=:me"),
    ("meeting_talks", "source", ("video", "track"), "SELECT id FROM subscription_sources WHERE owner=:me"),
    ("feed_guid_aliases", "source", ("guid", "id"),
     "SELECT id FROM subscription_sources WHERE owner=:me UNION SELECT source FROM feed_single WHERE owner=:me"),
    ("feed_reuploads", "source", ("id", "first_id"), "SELECT id FROM subscription_sources WHERE owner=:me"),
    ("feed_items", "source", ("guid", "title", "url", "published"),
     "SELECT id FROM subscription_sources WHERE owner=:me UNION SELECT source FROM feed_single WHERE owner=:me"),
)


def _size(fields):
    return "+".join(f"coalesce(length(CAST({field} AS BLOB)),0)" for field in fields)


_NOTES = frozenset({"reading_state", "earlier_marks", "exact_marks", "personal_state"})
# Every request leaves one of these, also a request that makes room.
_RECEIPTS = frozenset({"writes", "personal_writes", "review_receipts", "investment_receipts"})


def _total(table, fields, where):
    # The index is named, because SQLite would otherwise pick a primary key at times and read every text.
    # Before 3.41 it also reads them for a sum over an indexed expression. LIMIT keeps the sum apart from the index.
    return table, f"SELECT count(*),sum(size) FROM (SELECT {_size(fields)} AS size FROM {table} INDEXED BY stored_{table} WHERE {where} LIMIT -1)"


def _totals():
    for table, member, fields in _OWN:
        yield _total(table, fields, f"{member}=:me")
    for table, key, fields, rows in _PARTS:
        yield _total(table, fields, f"{key} IN ({rows})")
    # A project keeps its own copy of a material. It counts for whoever added it.
    yield _total("investment_texts", ("body", "summary"),
                 "(project,digest) IN (SELECT project,digest FROM investment_materials WHERE owner=:me AND NOT withdrawn)")


_TOTALS = tuple(_totals())


def initialize(c):
    """The other tables must exist. Building the indexes reads an older database once."""
    c.execute(SCHEMA)
    for table, key, fields in (*_OWN, *(part[:3] for part in _PARTS), ("investment_texts", "project,digest", ("body", "summary"))):
        c.execute(f"CREATE INDEX IF NOT EXISTS stored_{table} ON {table}({key},{_size(fields)})")
    c.execute("CREATE INDEX IF NOT EXISTS investment_materials_by_owner ON investment_materials(owner,withdrawn,project,digest)")


def _sizes(c, member):
    sizes = {}
    for table, total in _TOTALS:
        rows, size = c.execute(total, dict(me=member)).fetchone()
        sizes[table] = rows * ROW + (size or 0)
    return sizes


def used(c, member):
    return sum(_sizes(c, member).values())


def _some(sizes, tables):
    return sum(sizes[table] for table in tables)


def common(c):
    row = c.execute("SELECT bytes FROM storage_limits WHERE member=''").fetchone()
    return row[0] if row else DEFAULT


def own(c, member):
    return bool(c.execute("SELECT 1 FROM storage_limits WHERE member=?", (member,)).fetchone())


def limit(c, member):
    """None when nothing limits this account: every account on Team, and the owner, who sets the limits."""
    if (c.execute("SELECT mode FROM space").fetchone()[0] != "cloud"
            or c.execute("SELECT 1 FROM members WHERE id=? AND role='owner'", (member,)).fetchone()):
        return None
    row = c.execute("SELECT bytes FROM storage_limits WHERE member=?", (member,)).fetchone()
    return row[0] if row else common(c)


def measure(c, member, op):
    """The state before a write, for `settle`."""
    allowed = limit(c, member)
    return None if allowed is None else (member, op, allowed, _sizes(c, member), c.total_changes)


def settle(c, before):
    """Refuse a write that goes over the limit. Making room and reading on are always possible."""
    if before is None:
        return
    member, op, allowed, earlier, changes = before
    if c.total_changes == changes:
        return
    now, total = _sizes(c, member), sum(earlier.values())
    if sum(now.values()) <= max(allowed, total):
        return
    if op in ("reading_save", "personal_patch", "mark_read", "topic_merge", "topic_restore"):
        fits = _some(now, _NOTES) <= PERSONAL and now["personal_writes"] <= PERSONAL_RECEIPTS
    else:
        # Notes on paragraphs that were removed are kept, which takes some space again.
        apart = _RECEIPTS | _NOTES
        fits = (sum(now.values()) - _some(now, apart) < total - _some(earlier, apart)
                and _some(now, _NOTES) <= max(PERSONAL, _some(earlier, _NOTES)))
    if not fits:
        raise Problem(413, "storage_limit", used=total, limit=allowed)


def room(c, member):
    """What this member can still add, or None without a limit."""
    allowed = limit(c, member)
    return None if allowed is None else max(0, allowed - used(c, member))


def full(c, member):
    return room(c, member) == 0


def call(c, op, user, data, now):
    me = user["id"]
    if op == "storage":
        require(not data)
        return dict(used=used(c, me), limit=limit(c, me))
    require(user["role"] == "owner", 403, "owner_only")
    require(set(data) in ({"bytes"}, {"id", "bytes"}))
    size, target = data["bytes"], data.get("id", "")
    require(size is None or type(size) is int and 0 <= size <= MOST)
    if "id" in data:
        require(isinstance(target, str) and c.execute("SELECT 1 FROM members WHERE id=? AND role!='owner'", (target,)).fetchone(),
                404, "unknown_member")
    if size is None:
        c.execute("DELETE FROM storage_limits WHERE member=?", (target,))
    else:
        c.execute("INSERT OR REPLACE INTO storage_limits VALUES(?,?)", (target, size))
    emit(c, me, op, target, at=now)
    return dict(id=target, limit=limit(c, target) if target else common(c))
