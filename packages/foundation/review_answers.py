"""Questions about chosen paragraphs, answered by the member's own model at the member's expense.

An answer is kept in memory only, until it is fetched or an hour has passed. The client saves it with its session."""
import json
import threading
import time

from . import reading, review_sessions
from .member_models import chosen
from .workspace import Problem, fingerprint, require, string

OPERATIONS = ("review_ask", "review_answer", "review_stop")
KINDS = ("answer", "research", "report")
MATERIAL = 60_000   # characters of quoted text in one request
HISTORY = 24_000
KEPT = 3600
PER_MEMBER = 5
TURNS = threading.BoundedSemaphore(4)
_LOCK = threading.Lock()


def available(space, role, paired):
    # Paired devices can neither see nor use the key, like the settings of the model.
    return bool(space.own_models and space.mode in ("team", "cloud") and role != "guest" and not paired)


def _own(db, member, sources, now):
    """Titles of the sources. What others shared may be read here, but not sent to a company of the reader's choice."""
    titles = {}
    for source in sources:
        key = source["kind"], source["id"]
        if key in titles:
            continue
        item = reading.material(db, dict(me=member, guest=False, now=now), dict(kind=key[0], id=key[1]), now=now)
        require(item["owner"] == member, 403, "not_owner")
        # A report can hold the words of articles that belong to others.
        require(key[0] != "doc" or not db.execute("SELECT 1 FROM report_access WHERE report=?", (key[1],)).fetchone(), 403, "not_owner")
        titles[key] = item["title"]
    return titles


def _check(data):
    require(set(data) == {"id", "kind", "question", "history", "sources", "model"})
    string(data, "id")
    string(data, "model", 200)
    require(data["kind"] in KINDS)
    string(data, "question", 4800)
    history = data["history"]
    require(type(history) is list and len(history) <= 12)
    for turn in history:
        require(type(turn) is dict and set(turn) == {"role", "text"} and turn["role"] in ("user", "assistant"))
        string(turn, "text", 32000)
    require(sum(len(turn["text"]) for turn in history) <= HISTORY, 413, "too_large")


def _state(entry):
    result = {name: entry[name] for name in ("id", "state", "kind", "model")}
    if entry["state"] == "done":
        result.update(text=entry["text"], sourceIndices=entry["sourceIndices"])
    if entry["state"] == "failed":
        result.update(reason=entry["reason"])
    return result


def _tidy(answers, now):
    for key in [key for key, entry in answers.items() if entry["ended"] and entry["ended"] + KEPT <= now]:
        del answers[key]


def _identify(space, token):
    with space.transaction(token) as c:
        now = int(time.time())
        space.freeze_due(c, now)
        info = space.dispatch(c, "capabilities", token, {}, now, {})
        require(info["reviewAnswers"] is True, 403, "access_denied")
        return info["member"]


def _work(space, entry, task):
    try:
        found = space.worker.run(task, entry["stop"].is_set)
        reason = found.get("error")
        if not reason:
            text, indices = found["text"], found["sourceIndices"]
            require(type(text) is str and 0 < len(text) <= 32000 and type(indices) is list
                    and all(type(i) is int and 0 <= i < len(task["materials"]) for i in indices))
            result = dict(state="done", text=text, sourceIndices=indices)
        else:
            result = dict(state="failed", reason=str(reason))
    except Exception as problem:
        # Interrupted, out of time, or an answer that is none. Neither the question nor the key belongs into a log.
        late = isinstance(problem, Problem) and str(problem) == "interrupted"
        result = dict(state="failed", reason="stopped" if entry["stop"].is_set() else "model_slow" if late else "model_down")
    finally:
        TURNS.release()
    with _LOCK:
        entry.update(result, ended=time.time())


def _ask(space, token, data):
    _check(data)
    digest = fingerprint(json.dumps(data, sort_keys=True))
    entry = dict(id=data["id"], kind=data["kind"], model=data["model"], digest=digest, state="running", ended=0,
                 stop=threading.Event())
    held = None
    try:
        with space.transaction(token) as c:
            now = int(time.time())
            space.freeze_due(c, now)
            info = space.dispatch(c, "capabilities", token, {}, now, {})
            require(info["reviewAnswers"] is True, 403, "access_denied")
            me = info["member"]
            with _LOCK:
                _tidy(space.answers, now)
                known = space.answers.get((me, data["id"]))
                if known:
                    # The same question again after a lost reply. It is not asked, or paid, twice.
                    require(known["digest"] == digest, 409, "request_changed")
                    return _state(known)
            choice = chosen(space, c, me)
            require(choice and choice["model"] == data["model"], 409, "terms_changed")
            c.create_function("doc_hash", 1, fingerprint)
            c.create_function("has_text", 1, reading.has_text)
            sources = review_sessions.check_sources(c, me, data["sources"], now, saving=True)
            require(sum(len(source["quote"]) for source in sources) <= MATERIAL, 413, "too_large")
            titles = _own(c, me, sources, now)
            task = dict(version=1, stage="answer", model=choice, kind=data["kind"], question=data["question"], history=data["history"],
                        materials=[dict(title=titles[source["kind"], source["id"]], text=source["quote"]) for source in sources])
            # Within the transaction, so that whoever removes the member or the model finds this entry.
            with _LOCK:
                mine = [key for key in space.answers if key[0] == me]
                require(not any(space.answers[key]["state"] == "running" for key in mine), 409, "answer_running")
                require(TURNS.acquire(blocking=False), 503, "busy")
                held = me, data["id"]
                for key in mine[:max(0, len(mine) + 1 - PER_MEMBER)]:
                    del space.answers[key]
                entry["thread"] = threading.Thread(target=_work, args=(space, entry, task), daemon=True)
                space.answers[held] = entry
        entry["thread"].start()
    except BaseException:
        if held:
            with _LOCK:
                space.answers.pop(held, None)
            TURNS.release()
        raise
    with _LOCK:
        return _state(entry)


def call(space, op, token, data):
    """Runs outside of the caller's transaction, because a model may take minutes."""
    require(type(data) is dict)
    if op == "review_ask":
        return _ask(space, token, data)
    require(set(data) == {"id"})
    string(data, "id")
    me = _identify(space, token)
    with _LOCK:
        _tidy(space.answers, time.time())
        entry = space.answers.get((me, data["id"]))
        require(entry, 404, "not_found")
        if op == "review_stop":
            entry["stop"].set()
        return _state(entry)


def forget(space, member):
    """The member left or took the model away. Nothing more is sent for them, and nothing stays."""
    with _LOCK:
        for key in [key for key in space.answers if key[0] == member]:
            space.answers.pop(key)["stop"].set()


def close(space):
    """The service ends. The worker has been told to stop, so the processes end too."""
    with _LOCK:
        entries = list(space.answers.values())
    for entry in entries:
        if entry["thread"].ident:
            entry["thread"].join()
