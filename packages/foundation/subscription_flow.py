"""Preview, confirm and execute are separate, versioned operations."""
from collections import Counter
from concurrent.futures import Future, wait
from contextlib import contextmanager
from functools import partial
from http.client import HTTPException
from queue import Empty, SimpleQueue
from threading import BoundedSemaphore, Lock, Thread
from xml.etree.ElementTree import ParseError
import json
import time

from . import budget, storage, tasks
from . import subscription_fetch as fetch
from . import subscription_history as history
from .articles import agreed, collected
from .library import label_feed
from .workspace import GROWING, Problem, Unsettled, fingerprint, require, string, uid

OPERATIONS = {"subscription_" + op for op in ("inbox","schedule","clip","check","plan","confirm","start")}
ACTIONABLE = {"new", "backlog", "unknown", "failed"}
# Both clients give up after 30 seconds. YouTube requests are spaced 5 seconds apart.
CHECK_WAIT = 20
# One member's requests may use this many connections, so that the others always find a free one.
MEMBER_CHECKS = 6
START_WAIT = 150
_LANES = {}
_LANES_LOCK = Lock()


def lanes(owner):
    """The member's limits: connections for checks, and one collection at a time."""
    with _LANES_LOCK:
        return _LANES.setdefault(owner, (BoundedSemaphore(MEMBER_CHECKS), Lock()))


@contextmanager
def authorized(space, token, op=""):
    """A growing operation is checked against the member's storage limit before it is committed."""
    with space.transaction(token) as c:
        now = int(time.time())
        space.freeze_due(c, now)
        info = space.dispatch(c, "capabilities", token, {}, now, {})
        require(info["subscriptionSources"], 403, "access_denied")
        before = storage.measure(c, info["member"], op) if op in GROWING else None
        yield c, info["member"], now
        storage.settle(c, before)


def _fetch(pair):
    fn, url = pair
    try:
        return fn(url)
    except (ValueError, OSError, HTTPException, ParseError, OverflowError):
        # A source failure must not discard checks for the other sources or expose URLs.
        return None
    except Exception as error:
        # An unforeseen page or feed must not stop the scheduler either. Name the type, never the address.
        print("订阅抓取异常", type(error).__name__, flush=True)
        return None


def _discover_all(targets, discover):
    """Use daemon threads, so a long YouTube cooldown cannot hold up the request or a shutdown."""
    queue = SimpleQueue()
    futures = [Future() for _ in targets]
    for pair in zip(targets, futures):
        queue.put(pair)

    def work():
        while True:
            try:
                target, future = queue.get_nowait()
            except Empty:
                return
            try:
                future.set_result(discover(target))
            except Exception as error:
                future.set_exception(error)

    for _ in range(min(6, len(targets))):
        Thread(target=work, daemon=True).start()
    return futures


def _record_later(space, token, owner, target, started, future):
    """Apply the same identity and version checks as a result that arrives in time."""
    try:
        rows = _rows(target, future.result())

        def record(op, rows, *failure):
            with authorized(space, token, op) as (c, current, _):
                require(owner == current, 403, "access_denied")
                latest = history.check_targets(history.inbox(c, owner, space), {"ids": [target["id"]]})
                require(latest == [target], 409, "sources_changed")
                history.record_check(c, target, rows, started, *failure)
        try:
            record("subscription_check", rows)
        except Problem as problem:
            if problem.reason != "storage_limit":
                raise
            # Nobody waits for this answer any more, so leave the reason beside the source.
            record("", None, "storage_limit")
    except Problem:
        pass  # Access or the source changed while waiting, so the result no longer applies.
    finally:
        history.CHECKING.discard(target["id"])


def _rows(target, result):
    """The rows of a finished request, and a note whether the list of a channel ended early."""
    if type(result) is tuple:
        rows, complete = result
        (history.PARTIAL.discard if complete else history.PARTIAL.add)(target["id"])
        return rows
    return result


def check(space, token, data):
    # `everything` asks for all earlier videos of a channel as well. It takes long, so no schedule does it.
    everything = data.get("everything", False)
    require(type(everything) is bool)
    data = {key: value for key, value in data.items() if key != "everything"}
    with authorized(space, token) as (c, owner, started):
        before = history.inbox(c, owner, space)
        # A repeated click must not queue a source that is still being checked.
        targets = [target for target in history.check_targets(before, data)
                   if target["id"] not in history.CHECKING]

    def discover(target):
        with authorized(space, token) as (db, current, _):
            require(current == owner, 403, "access_denied")
            require(db.execute("SELECT 1 FROM subscription_sources WHERE owner=? AND id=? AND active AND revision=?",
                               (owner, target["id"], target["revision"])).fetchone(), 409, "sources_changed")
        with lanes(owner)[0]:
            return _fetch((fetch.meeting if target["meeting"] else fetch.everything if everything else fetch.discover, target["url"]))

    futures = _discover_all(targets, discover)
    finished = wait(futures, CHECK_WAIT).done
    ready = [(target, _rows(target, future.result())) for target, future in zip(targets, futures) if future in finished]
    for target, future in zip(targets, futures):
        if future not in finished:
            history.CHECKING.add(target["id"])
            future.add_done_callback(partial(_record_later, space, token, owner, target, started))
    with authorized(space, token, "subscription_check") as (c, current, _):
        require(owner == current, 403, "access_denied")
        if ready:
            latest = history.check_targets(history.inbox(c, owner, space),
                                           {"ids": [target["id"] for target, _ in ready]})
            require(latest == [target for target, _ in ready], 409, "sources_changed")
        for target, rows in ready:
            history.record_check(c, target, rows, started)
        return history.inbox(c, owner, space)


def _changes(data, items):
    # `podcasts` says that the client counts the episodes of ordinary podcasts as tasks too.
    # `organize` asks for a summary and a translation of the articles, by the model that the preview names.
    require(set(data) - {"podcasts", "organize"} == {"version", "selected", "ignore", "restore", "allowAudio"})
    require(type(data["allowAudio"]) is bool and type(data.get("podcasts", False)) is bool and type(data.get("organize", False)) is bool)
    seen = set()
    for field in ("selected", "ignore", "restore"):
        values = data[field]
        require(type(values) is list)
        for key in values:
            require(isinstance(key, str) and key not in seen)
            # The list was read a while ago. An entry can leave it with its source.
            require(key in items, 409, "inbox_changed")
            # A failed video already has a durable task. Retry that task with its saved draft.
            if field == "selected":
                require(not items[key]["job"], 409, "item_changed")
            state = items[key]["state"]
            require(state == "ignored" if field == "restore" else state in ACTIONABLE, 409, "item_changed")
            seen.add(key)
    require(seen)
    return [items[key] for key in data["selected"]]


def _state(changes, items):
    """What a plan relies on: the entries it names, and nothing else that happens in the list meanwhile."""
    keys = [key for field in ("selected", "ignore", "restore") for key in changes[field]]
    require(all(key in items for key in keys), 409, "inbox_changed")
    return fingerprint(json.dumps([
        [key, "open" if items[key]["state"] in ACTIONABLE else items[key]["state"],
         *(items[key].get(name) for name in ("source", "url", "video", "job", "document", "audio", "captions"))]
        for key in keys]))


def preview(space, c, owner, now, data, snapshot):
    # The version of the whole list is no reason to refuse: checks and tasks change it all the time.
    string(data, "version")
    items = {item["id"]:item for item in snapshot["items"]}
    chosen_items = _changes(data, items)
    videos = sum(history.is_episode(item, data) for item in chosen_items)
    require(not videos or space.enabled, 503, "worker_disabled")
    if videos:
        tasks.require_local_terms()
    # The plan runs with the model that this preview names, or not at all.
    organize = data.get("organize", False) and len(chosen_items) > videos and tasks.episode_terms(space, c, owner)["paidModel"]
    terms = tasks.episode_terms(space, c, owner) if videos or organize else {}
    remaining = space.remaining(c, owner, now)
    require(videos <= remaining, 429, "quota_exceeded")
    groups = Counter(item["source"] for item in chosen_items)
    key = uid()
    c.execute("DELETE FROM feed_plans WHERE owner=? AND created<? AND receipt IS NULL", (owner, now-3600))
    # What the summaries may send is agreed with the plan. The provider and the address belong to the agreement.
    choice = tasks.chosen(space, c, owner) if videos and terms.get("paidModel") else None
    asked, agreed_calls = {}, {}
    if choice:
        episodes = [item for item in chosen_items if history.is_episode(item, data)]
        asked, most = budget.quote(choice, [(history.media(c, owner, item["id"]) or {}).get("duration") or 0
                                             for item in episodes])
        agreed_calls = dict(choice=tasks.name(choice), calls={item["id"]: number for item, number in zip(episodes, most)})
    c.execute("INSERT INTO feed_plans(owner,id,created,version,changes) VALUES(?,?,?,?,?)",
              (owner, key, now, _state(data, items), json.dumps(dict(data, model=terms.get("model"), organize=organize, agreed=agreed_calls))))
    model = terms.pop("model", "只存文字稿，不写小结" if space.own_models else "服务端本地整理") if terms else "仅抓取正文"
    return dict(plan=key, count=len(chosen_items), groups=[dict(source=k,count=v) for k,v in groups.items()],
                **terms, service=space.mode, model=model,
                allowAudio=data["allowAudio"], remaining=remaining, expectedCalls=videos, **asked, organizing=len(chosen_items) - videos if organize else 0)


def load(c, owner, data, now):
    require(set(data) == {"plan"})
    row = c.execute("SELECT * FROM feed_plans WHERE id=? AND owner=?", (string(data,"plan"),owner)).fetchone()
    require(row, 404, "plan_not_found")
    require(row["receipt"] or row["created"] >= now-3600, 409, "plan_expired")
    return row


def unchanged(space, c, owner, row):
    items = {item["id"]:item for item in history.inbox(c, owner, space)["items"]}
    changes = json.loads(row["changes"])
    require(_state(changes, items) == row["version"], 409, "inbox_changed")
    if any(history.is_episode(items[key], changes) for key in changes["selected"]):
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
        items = {item["id"]:item for item in history.inbox(c, owner, space)["items"]}
        c.execute("UPDATE feed_plans SET confirmed=1,version=? WHERE id=?", (_state(changes, items), row["id"]))
    return {"plan":row["id"]}


def _publish(space, c, owner, now, key, changes, chosen, articles):
    jobs, docs, failures, organizing = [], [], [], 0
    if changes.get("organize"):
        require(space.enabled, 503, "worker_disabled")
        agreed(space, c, owner, changes["model"])
    room, left_out = storage.room(c, owner), 0
    if room is not None:
        # The result of the plan and a row for each entry are stored in any case.
        room -= 2048 + len(chosen) * (storage.ROW + 256)
    for item in chosen:
        request = "feed-" + key + "-" + item["id"]
        if history.is_episode(item, changes):
            require(space.enabled, 503, "worker_disabled")
            result = space.job(c, "submit", owner, dict(history.request(item), request=request,
                                                       allowAudio=changes["allowAudio"], model=changes.get("model")), now)
            c.execute("INSERT OR REPLACE INTO job_titles(job,title) VALUES(?,?)", (result["id"], item["title"]))
            label_feed(c, "job", result["id"], item["source"])
            agreement = changes.get("agreed") or {}
            if item["id"] in agreement.get("calls", {}):
                require(tasks.name(tasks.chosen(space, c, owner)) == agreement["choice"], 409, "terms_changed")
                budget.keep(c, result["id"], agreement["calls"][item["id"]])
            jobs.append(dict(id=result["id"],state=result["state"]))
            continue
        name, content = articles[item["id"]] or ("", "")
        title = item["title"]
        if name and title == item["url"][:500]:
            # An address that was entered by hand has no title until its page is read.
            title = name[:500]
            c.execute("UPDATE feed_items SET title=? WHERE source=? AND id=?", (title, item["source"], item["id"]))
        document = ""
        size = len(content.encode()) + 4096 if content else 0
        if room is not None and size > room:
            # Keep what fits. This entry stays in the list and can be chosen again.
            left_out += 1
            content = ""
        elif room is not None:
            room -= size
        if content and content.strip() and len(content) <= 7900000:
            document = uid()
            body = "链接: " + item["url"] + "\n\n" + content
            space.documents(c, "put", {"id":owner,"role":"member"},
                            dict(request=request,id=document,title=title,body=body,base=0), now)
            label_feed(c, "doc", document, item["source"])
            docs.append(document)
            if changes.get("organize"):
                organizing += collected(space, c, owner, document, body, changes["model"], now)
        else:
            failures.append(item["id"])
        c.execute("""INSERT INTO feed_history(owner,id,document,failed) VALUES(?,?,?,?)
                     ON CONFLICT(owner,id) DO UPDATE SET document=excluded.document,failed=excluded.failed""",
                  (owner,item["id"],document,int(not document)))
    require(docs or jobs or not left_out, 413, "storage_limit")
    result = dict(jobs=jobs,documents=docs,failed=failures,**({"leftOut": left_out} if left_out else {}), **({"organizing": organizing} if organizing else {}))
    c.execute("UPDATE feed_plans SET receipt=? WHERE id=?", (json.dumps(result),key))
    return result


def call(space, op, token, data):
    require(type(data) is dict)
    if op == "subscription_check":
        return check(space, token, data)
    if op == "subscription_inbox":
        try:
            with space.reading(token) as c:
                info = space.dispatch(c, "capabilities", token, {}, int(time.time()), {})
                require(info["subscriptionSources"], 403, "access_denied")
                require(not data)
                return history.inbox(c, info["member"], space)
        except Unsettled:
            pass  # The usual way settles it.
    with authorized(space, token, op) as (c, owner, now):
        if op == "subscription_schedule":
            from .automation import configure
            configure(space, c, owner, data, now)
            return history.inbox(c, owner, space)
        if op == "subscription_inbox":
            require(not data)
            return history.inbox(c, owner, space)
        if op == "subscription_clip":
            clipped = history.clip(c,owner,data)
            return dict(history.inbox(c,owner,space),clipped=clipped)
        if op == "subscription_plan":
            return preview(space, c, owner, now, data, history.inbox(c, owner, space))
        row = load(c, owner, data, now)
        if op == "subscription_confirm":
            return confirm(space, c, owner, row)
        require(row["confirmed"], 409, "confirmation_required")
        if row["receipt"]:
            return json.loads(row["receipt"])
    # A client that gave up waiting asks again. Wait for the first request instead of fetching everything twice.
    running = lanes(owner)[1]
    require(running.acquire(timeout=START_WAIT), 500, "busy")
    try:
        return start(space, token, data, owner)
    finally:
        running.release()


def start(space, token, data, owner):
    with authorized(space, token) as (c, current, now):
        require(current == owner, 403, "access_denied")
        row = load(c, owner, data, now)
        if row["receipt"]:
            return json.loads(row["receipt"])
        items = unchanged(space, c, owner, row)
        changes = json.loads(row["changes"])
        chosen = [items[key] for key in changes["selected"]]
        require(chosen)
        # Fetching can take minutes, so find out first.
        require(not storage.full(c, owner), 413, "storage_limit")
    # Don't hold a database lock during network I/O. Recheck identity and history before publication.
    articles = {}
    for item in chosen:
        if history.is_episode(item, changes):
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
    with authorized(space, token, "subscription_start") as (c, current, now):
        require(current == owner, 403, "access_denied")
        row = load(c, owner, data, now)
        if row["receipt"]:
            return json.loads(row["receipt"])
        unchanged(space, c, owner, row)
        return _publish(space, c, owner, now, row["id"], changes, chosen, articles)
