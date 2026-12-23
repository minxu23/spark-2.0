"""Device credentials are short lived, revocable and never grant account administration."""
import secrets
import unicodedata

LIFETIME = 30 * 86400
WINDOW = 300
# An expired device stays on record this long, so that its phone can tell expiry from removal.
REMEMBERED = 90 * 86400

from .workspace import Problem, emit, new_credential, require, string, uid


def initialize(db):
    db.execute("""
        CREATE TABLE IF NOT EXISTS pairing(
          id TEXT PRIMARY KEY, secret TEXT UNIQUE, member TEXT, expires INTEGER)
    """)
    db.execute("""
        CREATE TABLE IF NOT EXISTS devices(
          id TEXT PRIMARY KEY, secret TEXT UNIQUE, member TEXT, label TEXT, expires INTEGER)
    """)
    # A code that needs confirmation keeps one row from issue to answer. It lives beside the older tables,
    # so an existing database gains it without a rebuild, and an older service never honours a waiting phone.
    db.execute("""
        CREATE TABLE IF NOT EXISTS pair_requests(
          id TEXT PRIMARY KEY, code TEXT UNIQUE NOT NULL, member TEXT NOT NULL, expires INTEGER NOT NULL,
          state TEXT NOT NULL DEFAULT 'issued', secret TEXT UNIQUE, label TEXT, digits TEXT)
    """)
    db.execute("""
        CREATE TRIGGER IF NOT EXISTS retire_pair_request AFTER DELETE ON pair_requests
        BEGIN
            INSERT OR IGNORE INTO retired_tokens(token) VALUES(OLD.code);
            INSERT OR IGNORE INTO retired_tokens(token) SELECT OLD.secret WHERE OLD.secret IS NOT NULL;
        END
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


class Expired(Problem):
    """The same refusal as for a removed device, with one more field that older clients ignore."""
    expired = True

    def __init__(self):
        super().__init__(403, "access_denied")


def expired(db, digest, now, member):
    row = db.execute("SELECT member FROM devices WHERE secret=? AND expires<=?", (digest, now)).fetchone()
    return bool(row and member(db, row["member"], now))


def expire(db, now):
    db.execute("DELETE FROM devices WHERE expires<=?", (now - REMEMBERED,))
    db.execute("DELETE FROM pair_requests WHERE expires<=?", (now,))


def clear(db, member):
    for table in ("devices", "pairing", "pair_requests"):
        db.execute(f"DELETE FROM {table} WHERE member=?", (member,))


def redeem(db, digest, data, now, member, service):
    request = db.execute("SELECT * FROM pair_requests WHERE code=? AND expires>?", (digest, now)).fetchone()
    pair = request or db.execute("SELECT * FROM pairing WHERE secret=? AND expires>?", (digest, now)).fetchone()
    require(pair and member(db, pair["member"], now), 403, "invalid_pairing")
    require(not request or request["state"] == "issued", 403, "pairing_used")
    # A phone that chose the credential itself can ask for its status after a lost reply.
    secret = string(data, "next") if "next" in data else secrets.token_urlsafe(32)
    replacement = new_credential(db, secret)
    # The label stands beside the button that lets the phone in. Invisible characters could disguise it.
    label = "".join(char for char in string(data, "label", 60) if unicodedata.category(char) not in ("Cc", "Cf", "Zl", "Zp"))
    require(label.strip())
    if request:
        expires, digits = now + WINDOW, f"{secrets.randbelow(10000):04d}"
        db.execute("UPDATE pair_requests SET state='waiting',secret=?,label=?,digits=?,expires=? WHERE id=?",
                   (replacement, label, digits, expires, pair["id"]))
        emit(db, pair["member"], "pair_request", pair["id"])
        return dict(id=pair["id"], token=secret, expires=expires, state="waiting", digits=digits, service=service)
    key, expires = uid(), now + LIFETIME
    db.execute("DELETE FROM pairing WHERE id=?", (pair["id"],))
    db.execute("INSERT INTO devices VALUES(?,?,?,?,?)", (key, replacement, pair["member"], label, expires))
    emit(db, pair["member"], "paired", key)
    return dict(id=key, token=secret, expires=expires)


def own(db, op, digest, now, member, service, event):
    """What a phone may ask about its own credential, before and after the answer."""
    request = db.execute("SELECT * FROM pair_requests WHERE secret=? AND expires>?", (digest, now)).fetchone()
    device = request or db.execute("SELECT * FROM devices WHERE secret=?", (digest,)).fetchone()
    require(device and member(db, device["member"], now), 403, "access_denied")
    event.update(actor=device["member"], target=device["id"])
    if op == "pair_status":
        if device["expires"] <= now:
            raise Expired()
        result = dict(id=device["id"], state=request["state"] if request else "allowed",
                      expires=device["expires"], service=service)
        return dict(result, digits=request["digits"]) if request else result
    db.execute("DELETE FROM pair_requests WHERE id=?", (device["id"],))
    db.execute("DELETE FROM devices WHERE id=?", (device["id"],))
    emit(db, device["member"], op, device["id"])
    return {"revoked": True}


def waiting(db, digest, now):
    return db.execute("SELECT 1 FROM pair_requests WHERE secret=? AND expires>?", (digest, now)).fetchone()


def manage(db, op, me, data, now):
    if op == "pair":
        confirm = data.get("confirm", False)
        require(type(confirm) is bool)
        key, secret = uid(), secrets.token_urlsafe(32)
        digest = new_credential(db, secret)
        expires = now + WINDOW
        # One code at a time. An answered request stays until it expires, so that its phone can learn the answer.
        for table, where in (("pairing", ""), ("pair_requests", " AND state IN ('issued','waiting')")):
            for previous in db.execute(f"SELECT id FROM {table} WHERE member=?{where}", (me,)).fetchall():
                db.execute(f"DELETE FROM {table} WHERE id=?", (previous["id"],))
                emit(db, me, "pair_superseded", previous["id"])
        if confirm:
            db.execute("INSERT INTO pair_requests(id,code,member,expires) VALUES(?,?,?,?)", (key, digest, me, expires))
        else:
            db.execute("INSERT INTO pairing VALUES(?,?,?,?)", (key, digest, me, expires))
        emit(db, me, op, key)
        return dict(id=key, pairing=secret, expires=expires, **({"confirm": True} if confirm else {}))
    if op == "devices":
        # Left out when empty, which is also the answer that older clients know.
        ended = [dict(row) for row in db.execute(
            "SELECT id,label,expires FROM devices WHERE member=? AND expires<=? ORDER BY expires DESC", (me, now))]
        return {"items": [dict(row) for row in db.execute(
                    "SELECT id,label,expires FROM devices WHERE member=? AND expires>?", (me, now))],
                "requests": [dict(row) for row in db.execute(
                    "SELECT id,label,digits,expires FROM pair_requests WHERE member=? AND state='waiting' AND expires>?",
                    (me, now))],
                **({"expired": ended} if ended else {})}
    key = string(data, "id")
    if op in ("pair_allow", "pair_deny"):
        request = db.execute("SELECT * FROM pair_requests WHERE id=? AND member=? AND expires>?", (key, me, now)).fetchone()
        require(request and request["state"] != "issued", 404, "unknown_device")
        # Repeating the same answer after a lost reply is harmless. Changing it is not.
        answer = "allowed" if op == "pair_allow" else "denied"
        require(request["state"] in ("waiting", answer), 409, "already_answered")
        if request["state"] == "waiting":
            # An allowed credential moves to the devices table. A denied one stays here until it expires.
            db.execute("UPDATE pair_requests SET state=?,secret=? WHERE id=?",
                       (answer, None if op == "pair_allow" else request["secret"], key))
            if op == "pair_allow":
                db.execute("INSERT INTO devices VALUES(?,?,?,?,?)",
                           (key, request["secret"], me, request["label"], now + LIFETIME))
            emit(db, me, "paired" if op == "pair_allow" else op, key)
        return {"state": answer}
    removed = [db.execute(f"DELETE FROM {table} WHERE id=? AND member=?", (key, me)).rowcount
               for table in ("devices", "pairing", "pair_requests")]
    require(any(removed), 404, "unknown_device")
    emit(db, me, op, key)
    return {"revoked": True}
