"""Device credentials are short lived, revocable and never grant account administration."""
import secrets

from .workspace import emit, new_credential, require, string, uid


def initialize(db):
    db.execute("""
        CREATE TABLE IF NOT EXISTS pairing(
          id TEXT PRIMARY KEY, secret TEXT UNIQUE, member TEXT, expires INTEGER)
    """)
    db.execute("""
        CREATE TABLE IF NOT EXISTS devices(
          id TEXT PRIMARY KEY, secret TEXT UNIQUE, member TEXT, label TEXT, expires INTEGER)
    """)
    for table in ("pairing", "devices"):
        db.execute(f"""
            CREATE TRIGGER IF NOT EXISTS retire_{table}_secret AFTER DELETE ON {table}
            WHEN OLD.secret IS NOT NULL
            BEGIN
                INSERT OR IGNORE INTO retired_tokens(token) VALUES(OLD.secret);
            END
        """)

    # Legacy rows have no issuance timestamp. The old issuer appended rows in issuance order.
    superseded = db.execute("""
        SELECT id,member FROM pairing
        WHERE rowid NOT IN (SELECT MAX(rowid) FROM pairing GROUP BY member)
        ORDER BY rowid
    """).fetchall()
    for pair in superseded:
        db.execute("DELETE FROM pairing WHERE id=?", (pair["id"],))
        emit(db, pair["member"], "pair_superseded", pair["id"])
    db.execute("CREATE UNIQUE INDEX IF NOT EXISTS pairing_by_member ON pairing(member)")


def redeem(db, digest, data, now, member):
    pair = db.execute("SELECT * FROM pairing WHERE secret=? AND expires>?", (digest, now)).fetchone()
    require(pair and member(db, pair["member"], now), 403, "invalid_pairing")
    key, secret = uid(), secrets.token_urlsafe(32)
    replacement = new_credential(db, secret)
    label = string(data, "label", 60)
    expires = now + 30 * 86400
    db.execute("DELETE FROM pairing WHERE id=?", (pair["id"],))
    db.execute("INSERT INTO devices VALUES(?,?,?,?,?)", (key, replacement, pair["member"], label, expires))
    emit(db, pair["member"], "paired", key)
    return dict(id=key, token=secret, expires=expires)


def manage(db, op, me, data, now):
    if op == "pair":
        key, secret = uid(), secrets.token_urlsafe(32)
        digest = new_credential(db, secret)
        expires = now + 300
        previous = db.execute("SELECT id FROM pairing WHERE member=?", (me,)).fetchone()
        if previous:
            db.execute("DELETE FROM pairing WHERE member=?", (me,))
            emit(db, me, "pair_superseded", previous["id"])
        db.execute("INSERT INTO pairing VALUES(?,?,?,?)", (key, digest, me, expires))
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
