"""Preview, confirm and execute are separate, versioned operations."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from http.client import HTTPException
from xml.etree.ElementTree import ParseError
import json
import time

from . import tasks
from . import subscription_fetch as fetch
from . import subscription_history as history
from .workspace import Problem, require, string, uid

OPERATIONS = {"subscription_" + op for op in ("inbox","schedule","clip","check","plan","confirm","start")}
ACTIONABLE = {"new", "backlog", "unknown", "failed"}


@contextmanager
def authorized(space, token):
    with space.transaction() as c:
        now = int(time.time())
        space.freeze_due(c, now)
        info = space.dispatch(c, "capabilities", token, {}, now, {})
        require(info["subscriptionSources"], 403, "access_denied")
        yield c, info["member"], now


def _fetch(pair):
    fn, url = pair
    try:
        return fn(url)
    except (ValueError, OSError, HTTPException, ParseError, OverflowError):
        # A source failure must not discard checks for the other sources or expose URLs.
        return None


def check(space, token, data):
    with authorized(space, token) as (c, owner, started):
        before = history.inbox(c, owner, space)
        targets = history.check_targets(before, data)
    def discover(target):
        with authorized(space, token) as (db, current, _):
            require(current == owner, 403, "access_denied")
            require(db.execute("SELECT 1 FROM subscription_sources WHERE owner=? AND id=? AND active AND revision=?",
                               (owner, target["id"], target["revision"])).fetchone(), 409, "sources_changed")
        return _fetch((fetch.discover, target["url"]))

    with ThreadPoolExecutor(max_workers=6) as pool:
        results = list(pool.map(discover, targets))
    with authorized(space, token) as (c, current, _):
        require(owner == current, 403, "access_denied")
        latest = history.check_targets(history.inbox(c, owner, space), data)
        require(latest == targets, 409, "sources_changed")
        for target, rows in zip(targets, results):
            history.record_check(c, target, rows, started)
        return history.inbox(c, owner, space)


def _changes(data, items):
    require(set(data) == {"version", "selected", "ignore", "restore", "allowAudio"})
    require(type(data["allowAudio"]) is bool)
    seen = set()
    for field in ("selected", "ignore", "restore"):
        values = data[field]
        require(type(values) is list)
        for key in values:
            require(isinstance(key, str) and key in items and key not in seen)
            # A failed video already has a durable task. Retry that task with its saved draft.
            if field == "selected":
                require(not items[key]["job"], 409, "item_changed")
            state = items[key]["state"]
            require(state == "ignored" if field == "restore" else state in ACTIONABLE, 409, "item_changed")
            seen.add(key)
    require(seen)
    return [items[key] for key in data["selected"]]


def preview(space, c, owner, now, data, snapshot):
    require(string(data, "version") == snapshot["version"], 409, "inbox_changed")
    chosen = _changes(data, {item["id"]:item for item in snapshot["items"]})
    videos = sum(bool(item["video"]) for item in chosen)
    require(not videos or space.enabled, 503, "worker_disabled")
    terms = tasks.require_local_terms() if videos else {}
    remaining = space.remaining(c, owner, now)
    require(videos <= remaining, 429, "quota_exceeded")
    groups = Counter(item["source"] for item in chosen)
    key = uid()
    c.execute("DELETE FROM feed_plans WHERE owner=? AND created<? AND receipt IS NULL", (owner, now-3600))
    c.execute("INSERT INTO feed_plans(owner,id,created,version,changes) VALUES(?,?,?,?,?)",
              (owner, key, now, snapshot["version"], json.dumps(data)))
    return dict(plan=key, count=len(chosen), groups=[dict(source=k,count=v) for k,v in groups.items()],
                **terms, service=space.mode, model="服务端本地整理" if videos else "仅抓取正文",
                allowAudio=data["allowAudio"], remaining=remaining, expectedCalls=videos)


def load(c, owner, data, now):
    require(set(data) == {"plan"})
    row = c.execute("SELECT * FROM feed_plans WHERE id=? AND owner=?", (string(data,"plan"),owner)).fetchone()
    require(row, 404, "plan_not_found")
    require(row["receipt"] or row["created"] >= now-3600, 409, "plan_expired")
    return row


def unchanged(space, c, owner, row):
    current = history.inbox(c, owner, space)
    require(current["version"] == row["version"], 409, "inbox_changed")
    items = {item["id"]:item for item in current["items"]}
    if any(items[key]["video"] for key in json.loads(row["changes"])["selected"]):
        tasks.require_local_terms()
    return items


def confirm(space, c, owner, row):
    if not row["confirmed"]:
        unchanged(space, c, owner, row)
        changes = json.loads(row["changes"])
        for field, ignored in (("ignore",1), ("restore",0)):
            c.executemany("""INSERT INTO feed_history(owner,id,ignored) VALUES(?,?,?)
                             ON CONFLICT(owner,id) DO UPDATE SET ignored=excluded.ignored""",
                          [(owner, key, ignored) for key in changes[field]])
        version = history.inbox(c, owner, space)["version"]
        c.execute("UPDATE feed_plans SET confirmed=1,version=? WHERE id=?", (version, row["id"]))
    return {"plan":row["id"]}


def _publish(space, c, owner, now, key, changes, chosen, articles):
    jobs, docs, failures = [], [], []
    for item in chosen:
        request = "feed-" + key + "-" + item["id"]
        if item["video"]:
            require(space.enabled, 503, "worker_disabled")
            result = space.job(c, "submit", owner, dict(video=item["video"], request=request,
                                                       allowAudio=changes["allowAudio"]), now)
            c.execute("INSERT INTO job_titles(job,title) VALUES(?,?)", (result["id"], item["title"]))
            jobs.append(dict(id=result["id"],state=result["state"]))
            continue
        content = articles[item["id"]]
        document = ""
        if content and content.strip() and len(content) <= 7900000:
            document = uid()
            body = "链接: " + item["url"] + "\n\n" + content
            space.documents(c, "put", {"id":owner,"role":"member"},
                            dict(request=request,id=document,title=item["title"],body=body,base=0), now)
            docs.append(document)
        else:
            failures.append(item["id"])
        c.execute("""INSERT INTO feed_history(owner,id,document,failed) VALUES(?,?,?,?)
                     ON CONFLICT(owner,id) DO UPDATE SET document=excluded.document,failed=excluded.failed""",
                  (owner,item["id"],document,int(not document)))
    result = dict(jobs=jobs,documents=docs,failed=failures)
    c.execute("UPDATE feed_plans SET receipt=? WHERE id=?", (json.dumps(result),key))
    return result


def call(space, op, token, data):
    require(type(data) is dict)
    if op == "subscription_check":
        return check(space, token, data)
    with authorized(space, token) as (c, owner, now):
        if op == "subscription_schedule":
            from .automation import configure
            configure(space, c, owner, data, now)
            return history.inbox(c, owner, space)
        if op == "subscription_inbox":
            require(not data)
            return history.inbox(c, owner, space)
        if op == "subscription_clip":
            history.clip(c,owner,data)
            return history.inbox(c,owner,space)
        if op == "subscription_plan":
            return preview(space, c, owner, now, data, history.inbox(c, owner, space))
        row = load(c, owner, data, now)
        if op == "subscription_confirm":
            return confirm(space, c, owner, row)
        require(row["confirmed"], 409, "confirmation_required")
        if row["receipt"]:
            return json.loads(row["receipt"])
        items = unchanged(space, c, owner, row)
        changes = json.loads(row["changes"])
        chosen = [items[key] for key in changes["selected"]]
        require(chosen)
    # Don't hold a database lock during network I/O. Recheck identity and history before publication.
    articles = {}
    for item in chosen:
        if item["video"]:
            continue
        with authorized(space, token) as (c, current, now):
            require(current == owner, 403, "access_denied")
            live = load(c, owner, data, now)
            if live["receipt"]:
                return json.loads(live["receipt"])
            if not item["source"].startswith("single-"):
                require(c.execute("SELECT 1 FROM subscription_sources WHERE id=? AND owner=? AND active",
                                  (item["source"],owner)).fetchone(),409,"sources_changed")
        articles[item["id"]] = _fetch((fetch.article,item["url"]))
    with authorized(space, token) as (c, current, now):
        require(current == owner, 403, "access_denied")
        row = load(c, owner, data, now)
        if row["receipt"]:
            return json.loads(row["receipt"])
        unchanged(space, c, owner, row)
        return _publish(space, c, owner, now, row["id"], changes, chosen, articles)
