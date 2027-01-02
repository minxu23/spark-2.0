"""Research that runs on this server while every device of the member is off. The formats are in contracts/formats/research-task.json.

The administrator has to switch it on. Each task then names its material and carries the consent of its member. Both are checked
again before every step. Only text that the member owns is sent, only to the model that the member chose, with the member's own key.
"""
import json
import math
import re
import time

from . import materials, reading, reports, storage, tracking_model
from .member_models import chosen, name
from .workspace import Problem, emit, fingerprint, require, string

OPERATIONS = ("research_prepare", "research_start", "research_list", "research_progress", "research_stop", "research_findings")
KINDS = ("topic", "tracking")
MOST = 50          # materials of one task
OPEN = 20          # tasks of one member that are not at their end
STEP = 12_000      # characters of originals in one request
REPORT = 30_000
DAILY = 3_000_000  # millionths of a US dollar for one member in 24 hours, unless the administrator sets another limit
DAY = 86_400
LONGEST_CONSENT = 366 * DAY
WHOLE = 400_000    # characters that one task may read
# Dollars for a million tokens, in and out. OpenRouter is asked to refuse whatever costs more, so there this is a ceiling.
PRICE = (5, 25)
# What Anthropic asks by itself, 2027-01-01: https://platform.claude.com/docs/en/about-claude/pricing . A model that is not here has no known price.
ANTHROPIC = {"claude-fable-5-2": (8, 40), "claude-fable-5-1": (10, 50), "claude-fable-5": (10, 50),
             "claude-opus-5-6": (4, 20), "claude-opus-5-5": (4, 20), "claude-opus-5": (5, 25), "claude-opus-4-8": (5, 25), "claude-opus-4-7": (5, 25),
             "claude-opus-4-6": (5, 25), "claude-opus-4-5": (5, 25), "claude-sonnet-5-6": (2, 10), "claude-sonnet-5-5": (2, 10), "claude-sonnet-5": (2, 10),
             "claude-sonnet-4-6": (3, 15), "claude-haiku-5-5": (.5, 2.5), "claude-haiku-4-5": (1, 5)}
ROOM = dict(research=12_000, report=16_000)
KEPT = 200         # tasks of one member
LOOKS = 200        # new materials of one task that may wait for the small model
TRIES = 3
ENDED = ("refused", "failed", "finished")
SCHEMA = """
CREATE TABLE IF NOT EXISTS research_tasks(
    num INTEGER PRIMARY KEY AUTOINCREMENT, member TEXT NOT NULL, id TEXT NOT NULL, kind TEXT NOT NULL, task TEXT NOT NULL, model TEXT NOT NULL,
    state TEXT NOT NULL, number INTEGER NOT NULL, done INTEGER NOT NULL, whole INTEGER NOT NULL, spent INTEGER NOT NULL,
    refusal TEXT, result TEXT, at INTEGER NOT NULL, due INTEGER NOT NULL, place TEXT, UNIQUE(member,id));
CREATE INDEX IF NOT EXISTS research_due ON research_tasks(state,due);
CREATE TABLE IF NOT EXISTS research_steps(task INTEGER, step INTEGER, cited TEXT NOT NULL, PRIMARY KEY(task,step));
CREATE TABLE IF NOT EXISTS research_costs(member TEXT, at INTEGER NOT NULL, spent INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS research_costs_by_member ON research_costs(member,at);
CREATE TABLE IF NOT EXISTS research_found(
    task INTEGER, sequence INTEGER, material TEXT NOT NULL, reason TEXT NOT NULL, word TEXT NOT NULL, at INTEGER NOT NULL,
    related INTEGER, PRIMARY KEY(task,sequence));
CREATE TABLE IF NOT EXISTS research_looks(
    task INTEGER, material TEXT NOT NULL, revision TEXT NOT NULL, word TEXT NOT NULL, at INTEGER NOT NULL, place INTEGER NOT NULL,
    tries INTEGER NOT NULL DEFAULT 0, due INTEGER NOT NULL, PRIMARY KEY(task,material));
CREATE TABLE IF NOT EXISTS research_missed(task INTEGER PRIMARY KEY, number INTEGER NOT NULL);
"""


class Refused(Exception):
    """One of the refusals of the contract."""


def settings(environ):
    """What the administrator set, or None. Without the switch nothing of this runs."""
    if environ.get("SPARK_RESEARCH") != "1":
        return None
    daily = environ.get("SPARK_RESEARCH_DAILY_USD", "")
    price = environ.get("SPARK_RESEARCH_PRICE_USD", "")
    try:
        limit = round(float(daily) * 1_000_000) if daily else DAILY
        prices = tuple(float(part) for part in price.split(",")) if price else PRICE
    except (ValueError, OverflowError):
        limit, prices = -1, ()
    if not (0 <= limit <= 1_000_000_000 and len(prices) == 2 and all(math.isfinite(p) and p > 0 for p in prices)):
        # A slip here must not keep the whole service from starting, and nothing is spent on a guess.
        print("研究任务的上限或价格写错了，研究任务没有打开", flush=True)
        return None
    return dict(daily=limit, price=prices, stated=bool(price))


def price_of(space, choice):
    """What the chosen model costs at most, or None when nobody can say. Without a price there is no limit to keep, so nothing is sent."""
    if choice["provider"] == "anthropic":
        known = ANTHROPIC.get(re.sub(r"-20\d{6}$", "", choice["model"]))
        if known:
            return known
    elif choice["provider"] == "openrouter":
        return space.research["price"]
    return space.research["price"] if space.research["stated"] else None


def capabilities(space, available, role, db, me):
    """What a client needs for its entrance. `reason` says why no topic can be started, so that the entrance explains itself."""
    own = bool(available and role in ("owner", "member"))
    on = bool(own and space.research)
    choice = chosen(space, db, me) if on else None
    price = price_of(space, choice) if choice else None
    reason = ("role" if role not in ("owner", "member") else "account" if not available else "off" if not space.research or not space.own_models
              else "model" if not choice else "price" if not price else "")
    return dict(version=2, topic=not reason, tracking=on, reason=reason,
                # Without a small model on the server tracking goes by names alone, and the client says that this may miss things.
                trackingModel=space.tracker["model"] if on and space.tracker else "", daily=space.research["daily"] if on else 0, materials=MOST,
                # A smaller limit than this cannot pay for a report.
                least=worst(price, REPORT * 3, reports.SOURCES, "report") if price else 0,
                # Dollars for a million tokens of the chosen model, in and out, at most. Empty when it is not known, and then no topic starts.
                price=list(price or ()),
                # What the member agrees to, also on a phone, which cannot see the rest of the choice. Never the key or its address.
                model=dict(provider=choice["provider"], name=choice["model"]) if choice else None)


# MARK: The member's side

def _view(row):
    result = dict(task=row["id"], number=row["number"], state=row["state"], done=row["done"], all=row["whole"], spent=row["spent"], at=row["at"])
    return dict(result, **{key: row[key] for key in ("refusal", "result") if row[key]})


def _check(data):
    """The task in the form of the contract, and nothing beside it."""
    require({"task"} <= set(data) <= {"task", "model"} and type(data["task"]) is dict)
    task, model = data["task"], data.get("model")
    require(model is None or type(model) is dict and set(model) == {"provider", "name"} and all(type(one) is str for one in model.values()))
    require({"id", "kind", "question", "place", "scope"} <= set(task) <= {"id", "kind", "question", "place", "scope", "consent"})
    require(re.fullmatch(r"[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", string(task, "id", 36)))
    require(task["kind"] in KINDS)
    string(task, "question", 2000)
    scope, consent = task["scope"], task.get("consent")
    require(type(scope) is dict and set(scope) == {"space", "member", "materials"} and type(scope["materials"]) is list)
    string(scope, "space"), string(scope, "member")
    require(len(scope["materials"]) <= MOST and (task["kind"] == "tracking" or scope["materials"]))
    for one in scope["materials"]:
        require(type(one) is dict and set(one) == {"material", "revision"})
        string(one, "material", 160), string(one, "revision")
    require(len({one["material"] for one in scope["materials"]}) == len(scope["materials"]))
    if consent is not None:
        require(type(consent) is dict and set(consent) == {"usesCloudModel", "limit", "until"} and type(consent["usesCloudModel"]) is bool)
        require(type(consent["limit"]) is int and 0 <= consent["limit"] <= 1_000_000_000 and type(consent["until"]) is int and consent["until"] >= 0)
    return task


def refusal(db, mode, me, task, now, found=None):
    """The rule of the contract. `found` is the library of `me`, and nothing of it is asked when the task is somebody else's."""
    scope, consent, pays = task["scope"], task.get("consent"), task["kind"] == "topic"
    if (scope["space"], scope["member"], task["place"]) != (db.execute("SELECT id FROM identity").fetchone()[0], me, mode):
        return "stranger"
    if pays:
        found = materials.library(db, me, now) if found is None else found
        for one in scope["materials"]:
            if found.get(one["material"]) != (one["revision"], True):
                return "material"
    if not consent or pays and not (consent["usesCloudModel"] and consent["limit"] > 0) or not now < consent["until"] <= now + LONGEST_CONSENT:
        return "consent"
    return None


def _weight(sources, question):
    return sum(len((one["quote"] + one["title"]).encode()) for one in sources) + len(question.encode())


def _ready(space, db, me, data, now):
    """Before the member agrees: the present revisions of what they chose, and what the research can cost at most. It reads, and starts nothing."""
    require(set(data) == {"materials", "question"} and type(data["materials"]) is list and 0 < len(data["materials"]) <= MOST)
    names, question = data["materials"], string(data, "question", 2000)
    require(all(type(one) is str and 0 < len(one) <= 160 for one in names) and len(set(names)) == len(names))
    choice = chosen(space, db, me)
    require(choice, 409, "model_unavailable")
    price = price_of(space, choice)
    require(price, 409, "price_unknown")
    found = materials.library(db, me, now)
    items = [dict(material=one, revision=found[one][0] if one in found else "", usable=one in found and found[one][1]) for one in names]
    usable = [dict(material=one["material"], revision=one["revision"]) for one in items if one["usable"]]
    most = parts = skipped = 0
    if usable:
        # Without steps none of them has a paragraph that fits into a request, and `skipped` says so.
        steps, skipped = _plan(db, dict(member=me), dict(scope=dict(materials=usable)), now)
        flat = [one for part in steps for one in part]
        if flat:
            # The report quotes at most so many paragraphs and characters of all of them.
            heaviest = min(_weight(flat, question), REPORT * 4 + _weight([], question) + reports.SOURCES * 400)
            costs = [worst(price, _weight(part, question), len(part), "research") for part in steps] + [worst(price, heaviest, min(len(flat), reports.SOURCES), "report")]
            # A step that no day can pay for would only fail later.
            require(max(costs) <= space.research["daily"], 409, "daily_limit")
            most = sum(costs)
            parts = len(steps) + 1
    return dict(materials=items, most=most, parts=parts, skipped=skipped, left=max(0, space.research["daily"] - _today(db, me, now)),
                model=dict(provider=choice["provider"], name=choice["model"]))


def _today(db, me, now):
    return db.execute("SELECT coalesce(sum(spent),0) FROM research_costs WHERE member=? AND at>?", (me, now - DAY)).fetchone()[0]


def _own(db, me, key):
    row = db.execute("SELECT * FROM research_tasks WHERE member=? AND id=?", (me, key)).fetchone()
    require(row, 404, "not_found")
    return row


def _start(space, db, me, data, now):
    task = _check(data)
    task["id"] = task["id"].upper()
    written = json.dumps(task, sort_keys=True, ensure_ascii=False)
    known = db.execute("SELECT * FROM research_tasks WHERE member=? AND id=?", (me, task["id"])).fetchone()
    if known:
        # The same once more, after a lost answer.
        require(known["task"] == written, 409, "request_changed")
        return _view(known)
    # After the lookup, so that nobody who asks again hears that nothing was started.
    require(space.research, 503, "research_disabled")
    found = materials.library(db, me, now)
    reason = refusal(db, space.mode, me, task, now, found)
    require(reason is None, 403, "research_" + (reason or ""))
    # Names of what was found are kept, so a task about something else cannot be named here.
    require(all(one["material"] in found for one in task["scope"]["materials"]), 403, "research_material")
    require(db.execute("SELECT count(*) FROM research_tasks WHERE member=? AND state IN ('waiting','running')", (me,)).fetchone()[0] < OPEN, 409, "research_full")
    model, place = "", None
    if task["kind"] == "topic":
        choice = chosen(space, db, me)
        require(choice, 409, "model_unavailable")
        require(price_of(space, choice), 409, "price_unknown")
        # The member agreed to the model that was shown, and may have chosen another one since.
        require(data.get("model") in (None, dict(provider=choice["provider"], name=choice["model"])), 409, "research_model")
        model = fingerprint(name(choice))
    else:
        materials.update(db, me, now, found)
        place = json.dumps(materials.changes_after(db, me, None, 1)["next"])
    db.execute("INSERT INTO research_tasks(member,id,kind,task,model,state,number,done,whole,spent,at,due,place) VALUES(?,?,?,?,?,'waiting',1,0,0,0,?,?,?)",
               (me, task["id"], task["kind"], written, model, now, now if task["kind"] == "topic" else now + DAY, place))
    old = [row[0] for row in db.execute("""SELECT num FROM research_tasks WHERE member=? AND state IN ('refused','failed','finished')
                                           ORDER BY num DESC LIMIT -1 OFFSET ?""", (me, KEPT))]
    for table, key in (("research_steps", "task"), ("research_found", "task"), ("research_looks", "task"), ("research_missed", "task"), ("research_tasks", "num")):
        db.executemany(f"DELETE FROM {table} WHERE {key}=?", [(num,) for num in old])
    emit(db, me, "research_start", fingerprint(task["id"]), at=now)
    return _view(_own(db, me, task["id"]))


def call(space, db, op, user, data, now):
    me = user["id"]
    require(space.mode in ("team", "cloud"), 403, "local_only")
    require(user["role"] in ("owner", "member"), 403, "read_only")
    db.create_function("doc_hash", 1, reading.doc_hash)
    db.create_function("has_text", 1, reading.has_text)
    if op == "research_prepare":
        require(space.research, 503, "research_disabled")
        return _ready(space, db, me, data, now)
    if op == "research_start":
        # A paired phone may start one as well. It names material and a limit, and neither sees nor changes the key.
        return _start(space, db, me, data, now)
    if op == "research_list":
        require(not data)
        items = []
        for row in db.execute("SELECT * FROM research_tasks WHERE member=? ORDER BY num DESC LIMIT 200", (me,)):
            task = json.loads(row["task"])
            items.append(dict(_view(row), kind=row["kind"], question=task["question"], materials=len(task["scope"]["materials"]),
                              limit=(task.get("consent") or {}).get("limit", 0)))
        return dict(items=items)
    if op == "research_findings":
        require(set(data) == {"id", "after"} and type(data["after"]) is int and data["after"] >= 0)
        row = _own(db, me, string(data, "id").upper())
        # A finding about something that the member may no longer open stays away.
        found = materials.library(db, me, now)
        rows = db.execute("SELECT * FROM research_found WHERE task=? AND sequence>? ORDER BY sequence LIMIT 201", (row["num"], data["after"])).fetchall()
        # `related` is what the small model said: true, false, or null when it was not asked or did not answer.
        items = [dict({key: one[key] for key in ("sequence", "material", "reason", "word", "at")},
                      title=materials.title(db, one["material"]) if one["material"] in found else "",
                      related=None if one["related"] is None else bool(one["related"])) for one in rows[:200]
                 if one["reason"] == "removed" or one["material"] in found]
        missed = db.execute("SELECT number FROM research_missed WHERE task=?", (row["num"],)).fetchone()
        return dict(items=items, next=rows[:200][-1]["sequence"] if rows else data["after"], hasMore=len(rows) > 200,
                    waiting=db.execute("SELECT count(*) FROM research_looks WHERE task=?", (row["num"],)).fetchone()[0], missed=missed[0] if missed else 0)
    require(set(data) == {"id"})
    row = _own(db, me, string(data, "id").upper())
    if op == "research_stop" and row["state"] not in ENDED:
        _tell(db, row["num"], now, state="finished")
        emit(db, me, op, fingerprint(row["id"]), at=now)
    return _view(_own(db, me, row["id"]))


# MARK: The work

def _tell(db, num, now, **changes):
    fields = "".join(f"{key}=?," for key in changes)
    db.execute(f"UPDATE research_tasks SET {fields}number=number+1,at=? WHERE num=?", (*changes.values(), now, num))


def recover(space):
    """The service was stopped during a step. What it may have cost stays counted, and the step is done again within the limit."""
    with space.transaction() as db:
        db.execute("UPDATE research_tasks SET state='waiting',number=number+1 WHERE state='running'")


def _member(space, db, row, now):
    """The member as long as they may use this service. Their tasks end with their access."""
    user = space.member(db, row["member"], now)
    if not user or user["role"] not in ("owner", "member"):
        raise Refused("stranger")


def worst(price, size, count, kind):
    """What a step costs at most: its draft, and once more with the draft to correct the citations.

    No model makes more tokens of a text than it has bytes. Each of the sources has a few words around it."""
    sent, room = size + count * 100 + 5_000, ROOM[kind]
    return math.ceil((2 * sent + room) * price[0] + 2 * room * price[1])


def _settle(db, row, work, found):
    """Put what it really cost in the place of the most that it could cost. Without the provider's numbers that stays."""
    usage, bill = found.get("usage"), found.get("cost")
    if type(bill) is int and bill > 0:
        cost = bill
    elif type(usage) is list and len(usage) == 2 and all(type(n) is int and 0 <= n < 10_000_000 for n in usage) and any(usage):
        cost = math.ceil(usage[0] * work["price"][0] + usage[1] * work["price"][1])
    else:
        return row
    less = work["cost"] - cost
    db.execute("UPDATE research_costs SET spent=max(0,spent-?) WHERE rowid=?", (less, work["receipt"]))
    db.execute("UPDATE research_tasks SET spent=max(0,spent-?) WHERE num=?", (less, row["num"]))
    return db.execute("SELECT * FROM research_tasks WHERE num=?", (row["num"],)).fetchone()


def _plan(db, row, task, now):
    """The originals in requests of a size, and how many paragraphs are too long for one. The same each time, because the revisions are fixed."""
    steps, room, whole, skipped = [[]], STEP, 0, 0
    for one in task["scope"]["materials"]:
        found = materials.text(db, row["member"], one["material"], one["revision"], now)
        if not found:
            raise Refused("material")
        for index, paragraph in enumerate(found["paragraphs"]):
            # All count, so that nobody keeps the service busy with texts that are then left out.
            whole += len(paragraph)
            if whole > WHOLE:
                raise Problem(413, "too_large")
            if len(paragraph) > STEP:
                # Sources are whole paragraphs, and this one does not fit into a request.
                skipped += 1
                continue
            if len(paragraph) > room and steps[-1]:
                steps.append([])
                room = STEP
            room -= len(paragraph)
            steps[-1].append(dict(kind=found["kind"], id=found["id"], rev=found["rev"], section=found["section"], paragraph=index,
                                  quote=paragraph, title=found["title"]))
    return (steps if steps[0] else []), skipped


def _next(space, now):
    """Take one step: settle what has to be checked, count its cost, and say what is to be sent. Nothing is sent inside of this."""
    with space.transaction() as db:
        db.create_function("doc_hash", 1, reading.doc_hash)
        db.create_function("has_text", 1, reading.has_text)
        row = db.execute("""SELECT * FROM research_tasks WHERE state='waiting' AND due<=? ORDER BY
                            (SELECT max(at) FROM research_costs c WHERE c.member=research_tasks.member),due,num LIMIT 1""", (now,)).fetchone()
        if not row:
            return None
        task = json.loads(row["task"])
        try:
            _member(space, db, row, now)
            reason = refusal(db, space.mode, row["member"], task, now)
            if reason:
                raise Refused(reason)
            if row["kind"] == "tracking":
                _track(space, db, row, task, now)
                return ()
            return _prepare(space, db, row, task, now)
        except Refused as problem:
            _tell(db, row["num"], now, state="refused", refusal=str(problem))
        except Problem as problem:
            print("研究任务未完成", problem.reason, flush=True)
            _tell(db, row["num"], now, state="failed")
        return ()


def _prepare(space, db, row, task, now):
    choice = chosen(space, db, row["member"])
    if not choice or fingerprint(name(choice)) != row["model"]:
        # The member agreed to another model, or took the key away.
        raise Refused("consent")
    price = price_of(space, choice)
    require(price, 409, "price_unknown")
    require(not storage.full(db, row["member"]), 413, "storage_limit")
    (steps, skipped), step = _plan(db, row, task, now), row["done"]
    if not steps:
        raise Refused("material")
    if step < len(steps):
        sources, kind = steps[step], "research"
    else:
        # The report is written from the paragraphs themselves, and not from what was said about them.
        flat, sources, kind = [one for part in steps for one in part], [], "report"
        places = {(one["kind"], one["id"], one["paragraph"]): one for one in flat}
        room, seen = REPORT, set()
        cited = [json.loads(found["cited"]) for found in db.execute("SELECT cited FROM research_steps WHERE task=? ORDER BY step", (row["num"],))]
        # One of each step in turn, so that the first articles do not take all the room.
        for index in range(max(map(len, cited), default=0)):
            for part in cited:
                place = tuple(part[index]) if index < len(part) else None
                if place in places and place not in seen and len(places[place]["quote"]) <= room and len(sources) < reports.SOURCES:
                    seen.add(place)
                    room -= len(places[place]["quote"])
                    sources.append(places[place])
        if not sources:
            return _nothing(db, row, now)
    cost = worst(price, _weight(sources, task["question"]), len(sources), kind)
    if row["spent"] + cost > task["consent"]["limit"]:
        raise Refused("consent")
    today = _today(db, row["member"], now)
    if today + cost > space.research["daily"]:
        # Goes on when the day has passed. The state says that it waits.
        require(cost <= space.research["daily"], 409, "daily_limit")
        db.execute("UPDATE research_tasks SET due=? WHERE num=?", (now + 3600, row["num"]))
        return ()
    # Counted before anything is sent, so a crash cannot hide a cost.
    db.execute("DELETE FROM research_costs WHERE at<=?", (now - 2 * DAY,))
    receipt = db.execute("INSERT INTO research_costs VALUES(?,?,?)", (row["member"], now, cost)).lastrowid
    _tell(db, row["num"], now, state="running", spent=row["spent"] + cost, whole=len(steps) + 1)
    return dict(num=row["num"], cost=cost, price=price, receipt=receipt, question=task["question"], model=row["model"], step=step, sources=sources, skipped=skipped,
                payload=dict(version=1, stage="answer", model=choice, most=list(price), kind=kind, question=task["question"], history=[],
                             materials=[dict(title=one["title"], text=one["quote"]) for one in sources]))


def _nothing(db, row, now):
    """The materials say nothing about the question. That is an end without a report, and no fault."""
    _tell(db, row["num"], now, state="finished", done=row["whole"])
    return ()


def _still(space, work, now, db):
    """Whether the step may go on or its answer be kept: not stopped, still a member, the same model, and the same open material."""
    row = db.execute("SELECT * FROM research_tasks WHERE num=?", (work["num"],)).fetchone()
    if not row or row["state"] != "running":
        return None
    db.create_function("doc_hash", 1, reading.doc_hash)
    db.create_function("has_text", 1, reading.has_text)
    _member(space, db, row, now)
    reason = refusal(db, space.mode, row["member"], json.loads(row["task"]), now)
    choice = chosen(space, db, row["member"])
    if reason or not choice or fingerprint(name(choice)) != work["model"]:
        raise Refused(reason or "consent")
    return row


def tick(space, clock=time.time, stop=None):
    """One step of one task. Members take turns, and the model is asked outside of every transaction."""
    if not space.research or not space.has_room():
        return False
    work = _next(space, int(clock()))
    if work is None:
        return False
    if not work:
        return True
    looked = [time.monotonic()]

    def cancelled():
        if stop and stop.is_set():
            return True
        if time.monotonic() < looked[0] + 3:
            return False
        looked[0] = time.monotonic()
        try:
            with space.transaction() as db:
                return _still(space, work, int(clock()), db) is None
        except Refused:
            return True

    try:
        found = space.worker.run(work["payload"], cancelled)
        problem = found.get("error")
    except Exception as failure:
        # Neither the question nor the key belongs into a log.
        found, problem = {}, type(failure).__name__
    if stop and stop.is_set():
        return False  # `recover` takes it up after the next start.
    now = int(clock())
    with space.transaction() as db:
        try:
            row = _still(space, work, now, db)
            if row is None:
                return True
            require(not problem, 409, "model")
            _keep(space, db, _settle(db, row, work, found), work, found, now)
        except Refused as refused:
            _tell(db, work["num"], now, state="refused", refusal=str(refused))
        except Problem as failure:
            print("研究任务未完成", failure.reason, flush=True)
            _tell(db, work["num"], now, state="failed")
    return True


def _keep(space, db, row, work, found, now):
    text, indices, sources = found.get("text"), found.get("sourceIndices"), work["sources"]
    require(type(text) is str and 0 < len(text) <= 32_000 and type(indices) is list
            and all(type(i) is int and 0 <= i < len(sources) for i in indices), 409, "model_answer")
    if work["payload"]["kind"] == "research":
        db.execute("INSERT OR REPLACE INTO research_steps VALUES(?,?,?)",
                   (row["num"], work["step"], json.dumps([[sources[i]["kind"], sources[i]["id"], sources[i]["paragraph"]] for i in indices])))
        _tell(db, row["num"], now, state="waiting", done=work["step"] + 1)
        return
    if not indices:
        _nothing(db, row, now)
        return
    # Sharing raises the revision of an article and leaves its text as it is.
    revs = {(one["kind"], one["id"]): 0 for one in sources}
    for kind, name_ in revs:
        revs[kind, name_] = materials.opened(db, row["member"], materials.name(kind, name_), now)["rev"]
    key = "research-" + fingerprint(row["member"] + row["id"])[:32]
    title = re.sub(r"\s+", " ", work["question"]).strip()[:80]
    body = f"{text}\n\n---\n\n由 Spark {'Cloud' if space.mode == 'cloud' else 'Team'} 研究生成，模型 {work['payload']['model']['model']}。请核对原文后再引用。"
    if work["skipped"]:
        body += f"有{work['skipped']}段原文过长，没有读。"
    db.execute("SAVEPOINT report")
    try:
        # Every number of the text stands for one of these, so all of them are kept in their order.
        reports._save(space, db, row["member"], dict(id=key, base=0, title=title, body=body, request=key,
                                                    sources=[dict({part: one[part] for part in ("kind", "id", "section", "paragraph", "quote")}, rev=revs[one["kind"], one["id"]])
                                                             for one in sources]), now)
    except BaseException:
        db.execute("ROLLBACK TO report")
        raise
    finally:
        db.execute("RELEASE report")
    _tell(db, row["num"], now, state="finished", done=row["whole"], result=materials.name("doc", key))


def _track(space, db, row, task, now):
    """Looks at what changed on the shelf since the last time. It sends nothing. What is new waits for the small model, if there is one."""
    me, place = row["member"], json.loads(row["place"])
    found = materials.library(db, me, now)
    materials.update(db, me, now, found)
    scope = {one["material"] for one in task["scope"]["materials"]}
    words = [word for word in dict.fromkeys(part.strip() for part in re.split(r"[\n，,、；;]", task["question"])) if 2 <= len(word) <= 60][:20]
    if not space.tracker:
        # The administrator took the model away. Names that were found go to the member as they are.
        for one in db.execute("SELECT * FROM research_looks WHERE task=? ORDER BY place", (row["num"],)).fetchall():
            if one["word"]:
                _found(db, row["num"], one["material"], "added", one["word"], one["at"])
            else:
                _missed(db, row["num"])
        db.execute("DELETE FROM research_looks WHERE task=?", (row["num"],))
    # What a slow model has not read yet takes room from today, so the queue never grows without end.
    looks = db.execute("SELECT count(*) FROM research_looks WHERE task=?", (row["num"],)).fetchone()[0]
    for _ in range(materials.KEPT // materials.PAGE + 1):
        page = materials.changes_after(db, me, place, materials.PAGE)
        for change in page["changes"]:
            material, reason, word = change["material"], None, ""
            if material in scope and change["kind"] != "granted":
                reason = change["kind"]
            elif change["kind"] == "added" and found.get(material, ("", False))[1]:
                word = _mentions(db, material, words)
                if space.tracker and looks < LOOKS:
                    looks += 1
                    db.execute("INSERT OR REPLACE INTO research_looks(task,material,revision,word,at,place,due) VALUES(?,?,?,?,?,?,?)",
                               (row["num"], material, found[material][0], word, change["at"], 0 if word else looks, now))
                    continue
                if space.tracker and not word:
                    _missed(db, row["num"])
                reason = "added" if word else None
            if reason:
                _found(db, row["num"], material, reason, word, change["at"])
        place = page["next"]
        if not page["hasMore"]:
            break
    db.execute("UPDATE research_tasks SET place=?,due=? WHERE num=?", (json.dumps(place), now + DAY, row["num"]))
    _tell(db, row["num"], now, done=row["done"] + 1, whole=row["done"] + 1)


def _found(db, num, material, reason, word, at, related=None):
    number = db.execute("SELECT coalesce(max(sequence),0)+1 FROM research_found WHERE task=?", (num,)).fetchone()[0]
    db.execute("INSERT INTO research_found VALUES(?,?,?,?,?,?,?)", (num, number, material, reason, word, at, related))
    db.execute("DELETE FROM research_found WHERE task=? AND sequence<=?", (num, number - 2000))


def _missed(db, num):
    db.execute("INSERT INTO research_missed VALUES(?,1) ON CONFLICT(task) DO UPDATE SET number=number+1", (num,))


def _open_look(space, db, one, now):
    """The task and the text, or None when the task ended or the text is no longer this one. Checked before the model is asked and again after."""
    db.create_function("doc_hash", 1, reading.doc_hash)
    db.create_function("has_text", 1, reading.has_text)
    row = db.execute("SELECT * FROM research_tasks WHERE num=?", (one["task"],)).fetchone()
    if not row or row["state"] != "waiting":
        return None
    task = json.loads(row["task"])
    try:
        _member(space, db, row, now)
    except Refused:
        return None
    if refusal(db, space.mode, row["member"], task, now):
        return None
    found = materials.text(db, row["member"], one["material"], one["revision"], now)
    return found and (task, found)


def look(space, clock=time.time, stop=None):
    """Let the small model read one new material for one task. It only adds: a name that was found stays found whatever the model says."""
    if not space.research or not space.tracker:
        return False
    now = int(clock())
    with space.transaction() as db:
        one = db.execute("SELECT * FROM research_looks WHERE due<=? ORDER BY tries,place,task LIMIT 1", (now,)).fetchone()
        if not one:
            return False
        owner = db.execute("SELECT member FROM research_tasks WHERE num=?", (one["task"],)).fetchone()
        present = materials.library(db, owner["member"], now).get(one["material"]) if owner else None
        if present and present[1] and present[0] != one["revision"]:
            # Changed since it was found. The present text is read.
            db.execute("UPDATE research_looks SET revision=? WHERE task=? AND material=?", (present[0], one["task"], one["material"]))
            one = dict(one, revision=present[0])
        opened = _open_look(space, db, one, now)
        if not opened:
            db.execute("DELETE FROM research_looks WHERE task=? AND material=?", (one["task"], one["material"]))
            return True
    task, text = opened
    try:
        related = tracking_model.related(space.tracker, task["question"], text["title"], "\n".join(text["paragraphs"]), one["word"])
    except Problem as problem:
        print("跟踪用的小模型没有回答", problem.reason, flush=True)
        related = None
    if stop and stop.is_set():
        return False
    now = int(clock())
    with space.transaction() as db:
        mine = (one["task"], one["material"])
        if not db.execute("SELECT 1 FROM research_looks WHERE task=? AND material=? AND revision=?", (*mine, one["revision"])).fetchone():
            return True
        if not _open_look(space, db, one, now):
            return True  # The next round reads the new text or lets it go.
        if related is None and not one["word"] and one["tries"] + 1 < TRIES:
            db.execute("UPDATE research_looks SET tries=tries+1,due=? WHERE task=? AND material=?", (now + 3600, *mine))
            return True
        db.execute("DELETE FROM research_looks WHERE task=? AND material=?", mine)
        if one["word"] or related:
            _found(db, one["task"], one["material"], "added", one["word"], one["at"], related)
            _tell(db, one["task"], now)
        elif related is None:
            _missed(db, one["task"])
    return True


def _mentions(db, material, words):
    kind, key = materials.resource(material)
    row = db.execute("SELECT title||char(10)||body FROM docs WHERE id=?" if kind == "doc" else
                     "SELECT coalesce((SELECT title FROM job_titles WHERE job=jobs.id),'')||char(10)||coalesce(transcript,'')||coalesce(summary,'') FROM jobs WHERE id=?",
                     (key,)).fetchone()
    text = (row[0] or "").casefold() if row else ""
    return next((word for word in words if word.casefold() in text), "")


def start(space, stop):
    """One task at a time, in a thread of its own, so research never holds up episodes or feeds. The slow small model has another one."""
    import threading
    if not space.research:
        return []
    recover(space)

    def work(step):
        while not stop.is_set():
            try:
                if not step(space, stop=stop):
                    stop.wait(10)
            except Exception as problem:
                if stop.is_set():
                    return
                print("研究调度异常", type(problem).__name__, flush=True)
                try:
                    if step is tick:
                        recover(space)
                except Exception:
                    pass  # The next round tries again.
                stop.wait(60)
    threads = [threading.Thread(target=work, args=(step,), name=name_, daemon=True)
               for step, name_ in ((tick, "research"), *([(look, "tracking")] if space.tracker else []))]
    for thread in threads:
        thread.start()
    return threads
