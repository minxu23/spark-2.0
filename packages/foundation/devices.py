"""Device credentials are short lived, revocable and never grant account administration."""
import secrets

from .workspace import emit, fingerprint, require, string, uid


def initialize(db):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS pairing(
          id TEXT PRIMARY KEY, secret TEXT UNIQUE, member TEXT, expires INTEGER);
        CREATE TABLE IF NOT EXISTS devices(
          id TEXT PRIMARY KEY, secret TEXT UNIQUE, member TEXT, label TEXT, expires INTEGER);
    """)


def redeem(db, token, data, now, member):
    digest = fingerprint(token)
    pair = db.execute("SELECT * FROM pairing WHERE secret=? AND expires>?", (digest, now)).fetchone()
    require(pair and member(db, pair["member"]), 403, "invalid_pairing")
    key, secret = uid(), secrets.token_urlsafe(32)
    expires = now + 30 * 86400
    db.execute("DELETE FROM pairing WHERE id=?", (pair["id"],))
    db.execute("INSERT INTO devices VALUES(?,?,?,?,?)",
               (key, fingerprint(secret), pair["member"], string(data, "label", 60), expires))
    emit(db, pair["member"], "paired", key)
    return dict(id=key, token=secret, expires=expires)


def manage(db, op, me, data, now):
    if op == "pair":
        key, secret = uid(), secrets.token_urlsafe(32)
        expires = now + 300
        db.execute("INSERT INTO pairing VALUES(?,?,?,?)", (key, fingerprint(secret), me, expires))
        emit(db, me, op, key)
        return dict(id=key, pairing=secret, expires=expires)
    if op == "devices":
        return {"items": [dict(row) for row in db.execute(
            "SELECT id,label,expires FROM devices WHERE member=? AND expires>?", (me, now))]}
    key = string(data, "id")
    device = db.execute("DELETE FROM devices WHERE id=? AND member=?", (key, me))
    pending = db.execute("DELETE FROM pairing WHERE id=? AND member=?", (key, me))
    require(device.rowcount or pending.rowcount, 404, "unknown_device")
    emit(db, me, op, key)
    return {"revoked": True}
