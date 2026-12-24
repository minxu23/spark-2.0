"""The model that each member chose for episodes, with the member's own key and at the member's expense.

Keys lie in files beside the database, so they are in no backup, export or answer of the service.
"""
import json
import os
from pathlib import Path
import re
from threading import BoundedSemaphore

from .subscription_fetch import _target
from .workspace import Problem, emit, fingerprint, require, string

OPERATIONS = {"model_settings", "model_save", "model_remove"}
PROVIDERS = ("openrouter", "anthropic", "compatible")
SCHEMA = """
CREATE TABLE IF NOT EXISTS member_models(
    member TEXT PRIMARY KEY, provider TEXT NOT NULL, model TEXT NOT NULL, base TEXT NOT NULL, automatic INTEGER NOT NULL);
"""
TESTS = BoundedSemaphore(4)


def _file(space, member):
    return Path(space.path).parent / "model-keys" / fingerprint(member)


def _key(space, row):
    """The key, if it was entered for the service in this row. A file can be newer than the database."""
    try:
        saved = json.loads(_file(space, row["member"]).read_text())
    except (OSError, ValueError):
        return ""
    return saved["key"] if (saved["provider"], saved["base"]) == (row["provider"], row["base"]) else ""


def _store(space, member, **saved):
    path = _file(space, member)
    path.parent.mkdir(mode=0o700, exist_ok=True)
    fresh = path.with_suffix(".new")
    fresh.unlink(missing_ok=True)
    with open(fresh, "x", opener=lambda name, flags: os.open(name, flags, 0o600)) as out:
        out.write(json.dumps(saved))
        out.flush()
        os.fsync(out.fileno())
    fresh.replace(path)


def forget(space, c, member):
    from . import review_answers
    review_answers.forget(space, member)
    c.execute("DELETE FROM member_models WHERE member=?", (member,))
    _file(space, member).unlink(missing_ok=True)


def chosen(space, c, member):
    """The complete choice with its key, or None. Nothing here is ever replaced by another model."""
    row = c.execute("SELECT * FROM member_models WHERE member=?", (member,)).fetchone() if space.own_models else None
    key = _key(space, row) if row else ""
    return dict(provider=row["provider"], model=row["model"], base=row["base"], automatic=bool(row["automatic"]), key=key) if key else None


def name(choice):
    """What a task remembers about the choice that its member agreed to."""
    return "\n".join((choice["provider"], choice["base"], choice["model"])) if choice else ""


def settings(space, c, member):
    row = c.execute("SELECT * FROM member_models WHERE member=?", (member,)).fetchone()
    if not row:
        return dict(provider="", model="", base="", automatic=False, saved=False)
    return dict(provider=row["provider"], model=row["model"], base=row["base"], automatic=bool(row["automatic"]),
                saved=bool(_key(space, row)))


def call(space, c, op, member, data, now):
    require(space.own_models, 503, "worker_disabled")
    if op == "model_settings":
        require(not data)
        return settings(space, c, member)
    if op == "model_remove":
        require(not data)
        forget(space, c, member)
        emit(c, member, op, member, at=now)
        return settings(space, c, member)
    require({"provider", "model", "base", "automatic"} <= set(data) <= {"provider", "model", "base", "automatic", "key"})
    provider, base = string(data, "provider"), data["base"]
    require(provider in PROVIDERS and type(data["automatic"]) is bool)
    model = string(data, "model", 200)
    require(re.fullmatch(r"[!-~]+", model), 400, "invalid_model")
    require(isinstance(base, str) and bool(base) == (provider == "compatible"), 400, "invalid_address")
    if base:
        try:
            parts, _ = _target(base)
        except ValueError:
            raise Problem(400, "invalid_address") from None
        require(len(base) <= 500 and not parts.query and not parts.fragment, 400, "invalid_address")
        base = base.rstrip("/")
    if "key" in data:
        key = string(data, "key", 1000)
        require(re.fullmatch(r"[!-~]{8,}", key), 400, "invalid_key")
    else:
        # A saved key belongs to the service it was entered for.
        before = settings(space, c, member)
        require(before["saved"] and (before["provider"], before["base"]) == (provider, base), 400, "key_required")
        key = None
    c.execute("INSERT OR REPLACE INTO member_models VALUES(?,?,?,?,?)", (member, provider, model, base, data["automatic"]))
    emit(c, member, op, member, at=now)
    if key is not None:
        _store(space, member, provider=provider, base=base, key=key)
    return settings(space, c, member)


def test(space, token, data):
    """One short request to the saved model. It runs outside of every transaction."""
    require(data == {})
    with space.transaction(token) as c:
        import time
        now = int(time.time())
        space.freeze_due(c, now)
        info = space.dispatch(c, "capabilities", token, {}, now, {})
        require(info["memberModels"] is True, 403, "access_denied")
        choice = chosen(space, c, info["member"])
        require(choice, 409, "model_unavailable")
    require(TESTS.acquire(blocking=False), 500, "busy")
    try:
        result = space.worker.run(dict(version=1, stage="test", model=choice), lambda: False)
    except Problem:
        result = {"error": "model_down"}
    finally:
        TESTS.release()
    return dict(ok=result.get("ok") is True, reason=str(result.get("error") or ""))
