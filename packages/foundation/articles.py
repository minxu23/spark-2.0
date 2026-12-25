"""Summary and translation of a member's own articles, written into the article by the member's own model.

The original stays word for word. The summary stands above it and each translation below its paragraph,
in the form that every reader already knows from the phone.
"""
import json
import re
import time

from . import reading, reports, storage
from .member_models import chosen, name
from .workspace import Problem, emit, fingerprint, require, string, uid

OPERATIONS = {"articles", "article_organize", "article_cancel"}
SCHEMA = """
CREATE TABLE IF NOT EXISTS article_tasks(doc TEXT PRIMARY KEY REFERENCES docs(id), owner TEXT NOT NULL,
    state TEXT NOT NULL CHECK(state IN ('queued','running','failed','done')), choice TEXT NOT NULL, error TEXT NOT NULL DEFAULT '',
    run TEXT NOT NULL DEFAULT '', created INTEGER NOT NULL, updated INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS article_tasks_open ON article_tasks(created) WHERE state IN ('queued','running');
CREATE INDEX IF NOT EXISTS article_tasks_by_owner ON article_tasks(owner,updated);
CREATE TABLE IF NOT EXISTS article_steps(doc TEXT REFERENCES docs(id), key TEXT, value TEXT NOT NULL, PRIMARY KEY(doc,key));
"""
SHORTEST, LONGEST = 200, 400_000
MOST_OPEN = 300
LISTED = 100
_WRITER = re.compile(r"^\*由 [^\n]*\*$", re.M)
_MADE = re.compile(r"^\*由 [^\n]*\*[ \t]*$.*?^## 原文[ \t]*$", re.M | re.S)


def unfit(body):
    """Why this text cannot be worked on, or an empty string."""
    body = reading.normalized(body)
    if _MADE.search(body):
        return "already_organized"
    size = len(body.strip())
    return "article_short" if size < SHORTEST else "article_long" if size > LONGEST else ""


def shared(c, doc, now):
    return bool(c.execute("""SELECT 1 FROM docs d WHERE d.id=? AND (d.team OR EXISTS
                             (SELECT 1 FROM grants g WHERE g.doc=d.id AND g.expires>?))""", (doc, now)).fetchone())


def _own(c, member, doc, now):
    """The article, if its owner may read it. A report closes when others withdraw what it quotes."""
    row = c.execute("""SELECT * FROM docs WHERE id=? AND owner=? AND NOT EXISTS (SELECT 1 FROM trash WHERE doc=docs.id)""",
                    (doc, member)).fetchone()
    return row if row and not reports.closed(c, doc, member, False, now) else None


def _open(c, member):
    return c.execute("SELECT count(*) FROM article_tasks WHERE owner=? AND state IN ('queued','running')", (member,)).fetchone()[0]


def agreed(space, c, member, model):
    """The member's choice, if it still is the model that the member was shown."""
    choice = chosen(space, c, member)
    require(choice and choice["model"] == model, 409, "terms_changed")
    return choice


def enqueue(space, c, member, doc, model, now):
    choice = agreed(space, c, member, model)
    c.execute("""INSERT INTO article_tasks(doc,owner,state,choice,created,updated) VALUES(?,?,'queued',?,?,?)
                 ON CONFLICT(doc) DO UPDATE SET owner=excluded.owner,state='queued',choice=excluded.choice,error='',run='',
                 created=excluded.created,updated=excluded.updated""", (doc, member, name(choice), now, now))


def collected(space, c, member, doc, body, model, now):
    """An article that was just collected, if its member asked for this in the plan. Return whether it will be worked on."""
    if unfit(body) or _open(c, member) >= MOST_OPEN:
        return False
    enqueue(space, c, member, doc, model, now)
    return True


def _item(space, row):
    words = space.progress.get(row["doc"]) if row["state"] == "running" else ""
    return dict(id=row["doc"], title=row["title"], state=row["state"], error=row["error"], created=row["created"], updated=row["updated"],
                **({"progress": words} if words else {}))


_LISTED = """SELECT t.*,d.title FROM article_tasks t JOIN docs d ON d.id=t.doc
             WHERE t.owner=? AND d.owner=t.owner AND NOT EXISTS (SELECT 1 FROM trash WHERE doc=d.id)"""


def call(space, c, op, member, data, now):
    require(space.own_models, 503, "worker_disabled")
    if op == "articles":
        require(not data)
        rows = c.execute(_LISTED + " ORDER BY t.state IN ('queued','running') DESC,t.updated DESC,t.rowid DESC LIMIT ?", (member, LISTED))
        return dict(items=[_item(space, row) for row in rows.fetchall() if not reports.closed(c, row["doc"], member, False, now)], open=_open(c, member))
    require(set(data) == ({"id", "model"} if op == "article_organize" else {"id"}))
    key = string(data, "id")
    if op == "article_cancel":
        # The process that works on it finds its row gone and ends. What it already answered is kept for another time.
        require(c.execute("DELETE FROM article_tasks WHERE doc=? AND owner=? AND state!='done'", (key, member)).rowcount, 404, "unknown_article")
        emit(c, member, op, fingerprint(key), at=now)
        return dict(id=key)
    doc = _own(c, member, key, now)
    require(doc, 404, "not_found")
    task = c.execute("SELECT state FROM article_tasks WHERE doc=?", (key,)).fetchone()
    if not (task and task["state"] in ("queued", "running")):
        problem = unfit(doc["body"])
        require(not problem, 409, problem)
        # Others were given the text that its owner wrote or chose. A model must not add to that unseen.
        require(not shared(c, key, now), 409, "article_shared")
        require(not storage.full(c, member), 413, "storage_limit")
        require(_open(c, member) < MOST_OPEN, 429, "too_many_articles")
        enqueue(space, c, member, key, string(data, "model", 200), now)
        emit(c, member, op, fingerprint(key), at=now)
    return _item(space, c.execute(_LISTED + " AND t.doc=?", (member, key)).fetchone())


# For the worker

def recover(c, only=None):
    """What was answered before the interruption is saved, so an article simply goes on."""
    for row in c.execute("SELECT doc FROM article_tasks WHERE state='running'").fetchall():
        if only is None or row["doc"] in only:
            c.execute("UPDATE article_tasks SET state='queued',run='' WHERE doc=?", (row["doc"],))


def _fail(c, row, reason, now):
    c.execute("UPDATE article_tasks SET state='failed',error=?,run='',updated=? WHERE doc=?", (reason, now, row["doc"]))
    emit(c, row["owner"], "article_failed", fingerprint(row["doc"]), "failed", at=now)


def _claim(space):
    now = int(time.time())
    with space.transaction() as c:
        c.create_function("served", 1, lambda owner: space.served.get(owner, 0))
        row = c.execute("""SELECT * FROM article_tasks t WHERE state='queued'
                           ORDER BY (SELECT count(*) FROM article_tasks r WHERE r.owner=t.owner AND r.state='running'),
                                    served(t.owner),created,rowid LIMIT 1""").fetchone()
        if not row:
            return None, None
        key, owner = row["doc"], row["owner"]
        doc, choice = _own(c, owner, key, now), chosen(space, c, owner)
        if not doc or not space.member(c, owner):
            c.execute("DELETE FROM article_tasks WHERE doc=?", (key,))
            return row, None
        problem = ("model_unavailable" if not choice or name(choice) != row["choice"] else "storage_limit" if storage.full(c, owner)
                   else "article_shared" if shared(c, key, now) else unfit(doc["body"]))
        if problem:
            _fail(c, row, problem, now)
            return row, None
        space.served[owner] = time.monotonic()
        run = uid()
        c.execute("UPDATE article_tasks SET state='running',run=?,updated=? WHERE doc=?", (run, now, key))
        return dict(row, run=run), dict(
            version=1, stage="article", title=doc["title"], body=reading.normalized(doc["body"]), model=choice,
            steps={step["key"]: step["value"] for step in c.execute("SELECT key,value FROM article_steps WHERE doc=?", (key,))})


def _spans(body):
    """Where the paragraphs lie that `reading.paragraphs` counts, without the line breaks around them."""
    at, spans = 0, []
    for gap in [*re.finditer(r"\n[ \t]*\n+", body), None]:
        part = body[at:gap.start() if gap else len(body)]
        if reading.has_text(part):
            start = at + len(part) - len(part.lstrip("\n"))
            spans.append((start, at + len(part.rstrip("\n"))))
        at = gap.end() if gap else at
    return spans


def compose(body, result):
    """The new text, and the new place of every paragraph. A worker only names what is added, so it cannot change a word."""
    spans = _spans(body)
    above, top, below = string(result, "above", 60000), result.get("top"), result.get("below")
    require(type(top) is int and 0 <= top < len(spans) and type(below) is list and "## 原文" not in above and _WRITER.search(above))
    quotes = {}
    for index, quote in below:
        require(type(index) is int and top <= index < len(spans) and index not in quotes)
        require(isinstance(quote, str) and all(line.startswith("> ") and line[2:].strip() for line in quote.split("\n")))
        quotes[index] = quote
    first = spans[top][0]
    titled = body[first:spans[top][1]].strip() == "## 原文"
    text = [body[:first], above, "\n\n"] + ([] if titled else ["## 原文\n\n"])
    places, at, number = list(range(top)), first, top + len(reading.paragraphs(above)) + (not titled)
    for index in range(top, len(spans)):
        end = spans[index][1]
        text.append(body[at:end])
        places.append(number)
        number, at = number + 1, end
        if index in quotes:
            text.append("\n\n" + quotes[index])
            number += 1
    new = "".join([*text, body[at:]])
    old, after = reading.paragraphs(body), reading.paragraphs(new)
    require(len(after) == number and all(after[place].strip() == part.strip() for place, part in zip(places, old, strict=True)))
    return new, places


def _move_marks(c, member, key, before, after, places):
    """Marks and the reading place follow their paragraph. Called before the new text is stored."""
    old, new = reading.content_key(before, ""), reading.content_key(after, "")
    for row in c.execute("SELECT version,state FROM reading_state WHERE member=? AND kind='doc' AND resource=? AND content=?",
                         (member, key, old)).fetchall():
        state = json.loads(row["state"])
        for place in (state, *state["marks"]):
            if place["section"] == "body" and place["paragraph"] < len(places):
                place["paragraph"] = places[place["paragraph"]]
        c.execute("INSERT OR IGNORE INTO reading_state VALUES(?,'doc',?,?,?,?)", (member, key, new, row["version"], json.dumps(state, ensure_ascii=False)))


def _store(space, c, row, task, result, now):
    """Put the finished text in the place of the original, if that is still what it was made from."""
    key, owner = row["doc"], row["owner"]
    doc = _own(c, owner, key, now)
    require(doc and reading.normalized(doc["body"]) == task["body"], 409, "article_changed")
    require(not shared(c, key, now), 409, "article_shared")
    require(not storage.full(c, owner), 413, "storage_limit")
    before = storage.measure(c, owner, "put")
    body, places = compose(task["body"], result)
    _move_marks(c, owner, key, task["body"], body, places)
    user = space.member(c, owner)
    space.write(c, owner, doc, dict(id=key, title=doc["title"], body=body, base=doc["rev"]), now)
    if space.mode == "cloud":
        from . import public_marks
        public_marks.sync(c, user, dict(kind="doc", id=key), now)
    c.execute("DELETE FROM article_steps WHERE doc=?", (key,))
    storage.settle(c, before)


def step(space, execute, claimed=None):
    """Work on one waiting article. Return whether there was one."""
    from .tasks import REASONS, Stopped, _patiently
    if not space.has_room():
        return False
    row, task = _claim(space)
    if not task:
        return bool(row)
    key, owner = row["doc"], row["owner"]
    if claimed is not None:
        claimed.append(key)

    def current(c):
        return c.execute("SELECT 1 FROM article_tasks WHERE doc=? AND state='running' AND run=?", (key, row["run"])).fetchone()

    def cancelled():
        def look():
            with space.transaction() as c:
                return not current(c) or not space.member(c, owner)
        return _patiently(look)

    def note(line):
        if type(line.get("progress")) is str:
            space.progress[key] = line["progress"][:200]
        if type(line.get("step")) is str and type(line.get("value")) is str and len(line["step"]) == 64:
            def keep():
                with space.transaction() as c:
                    if not storage.full(c, owner):
                        c.execute("INSERT OR REPLACE INTO article_steps VALUES(?,?,?)", (key, line["step"], line["value"]))
            _patiently(keep)

    result, error = {}, ""
    try:
        result = execute.run(task, cancelled, note)
        require(type(result) is dict)
        error = result.get("error", "")
        require(not error or error in REASONS)
    except Stopped:
        return True
    except Exception:
        error = "stage_failed"
    finally:
        space.progress.pop(key, None)

    def finish():
        now = int(time.time())
        with space.transaction() as c:
            if not current(c):
                return
            if not space.member(c, owner):
                c.execute("DELETE FROM article_tasks WHERE doc=?", (key,))
                return
            reason = error
            if not reason:
                c.execute("SAVEPOINT article")
                try:
                    _store(space, c, row, task, result, now)
                except (Problem, ValueError, TypeError, KeyError) as problem:
                    c.execute("ROLLBACK TO article")
                    reason = getattr(problem, "reason", "")
                    reason = reason if reason in ("article_changed", "article_shared", "storage_limit") else "stage_failed"
                c.execute("RELEASE article")
            if reason:
                _fail(c, row, reason, now)
            else:
                c.execute("UPDATE article_tasks SET state='done',error='',run='',updated=? WHERE doc=?", (now, key))
                emit(c, owner, "article_done", fingerprint(key), at=now)
    _patiently(finish)
    return True
