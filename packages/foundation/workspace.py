"""One database per workspace. Transactions recheck the caller on every operation."""
import hashlib
import json
import os
import secrets
import re
import shutil
import sqlite3
import time
import uuid
from contextlib import closing, contextmanager
from time import monotonic

from .turns import Turns


DEFAULT_QUOTA = 100
# Anyone can cause rejected requests, so each kind keeps only its latest audit rows.
REJECTIONS_KEPT = 200
# Clients give up after 30 seconds.
TURN_WAIT = 20
COMPARING = Turns()
# A full disk would also stop sign-in, withdrawals and backups. Stop adding content before that.
DISK_RESERVE = 512 * 1024 * 1024
# Requests that change nothing. They run side by side and never wait for a write.
READING = frozenset({
    "capabilities", "search", "versions", "pull", "read", "sharing", "shelf", "reader", "reading_earlier", "shelf_facets", "brief", "home", "sources", "folds", "related",
    "look_back", "noted", "topics", "review_find",
    "report_get", "personal_get", "continuity_list", "review_get", "handoff_resolve", "jobs", "status", "preview", "storage",
    "public_sources", "public_latest", "public_marks", "subscription_sources", "subscription_inbox",
    "model_settings", "relays", "articles",
    "investment_list", "investment_get", "investment_history", "investment_material_read",
    "investment_context", "investment_today", "investment_lessons", "investment_funding",
})
# These open one thing and are done in milliseconds.
QUICK = frozenset({"capabilities", "read", "versions", "sharing", "reader", "personal_get", "status", "preview",
                   "storage", "model_settings", "relays", "articles", "subscription_sources"})
# Python runs one thread at a time. More long requests at once slow each other down so much that all of them end later.
# So two members may ask for lists at the same time, and what is quick never waits behind lists.
LISTS_AT_ONCE, QUICK_AT_ONCE = 2, 2
# Changes first go to a file beside the database. SQLite starts it anew only when nobody reads,
# so while requests overlap without a gap the service has to do that itself.
LOG_LIMIT = 64 * 1024 * 1024
LOG_PAUSE = 10
GROWING = frozenset({
    "put", "submit", "publication_publish", "review_save", "report_save", "personal_patch", "topic_merge", "topic_restore", "mark_read", "reading_save", "public_collect",
    "subscription_save", "subscription_clip", "subscription_check", "subscription_plan", "subscription_confirm", "subscription_start",
    "investment_create", "investment_write", "investment_project_save", "investment_material_add", "research_start",
})
# The access of a guest has ended, and the audit does not say so yet.
GUEST_ENDED = """role='guest' AND expires>0 AND expires<=?
              AND (active OR EXISTS (
                  SELECT 1 FROM audit WHERE action='revoke' AND result='success'
                    AND actor='owner' AND target=members.id AND at>=members.expires
              ))
              AND NOT EXISTS (
                  SELECT 1 FROM audit WHERE action='guest_expired'
                    AND actor=members.id AND target=members.id AND at>=members.expires
              )"""
AUDITED_MEMBERSHIP = frozenset({
    "account_export", "account_delete_request", "account_delete_cancel",
    "invite", "invitations", "withdraw", "join", "revoke", "recover_member",
    "recover_join", "pair", "redeem", "unpair", "rotate", "members", "devices", "audit", "guest_access",
    "pair_allow", "pair_deny", "pair_leave", "storage_limit",
})


class Problem(Exception):
    def __init__(self, code, reason, **detail):
        """Detail goes out beside the reason, where older clients ignore it."""
        self.code, self.reason, self.detail = code, reason, detail
        super().__init__(reason)


def require(ok, code=400, reason="invalid_request"):
    if not ok:
        raise Problem(code, reason)


def fingerprint(s):
    return hashlib.sha256(s.encode()).hexdigest()


def new_credential(c, key):
    require(re.fullmatch(r"[a-zA-Z0-9_-]{43,128}", key))
    digest = fingerprint(key)
    for table, column in (("members", "token"), ("devices", "secret"), ("invites", "secret"),
                          ("pairing", "secret"), ("pair_requests", "code"), ("pair_requests", "secret"),
                          ("retired_tokens", "token")):
        require(not c.execute(f"SELECT 1 FROM {table} WHERE {column}=?", (digest,)).fetchone(),
                409, "invalid_credential")
    return digest


def uid():
    return uuid.uuid4().hex


def string(data, key, size=128):
    v = data.get(key)
    require(isinstance(v, str) and 0 < len(v) <= size and v.strip())
    return v


def check_revision(row, data):
    revision = data.get("rev")
    require(type(revision) is int and revision == row["rev"], 409, "revision_conflict")


def emit(c, who, action, target, result="success", *, invitation_id=None, at=None):
    c.execute("INSERT INTO audit(actor,action,target,at,result,invitation_id) VALUES(?,?,?,?,?,?)",
              (who, action, target, int(time.time()) if at is None else at, result, invitation_id))


def emit_rejection(c, who, action, target, result, at):
    emit(c, who, action, target, result, at=at)
    # Count events with a known target apart, so blind guesses cannot push them out.
    c.execute("""
        DELETE FROM audit WHERE seq IN (
            SELECT seq FROM audit WHERE result!='success' AND actor=? AND action=? AND (target='')=?
            ORDER BY seq DESC LIMIT -1 OFFSET ?)
    """, (who, action, target == "", REJECTIONS_KEPT))


def cancel_jobs(c, owner, key=None):
    from .tasks import ENDED
    # Revocation and individual cancellation must agree on which jobs still have a worker.
    c.execute(f"""
        UPDATE jobs SET state=CASE WHEN state IN ('queued','paused') THEN {ENDED.format('cancelled')} ELSE 'cancelling' END,
                        error=NULL
        WHERE owner=? AND (? IS NULL OR id=?) AND state IN ('queued','running','paused','pausing')
    """, (owner, key, key))


class Unsettled(Exception):
    """A request that was thought to only read has something to write."""


class Workspace:
    def __init__(self, path, mode, owner=None, quota=DEFAULT_QUOTA, enabled=False):
        self.enabled = enabled
        # The worker of a Linux server asks the model of each member. The Mac's worker uses a local one for everybody.
        self.own_models, self.listening, self.worker, self.progress, self.served = False, True, None, {}, {}
        self.answers, self.answering = {}, {}
        # When YouTube last refused this server.
        self.turned_away = 0
        self.articles_first = False
        self.digests_first = False
        # What the administrator allows for research while nobody is connected. None leaves it off.
        self.research = None
        # A small model on the administrator's own machine that helps tracking. None leaves it to names.
        self.tracker = None
        require(mode in ("local","team", "cloud") and quota > 0)
        self.path, self.mode, self.quota = path, mode, quota
        self.turns, self.callers = Turns(), {}
        self.log_tried = 0
        self.lists, self.quick = Turns(LISTS_AT_ONCE, 1), Turns(QUICK_AT_ONCE, 1)
        if mode != "local":
            # Readers keep seeing the last finished state while somebody writes, and nobody waits for them.
            with closing(sqlite3.connect(path, timeout=10)) as c:
                c.execute("PRAGMA journal_mode=WAL")
        with self.transaction() as c:
            from . import articles, continuity, investment, digests, library, materials, member_models, reading, relays, reports, research_tasks, subscription_history, subscription_sources, tasks
            c.executescript(subscription_sources.SCHEMA + subscription_history.SCHEMA + """
            CREATE TABLE IF NOT EXISTS subscription_sources(
                id TEXT PRIMARY KEY, owner TEXT NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL,
                url TEXT NOT NULL, group_name TEXT NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                active INTEGER NOT NULL DEFAULT 1);
            CREATE UNIQUE INDEX IF NOT EXISTS active_subscription ON subscription_sources(owner,kind,url) WHERE active;
            CREATE TABLE IF NOT EXISTS identity(id TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS space(mode TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS account_deletions(member TEXT PRIMARY KEY,due INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS members(id TEXT PRIMARY KEY, role TEXT, token TEXT UNIQUE, expires INTEGER, active INTEGER);
            CREATE TABLE IF NOT EXISTS invites(
              secret TEXT PRIMARY KEY,role TEXT,expires INTEGER,
              id TEXT, recovery_member TEXT, closed INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS retired_tokens(token TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS audit(
              seq INTEGER PRIMARY KEY,actor TEXT,action TEXT,target TEXT,at INTEGER,
              result TEXT NOT NULL DEFAULT 'success',invitation_id TEXT);
            CREATE INDEX IF NOT EXISTS usage_by_actor ON audit(actor,at);
            CREATE INDEX IF NOT EXISTS activity_by_target ON audit(actor,target,at);
            CREATE TABLE IF NOT EXISTS jobs(
              id TEXT PRIMARY KEY,owner TEXT,request TEXT,payload TEXT,state TEXT,
              transcript TEXT,summary TEXT,highlights TEXT,source TEXT,error TEXT,created INTEGER,
              UNIQUE(owner,request));
            CREATE TABLE IF NOT EXISTS job_versions(job TEXT PRIMARY KEY,revision INTEGER NOT NULL);
            CREATE TRIGGER IF NOT EXISTS job_changed AFTER UPDATE OF state ON jobs
            WHEN NEW.state != OLD.state BEGIN
                INSERT INTO job_versions VALUES(NEW.id,2)
                ON CONFLICT(job) DO UPDATE SET revision=revision+1;
            END;
            CREATE TABLE IF NOT EXISTS job_titles(
              job TEXT PRIMARY KEY REFERENCES jobs(id), title TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS job_captions(
              job TEXT PRIMARY KEY REFERENCES jobs(id),format TEXT NOT NULL,digest TEXT NOT NULL,body BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS docs(
              id TEXT PRIMARY KEY,owner TEXT,title TEXT,body TEXT,rev INTEGER,team INTEGER);
            CREATE TABLE IF NOT EXISTS assets(doc TEXT,name TEXT,body BLOB,digest TEXT,PRIMARY KEY(doc,name));
            CREATE TABLE IF NOT EXISTS trash(doc TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS grants(doc TEXT,member TEXT,expires INTEGER,PRIMARY KEY(doc,member));
            CREATE TABLE IF NOT EXISTS writes(owner TEXT,request TEXT,hash TEXT,result TEXT,PRIMARY KEY(owner,request));
            """ + reading.SCHEMA + library.SCHEMA + reports.SCHEMA + continuity.SCHEMA + investment.SCHEMA + tasks.SCHEMA + relays.SCHEMA + member_models.SCHEMA + articles.SCHEMA + digests.SCHEMA + materials.SCHEMA + research_tasks.SCHEMA)
            from . import devices
            c.execute("BEGIN IMMEDIATE")
            if "frozen" not in {r[1] for r in c.execute("PRAGMA table_info(account_deletions)")}:
                c.execute("ALTER TABLE account_deletions ADD COLUMN frozen INTEGER NOT NULL DEFAULT 0")
            self.migrate_membership(c)
            if owner is not None:
                require(len(owner) >= 32 and not c.execute("SELECT 1 FROM space").fetchone(),409,"already_initialized")
                c.execute("INSERT INTO identity VALUES(?)",(uid(),))
                c.execute("INSERT INTO space VALUES(?)",(mode,))
                c.execute("INSERT INTO members VALUES('owner','owner',?,0,1)",(fingerprint(owner),))
            require(c.execute("SELECT 1 FROM space WHERE mode=?",(mode,)).fetchone(),409,"workspace_mismatch")
            if self.mode == "cloud":
                from . import public_marks, public_sources, publications, storage
                publications.initialize(c)
                public_sources.initialize(c)
                public_marks.initialize(c)
            devices.initialize(c)
            library.initialize(c)
            reading.initialize(c)
            subscription_history.initialize(c)
            investment.initialize(c)
            if self.mode == "cloud":
                storage.initialize(c)
            self.record_guest_expirations(c, int(time.time()))

    @staticmethod
    def migrate_membership(c):
        audit_columns = {row["name"] for row in c.execute("PRAGMA table_info(audit)")}
        if "result" not in audit_columns:
            c.execute("ALTER TABLE audit ADD COLUMN result TEXT NOT NULL DEFAULT 'success'")
        if "invitation_id" not in audit_columns:
            c.execute("ALTER TABLE audit ADD COLUMN invitation_id TEXT")
        c.execute("CREATE INDEX IF NOT EXISTS audit_rejections ON audit(actor,action,seq) WHERE result!='success'")
        # Keep the legacy five-column member layout. Seed existing generations once.
        c.execute("CREATE TABLE IF NOT EXISTS member_versions(id TEXT PRIMARY KEY, rev INTEGER NOT NULL)")
        c.execute("""
            INSERT INTO member_versions
            SELECT m.id,1+(m.active=0)+2*coalesce(history.n,0) FROM members m
            LEFT JOIN (SELECT actor,count(*) AS n FROM audit
                       WHERE action='recover_join' AND result='success' GROUP BY actor) history
            ON history.actor=m.id WHERE m.id NOT IN (SELECT id FROM member_versions)
        """)
        invite_columns = {row["name"] for row in c.execute("PRAGMA table_info(invites)")}
        if "id" not in invite_columns:
            c.execute("ALTER TABLE invites ADD COLUMN id TEXT")
            c.execute("UPDATE invites SET id='legacy-' || lower(hex(randomblob(16)))")
        if "recovery_member" not in invite_columns:
            c.execute("ALTER TABLE invites ADD COLUMN recovery_member TEXT")
        if "closed" not in invite_columns:
            c.execute("ALTER TABLE invites ADD COLUMN closed INTEGER NOT NULL DEFAULT 0")
        c.execute("CREATE UNIQUE INDEX IF NOT EXISTS invitation_id ON invites(id)")

    @staticmethod
    def record_guest_expirations(c, now):
        c.execute("""
            INSERT INTO audit(actor,action,target,at,result)
            SELECT id,'guest_expired',id,expires,'denied' FROM members
            WHERE """ + GUEST_ENDED + " ORDER BY expires,id", (now,))

    @contextmanager
    def transaction(self, token=None):
        """SQLite lets waiting writers in at random, so requests queue here first and members take turns."""
        caller = token and self.caller(token)
        with self.turns.turn(caller, TURN_WAIT, sqlite3.OperationalError("busy")):
            c = sqlite3.connect(self.path, timeout=10)
            c.row_factory = sqlite3.Row
            try:
                c.execute("BEGIN IMMEDIATE")
                yield c
                c.commit()
                self.shorten_log(c)
            finally:
                c.close()

    def shorten_log(self, c):
        """The caller holds the write turn. What has been committed is safe, whether or not this succeeds."""
        try:
            long = os.path.getsize(f"{self.path}-wal") > LOG_LIMIT
        except OSError:
            return
        if long and time.monotonic() >= self.log_tried + LOG_PAUSE:
            try:
                c.execute("PRAGMA busy_timeout=2000")
                c.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchall()
            except sqlite3.OperationalError:
                pass  # The next write after a pause tries again.
            self.log_tried = time.monotonic()

    @contextmanager
    def reading(self, token, op=""):
        """One consistent state of the database, without the write lock. Raises Unsettled when a write is due first."""
        places = self.quick if op in QUICK else self.lists
        with places.turn(self.caller(token), TURN_WAIT, sqlite3.OperationalError("busy")):
            c = sqlite3.connect(self.path, timeout=10)
            c.row_factory = sqlite3.Row
            try:
                c.execute("PRAGMA query_only=ON")
                c.execute("BEGIN")
                if self.overdue(c, int(time.time())):
                    raise Unsettled
                try:
                    yield c
                except sqlite3.OperationalError as problem:
                    if problem.sqlite_errorcode & 0xff == sqlite3.SQLITE_READONLY:
                        raise Unsettled from problem
                    raise
            finally:
                c.close()

    @staticmethod
    def overdue(c, now):
        """Whether a term has ended that `call` must record before it answers anybody."""
        from .devices import REMEMBERED
        return any(c.execute(query, terms).fetchone() for query, terms in (
            ("SELECT 1 FROM account_deletions WHERE frozen=0 AND due<=?", (now,)),
            ("SELECT 1 FROM devices WHERE expires<=?", (now - REMEMBERED,)),
            ("SELECT 1 FROM pair_requests WHERE expires<=?", (now,)),
            (f"SELECT 1 FROM members WHERE {GUEST_ENDED}", (now,))))

    def caller(self, token):
        """Whose turn a request uses. All unknown credentials share one, so that inventing many gains nothing.

        A valid invitation or pairing code has a turn of its own, or invented ones could keep new members out."""
        known = self.callers.get(token) if isinstance(token, str) else ""
        if known is not None:
            return known
        with closing(sqlite3.connect(self.path, timeout=10)) as c:
            row = c.execute("""SELECT id FROM members WHERE token=:key UNION ALL SELECT member FROM devices WHERE secret=:key
                               UNION ALL SELECT member FROM relays WHERE secret=:key
                               UNION ALL SELECT 'code:'||id FROM invites WHERE secret=:key AND NOT closed
                               UNION ALL SELECT 'code:'||id FROM pairing WHERE secret=:key
                               UNION ALL SELECT 'code:'||id FROM pair_requests WHERE code=:key OR secret=:key""", dict(key=fingerprint(token))).fetchone()
        return row[0] if row else ""

    @contextmanager
    def kept_open(self):
        """While a service runs, one idle connection keeps the files beside the database in place.

        Otherwise every request that is alone would create and remove them, which takes time and fails on a full disk."""
        with closing(sqlite3.connect(self.path, timeout=10)) as c:
            c.execute("SELECT 1 FROM space").fetchall()
            yield

    def remember_caller(self, token, member):
        """All credentials of one member share their turns."""
        if len(self.callers) > 10_000:
            self.callers.clear()
        self.callers[token] = member

    @staticmethod
    def member(c, who, now=None):
        if c.execute("SELECT 1 FROM account_deletions WHERE member=?", (who,)).fetchone():
            return None
        return Workspace.identity_member(c, who, now)

    @staticmethod
    def identity_member(c, who, now=None):
        return c.execute("SELECT * FROM members WHERE id=? AND active AND (expires=0 OR expires>?)",
                         (who, int(time.time()) if now is None else now)).fetchone()

    @staticmethod
    def withdrawal_invite(c, key):
        invite = c.execute("SELECT id,closed FROM invites WHERE id=?", (key,)).fetchone()
        if invite is None:
            # Older clients may still hold the original withdrawal handle.
            invite = c.execute("SELECT id,closed FROM invites WHERE secret=? AND id LIKE 'legacy-%'",
                               (key,)).fetchone()
        return invite

    def managed_target(self, c, op, key):
        if op not in ("withdraw", "revoke", "recover_member", "unpair", "guest_access", "pair_allow", "pair_deny",
                      "storage_limit"):
            return ""
        if not isinstance(key, str) or not 0 < len(key) <= 128 or re.search(r"[\ud800-\udfff]", key):
            return ""
        if op == "withdraw":
            row = self.withdrawal_invite(c, key)
        elif op in ("unpair", "pair_allow", "pair_deny"):
            row = c.execute("""
                SELECT id FROM devices WHERE id=? UNION ALL SELECT id FROM pairing WHERE id=?
                UNION ALL SELECT id FROM pair_requests WHERE id=?
            """, (key, key, key)).fetchone()
        else:
            row = c.execute("SELECT id FROM members WHERE id=?", (key,)).fetchone()
        return row["id"] if row else ""

    @staticmethod
    def freeze_due(c, now):
        # Called before authorization, while no request-specific writes exist.
        # A rejected operation must not undo a deadline already observed.
        changed = c.execute("UPDATE account_deletions SET frozen=1 WHERE frozen=0 AND due<=?", (now,))
        if changed.rowcount:
            c.commit()
            c.execute("BEGIN IMMEDIATE")

    def recognizes(self, token):
        """Whether a member or a paired device holds this credential. Reads only, without the write lock."""
        digest = fingerprint(token)
        c = sqlite3.connect(self.path, timeout=10)
        try:
            return bool(c.execute("""SELECT 1 FROM members WHERE token=? UNION ALL SELECT 1 FROM devices WHERE secret=?
                                     UNION ALL SELECT 1 FROM relays WHERE secret=?""", (digest,) * 3).fetchone())
        finally:
            c.close()

    def has_room(self):
        return shutil.disk_usage(os.path.dirname(os.path.abspath(self.path))).free >= DISK_RESERVE

    def call(self, op, token, data):
        from . import devices, publications, relays, review_answers, storage, subscription_flow
        require(op not in GROWING or self.has_room(), 507, "storage_full")
        if op in subscription_flow.OPERATIONS:
            return subscription_flow.call(self, op, token, data)
        if op in relays.WORK:
            return relays.work(self, op, token, data)
        if op in review_answers.OPERATIONS:
            return review_answers.call(self, op, token, data)
        if op == "model_test":
            from .member_models import test
            return test(self, token, data)
        began = monotonic()
        if op in READING:
            try:
                with self.reading(token, op) as c:
                    result = self.dispatch(c, op, token, data, int(time.time()), {})
                return self.compared(op, result, began) if op in ("related", "review_find") else result
            except Unsettled:
                pass  # The usual way settles it.
        event = {"actor": "", "target": "", "action": op if op in AUDITED_MEMBERSHIP or op in publications.OPERATIONS else None}
        failure = None
        with self.transaction(token) as c:
            now = int(time.time())
            self.freeze_due(c, now)
            self.record_guest_expirations(c, now)
            devices.expire(c, now)
            # Roll back a failed request while retaining any expiry events.
            c.execute("SAVEPOINT request")
            try:
                result = self.dispatch(c, op, token, data, now, event)
                storage.settle(c, event.get("stored"))
            except Exception as exc:
                c.execute("ROLLBACK TO request")
                if event["action"]:
                    outcome = "denied" if isinstance(exc, Problem) and exc.code in (401, 403) else "failed"
                    emit_rejection(c, event["actor"], event["action"], event["target"], outcome, now)
                failure = exc
            c.execute("RELEASE request")
        if failure is not None:
            raise failure
        return self.compared(op, result, began) if op in ("related", "review_find") else result

    @staticmethod
    def compared(op, result, began):
        """Comparing keeps the processor busy, so it happens outside the database and members take turns."""
        from .library import related
        from .lookback import find
        caller, focus, others = result
        with COMPARING.turn(caller, max(0, TURN_WAIT - (monotonic() - began)), Problem(500, "busy")):
            return (find if op == "review_find" else related)(focus, others)

    def dispatch(self, c, op, token, data, now, event):
        require(type(data) is dict)
        event["target"] = self.managed_target(c, op, data.get("id"))
        require(isinstance(token, str) and token, 403, "access_denied")
        from . import devices
        if self.mode == "local":
            require(op not in ("invite", "invitations", "recover_member", "join", "recover_join", "share", "sharing", "revoke",
                               "pair", "redeem", "devices", "unpair", "guest_access",
                               "pair_status", "pair_leave", "pair_allow", "pair_deny"), 403, "local_only")
        digest = fingerprint(token)
        if op == "redeem":
            pair = c.execute("""
                SELECT id,member FROM pairing WHERE secret=? UNION ALL SELECT id,member FROM pair_requests WHERE code=?
            """, (digest, digest)).fetchone()
            if pair:
                event.update(actor=pair["member"], target=pair["id"])
            return devices.redeem(c, digest, data, now, self.member, self.mode)
        if op in ("pair_status", "pair_leave"):
            return devices.own(c, op, digest, now, self.member, self.mode, event)
        if op == "join":
            return self.join(c, digest, data, now, event)
        if op == "recover_join":
            return self.recover_join(c, digest, data, now, event)
        row = c.execute("SELECT * FROM members WHERE token=?", (digest,)).fetchone()
        paired = row is None
        device_label = device = None
        if paired:
            row = c.execute("SELECT member,label,id FROM devices WHERE secret=? AND expires>?",
                            (digest, now)).fetchone()
            device_label, device = (row["label"], row["id"]) if row else (None, None)
        user = self.identity_member(c, row[0], now) if row else None
        if not user and not paired and row["role"] == "guest" and row["active"] and 0 < row["expires"] <= now:
            event["actor"] = row["id"]
        require(user or not devices.waiting(c, digest, now), 403, "pairing_pending")
        if not user and paired and devices.expired(c, digest, now, self.member):
            raise Problem(403, "access_denied", expired=True)
        require(user, 403, "access_denied")
        me, role = user["id"], user["role"]
        event["actor"] = me
        self.remember_caller(token, me)
        from . import account, articles, digests, member_models, relays, storage
        if op in GROWING:
            event["stored"] = storage.measure(c, me, op)
        eligible = self.mode == "cloud" and role == "member" and not paired
        info = account.status(c, me, now)
        state = info["deletionState"]
        if state != "active":
            require(eligible and (op == "capabilities" or
                    (state == "pending" and op == "account_delete_cancel")), 403, "account_" + state)
        from . import public_marks, public_sources, publications
        # A paired phone reads, follows and publishes for its member. It never holds the rights of an owner here.
        can_publish = state == "active" and self.mode == "cloud" and role in ("owner", "member")
        public_user = dict(user, role="member") if paired else user
        if op in publications.OPERATIONS:
            require(can_publish, 403, "access_denied")
            return publications.call(c, op, public_user, data, now)
        if op in public_sources.OPERATIONS:
            require(can_publish, 403, "access_denied")
            return public_sources.call(c, op, public_user, data, now)
        if op in public_marks.OPERATIONS:
            require(can_publish, 403, "access_denied")
            return public_marks.call(c, op, public_user, data, now)
        if op in account.OPERATIONS:
            require(eligible, 403, "access_denied")
            return account.call(self, c, op, user, data, now, state)
        if op == "rotate":
            event["target"] = me
        from . import continuity, library, reading, reports
        if op == "visit":
            return library.visit(c, user, device, data, now)
        if op in library.OPERATIONS:
            return reading.call(c, op, user, data, now)
        if op in reading.OPERATIONS:
            result = reading.call(c, op, user, data, now, device_label=device_label)
            if op == "reading_save" and self.mode == "cloud":
                public_marks.sync(c, user, data, now)
            return result
        if op in reports.OPERATIONS:
            result = reports.call(self, c, op, user, data, now)
            if op == "report_save" and self.mode == "cloud":
                public_marks.sync(c, user, dict(kind="doc", id=data["id"]), now)
            return result
        from . import materials, research_tasks
        if op in materials.OPERATIONS:
            require(self.mode in ("team", "cloud"), 403, "local_only")
            return materials.call(c, op, user, data, now)
        if op in research_tasks.OPERATIONS:
            return research_tasks.call(self, c, op, user, data, now)
        if op in continuity.OPERATIONS:
            require(self.mode in ("team", "cloud"), 403, "local_only")
            require(role != "guest", 403, "read_only")
            workspace_id = c.execute("SELECT id FROM identity").fetchone()[0]
            result = continuity.call(c, op, user, data, now, workspace_id, device_label=device_label)
            # Exact marks count like marks on whole paragraphs.
            if op == "personal_patch" and self.mode == "cloud":
                public_marks.sync(c, user, data["target"], now)
            return result
        from . import investment
        researches = state == "active" and self.mode in ("team", "cloud") and role in ("owner", "member")
        if paired and op in investment.OPERATIONS:
            require(researches, 403, "access_denied")
            return investment.call(c, op, user, data, now, self.mode, paired=True)
        if paired:
            require(op in ("capabilities", "read", "search", "versions", "pull", "put", "archive", "restore",
                           "preview", "submit", "jobs", "status", "cancel", "retry", "recollect", "pause", "resume", "job_batch"), 403, "primary_only")
        if op in ("pair", "devices", "unpair", "pair_allow", "pair_deny"):
            require(role != "guest", 403, "read_only")
            return devices.manage(c, op, me, data, now)
        if op in storage.OPERATIONS:
            require(self.mode == "cloud", 403, "cloud_only")
            require(role != "guest", 403, "read_only")
            return storage.call(c, op, user, data, now)
        if op in relays.OPERATIONS:
            require(role != "guest", 403, "read_only")
            return relays.call(self, c, op, me, data, now)
        if op in articles.OPERATIONS:
            require(role != "guest", 403, "read_only")
            return articles.call(self, c, op, me, data, now)
        if op in digests.OPERATIONS:
            require(role != "guest", 403, "read_only")
            return digests.call(self, c, op, me, data, now)
        if op in member_models.OPERATIONS:
            require(role != "guest", 403, "read_only")
            return member_models.call(self, c, op, me, data, now)
        if op == "rotate":
            require(role == "member", 403, "member_only")
            # The caller saves the replacement before rotating and can reconcile a lost reply.
            key = string(data, "next")
            require(key != token)
            replacement = new_credential(c, key)
            c.execute("INSERT OR IGNORE INTO retired_tokens VALUES(?)", (digest,))
            c.execute("UPDATE members SET token=? WHERE id=?", (replacement, me))
            self.clear_devices(c, me)
            emit(c, me, op, me)
            return {"rotated": True}
        from . import subscription_sources
        can_manage_sources = state == "active" and self.mode in ("team", "cloud") and role in ("owner", "member") and not paired
        if op in subscription_sources.OPERATIONS:
            require(can_manage_sources, 403, "access_denied")
            return subscription_sources.manage(c, op, me, data)
        if op in investment.OPERATIONS:
            require(can_manage_sources, 403, "access_denied")
            return investment.call(c, op, user, data, now, self.mode)
        if op == "capabilities":
            from . import assets, review_answers, tasks
            available = state == "active"
            return dict(version=1, publicationHistory=can_publish, publicSources=can_publish,
                        publicMarks=can_publish, publicationPictures=can_publish,
                        publicationLayout=can_publish, attachmentBytes=assets.MAX_BYTES,
                        publicManage=can_publish and role == "owner" and not paired, memberStorage=can_publish and not paired, accountSelfService=eligible, **info,
                        continuity=continuity.capabilities(available, self.mode, role),
                        library=library.capabilities(available, self.mode, role),
                        reports=reports.capabilities(available, self.mode, role), readingEarlier=available,
                        materials=dict(version=1, changes=available and self.mode in ("team", "cloud") and role != "guest"),
                        research=research_tasks.capabilities(self, available, role, c, me),
                        investment=investment.capabilities(can_manage_sources, self.mode, phone=paired and researches),
                        documentImport=available and not paired and role in ("owner", "member"),
                        reading=available, taskExecution=available, episodeTerms=tasks.episode_terms(self, c, me), reviewAnswers=available and review_answers.available(self, role, paired),
                        reviewChoice=review_answers.shown(self, c, me, role, paired) if available else "",
                        memberModels=available and self.own_models and role != "guest" and not paired,
                        digests=available and self.own_models and self.enabled and role != "guest" and not paired,
                        articleEdition=available and self.own_models and self.enabled and role != "guest", subscriptionSources=can_manage_sources,
                        subscriptionAutomation=can_manage_sources, subscriptionMeetings=can_manage_sources, jobBatch=available and role != "guest", jobPause=available and self.enabled and role != "guest", service=self.mode, member=me, role=role, paired=paired,
                        workspace=c.execute("SELECT id FROM identity").fetchone()[0],
                        episode=available and self.enabled and role != "guest", quota=self.quota,
                        remaining=self.remaining(c, me, now))
        if op in ("invite", "invitations", "revoke", "recover_member", "audit", "members", "withdraw", "guest_access"):
            require(role == "owner", 403, "owner_only")
            return self.manage_membership(c, op, me, data, now)
        if op in ("preview", "jobs", "submit", "status", "cancel", "retry", "recollect", "pause", "resume", "job_batch"):
            require(role != "guest", 403, "read_only")
            if op == "job_batch":
                from .tasks import batch
                return batch(self, c, me, data, now)
            require(self.enabled or op in ("jobs", "status", "cancel"), 503, "worker_disabled")
            return self.job(c, op, me, data, now, device_label=device_label)
        if op in ("search", "versions", "pull", "read", "put", "share", "sharing", "archive", "restore"):
            result = self.documents(c, op, user, data, now)
            if op == "put" and self.mode == "cloud":
                public_marks.sync(c, user, dict(kind="doc", id=data["id"]), now)
            return result
        raise Problem(404, "unknown_operation")

    def join(self, c, digest, data, now, event):
        invite = c.execute("SELECT * FROM invites WHERE secret=?", (digest,)).fetchone()
        if invite:
            event["target"] = invite["id"]
        require(invite and not invite["recovery_member"] and not invite["closed"] and invite["expires"] > now,
                403, "invalid_invitation")
        # A client that chose the credential itself can check it after a lost reply.
        member_id, key = uid(), string(data, "next") if "next" in data else secrets.token_urlsafe(32)
        expires = invite["expires"] if invite["role"] == "guest" else 0
        c.execute("INSERT INTO members VALUES(?,?,?,?,1)",
                  (member_id, invite["role"], new_credential(c, key), expires))
        c.execute("UPDATE invites SET closed=1 WHERE id=?", (invite["id"],))
        emit(c, member_id, "join", invite["id"])
        return {"id": member_id, "token": key}

    def recover_join(self, c, digest, data, now, event):
        require("invitation" in data and not (data.keys() - {"invitation", "next"}))
        code = string(data, "invitation")
        invite = c.execute("SELECT * FROM invites WHERE secret=?", (fingerprint(code),)).fetchone()
        if invite:
            event["target"] = invite["id"]
        member = c.execute("SELECT id,role,active,expires FROM members WHERE token=?", (digest,)).fetchone()
        if member:
            event["actor"] = member["id"]
        require(invite and member and member["role"] == "member" and not member["active"] and
                not member["expires"] and invite["recovery_member"] == member["id"] and not invite["closed"] and
                invite["expires"] > now, 403, "invalid_recovery")

        # A client that saved the replacement can check capabilities after a lost reply.
        key = string(data, "next") if "next" in data else secrets.token_urlsafe(32)
        replacement = new_credential(c, key)
        # Legacy revocations left outgoing shares dormant. Clear them before reactivation.
        self.clear_access(c, member["id"])
        c.execute("INSERT OR IGNORE INTO retired_tokens VALUES(?)", (digest,))
        c.execute("UPDATE members SET token=?,active=1 WHERE id=?", (replacement, member["id"]))
        c.execute("UPDATE invites SET closed=1 WHERE id=?", (invite["id"],))
        c.execute("UPDATE member_versions SET rev=rev+1 WHERE id=?", (member["id"],))
        emit(c, member["id"], "recover_join", invite["id"], at=now)
        return {"id": member["id"], "token": key}

    def manage_membership(self, c, op, me, data, now):
        if op == "audit":
            before = data.get("before")
            if "before" in data:
                require(type(before) is int and 0 < before < 1 << 63)
            upper = (before if before is not None else 1 << 63) - 1
            # Project legacy events without changing the original audit rows.
            rows = list(c.execute("""
                SELECT a.seq,a.actor,a.action,
                       CASE WHEN a.action='withdraw' AND NOT EXISTS (
                           SELECT 1 FROM invites WHERE id=a.target
                       ) THEN '' ELSE a.target END AS target,
                       COALESCE(guest.expires,a.at) AS at,
                       CASE WHEN a.action='failed' AND a.result='success' THEN 'failed' ELSE a.result END AS result,
                       a.invitation_id
                FROM audit AS a
                LEFT JOIN members AS guest ON a.action='guest_expired'
                    AND a.actor=guest.id AND a.target=guest.id AND guest.role='guest'
                    AND guest.expires>0 AND a.at>=guest.expires
                WHERE a.seq<=? AND (guest.id IS NULL OR NOT EXISTS (
                    SELECT 1 FROM audit AS earlier WHERE earlier.action='guest_expired'
                        AND earlier.actor=guest.id AND earlier.target=guest.id
                        AND earlier.at>=guest.expires AND earlier.seq<a.seq
                ))
                ORDER BY a.seq DESC LIMIT 201
            """, (upper,)))
            from . import investment
            closed = investment.sealed_rounds(c, now) if any(row["action"] == "investment_opinion" for row in rows) else ()
            rows = [dict(row, actor="" if row["action"] == "investment_opinion" and row["target"] in closed else row["actor"]) for row in rows]
            # Advance from the last visible event, after legacy projection.
            return {"events": [{key: row[key] for key in row.keys()
                                if key != "invitation_id" or row[key] is not None} for row in rows[:200]],
                    "next": rows[199]["seq"] if len(rows) > 200 else None}
        if op == "guest_access":
            target = string(data, "id")
            guest = c.execute("SELECT active,expires FROM members WHERE id=? AND role='guest'", (target,)).fetchone()
            require(guest, 404, "unknown_member")
            items, other_count = [], 0
            if guest["active"] and (not guest["expires"] or guest["expires"] > now):
                # The workspace owner may inspect their own shares. Other members' shares
                # count toward guest access without exposing private document metadata.
                rows = c.execute("""
                    SELECT CASE WHEN d.owner=? THEN d.id END AS id,
                           CASE WHEN d.owner=? THEN d.title END AS title,
                           MIN(g.expires,COALESCE(NULLIF(?,0),g.expires)) AS expires
                    FROM grants AS g
                    JOIN docs AS d ON d.id=g.doc
                    JOIN members AS author ON author.id=d.owner
                    WHERE g.member=? AND g.expires>? AND author.active AND author.id NOT IN (SELECT member FROM account_deletions)
                        AND (author.expires=0 OR author.expires>?)
                        AND NOT EXISTS (SELECT 1 FROM trash WHERE doc=d.id)
                    ORDER BY d.id
                """, (me, me, guest["expires"], target, now, now))
                for row in rows:
                    if row["id"] is None:
                        other_count += 1
                    else:
                        items.append(dict(row))
            return {"items": items, "other_count": other_count}
        if op == "members":
            from . import account, nicknames, storage
            cloud = self.mode == "cloud"
            names = nicknames.held(c) if cloud else {}
            items = []
            for row in c.execute("""
                SELECT id,role,expires,coalesce(rev,1) AS rev,
                       CASE WHEN expires!=0 AND expires<=? THEN 0 ELSE active END AS active,due,frozen
                FROM members LEFT JOIN member_versions USING(id)
                LEFT JOIN account_deletions ON member=members.id
            """, (now,)).fetchall():
                item = dict(row)
                if cloud:
                    item.update(names=names.get(row["id"], []), stored=storage.used(c, row["id"]), storageLimit=storage.limit(c, row["id"]),
                                storageOwn=storage.own(c, row["id"]))
                due = item.pop("due")
                frozen = item.pop("frozen")
                if due is not None:
                    item.update(account.deadline(due, now, frozen))
                items.append(item)
            return {"items": items, **({"storageLimit": storage.common(c)} if cloud else {})}
        if op == "invitations":
            rows = c.execute("""
                SELECT id,role,expires,recovery_member FROM invites WHERE NOT closed AND expires>? ORDER BY expires,id
            """, (now,))
            return {"items": [{key: value for key, value in dict(row).items() if value is not None}
                              for row in rows]}
        if op == "withdraw":
            key = string(data, "id")
            invite = self.withdrawal_invite(c, key)
            require(invite and not invite["closed"], 404, "not_found")
            c.execute("UPDATE invites SET closed=1 WHERE id=?", (invite["id"],))
            emit(c, me, op, invite["id"])
            return {"withdrawn": True}
        if op == "invite":
            role = data.get("role")
            ttl = data.get("seconds", 86400)
            require(role in ("member", "guest") and type(ttl) is int and 0 < ttl <= 604800)
            return self.issue_invitation(c, me, op, role, now + ttl)

        target = string(data, "id")
        member = c.execute("""
            SELECT members.*,coalesce(rev,1) AS rev FROM members LEFT JOIN member_versions USING(id)
            WHERE id=? AND id!=?
        """, (target, me)).fetchone()
        require(member, 404, "unknown_member")
        # Legacy clients can only act in the first active/inactive cycle.
        if "rev" in data or member["rev"] > 2:
            check_revision(member, data)
        if op == "recover_member":
            require(member["role"] == "member" and not member["active"] and not member["expires"],
                    409, "not_recoverable")
            c.execute("UPDATE invites SET closed=1 WHERE recovery_member=? AND NOT closed", (target,))
            return self.issue_invitation(c, me, op, "member", now + 300, recovery_member=target, at=now)

        require(member["active"], 404, "unknown_member")
        self.clear_access(c, target)
        c.execute("INSERT OR IGNORE INTO retired_tokens VALUES(?)", (member["token"],))
        c.execute("UPDATE members SET active=0 WHERE id=?", (target,))
        cancel_jobs(c, target)
        c.execute("""INSERT INTO member_versions VALUES(?,2)
                     ON CONFLICT(id) DO UPDATE SET rev=rev+1""", (target,))
        emit(c, me, op, target, at=now)
        return {"revoked": True}

    @staticmethod
    def issue_invitation(c, me, op, role, expires, recovery_member=None, *, at=None):
        invitation_id, key = uid(), secrets.token_urlsafe(32)
        c.execute("INSERT INTO invites(secret,role,expires,id,recovery_member) VALUES(?,?,?,?,?)",
                  (new_credential(c, key), role, expires, invitation_id, recovery_member))
        emit(c, me, op, recovery_member or invitation_id, invitation_id=invitation_id if recovery_member else None, at=at)
        return {"invitation": key, "id": invitation_id}

    @staticmethod
    def clear_devices(c, target):
        from . import devices, relays
        devices.clear(c, target)
        relays.clear(c, target)

    def clear_access(self, c, target):
        self.clear_devices(c, target)
        from . import member_models
        member_models.forget(self, c, target)
        c.execute("DELETE FROM handoff_refs WHERE member=?", (target,))
        from . import investment
        investment.leave(c, target)
        c.execute("""UPDATE feed_rules SET minutes=0,collect=0,due=0,revision=revision+1
                     WHERE source IN (SELECT id FROM subscription_sources WHERE owner=?)""", (target,))
        c.execute("""
            UPDATE docs SET team=0,rev=rev+1 WHERE owner=? AND
            (team OR id IN (SELECT doc FROM grants))
        """, (target,))
        # Invalidate stale share requests while retaining the other recipients.
        c.execute("""
            UPDATE docs SET rev=rev+1 WHERE owner!=?
            AND id IN (SELECT doc FROM grants WHERE member=?)
        """, (target, target))
        c.execute("DELETE FROM grants WHERE member=? OR doc IN (SELECT id FROM docs WHERE owner=?)",
                  (target, target))

    def job(self,c,op,me,data,now,device_label=None):
        from . import storage, tasks
        created = False
        if op=="jobs":
            return tasks.recent(self, c, me, now)
        if op=="preview":
            return tasks.preview(self, c, me, data, self.remaining(c,me,now))
        if op in ("submit", "resume", "retry", "recollect"):
            tasks.require_local_terms()
        if op=="submit":
            request=string(data,"request")
            payload=json.dumps(tasks.describe(data))
            previous=c.execute("SELECT id,payload FROM jobs WHERE owner=? AND request=?",(me,request)).fetchone()
            if previous:
                require(previous["payload"]==payload,409,"request_changed")
                key=previous["id"]
            else:
                key=uid()
                self.check_quota(c,me,now)
                c.execute("INSERT INTO jobs(id,owner,request,payload,state,created) VALUES(?,?,?,?,'queued',?)",
                          (key,me,request,payload,now))
                tasks.remember_podcast(self, c, me, key, json.loads(payload))
                tasks.agree(self, c, me, key, data.get("model"))
                emit(c,me,"submit",key)
                created = True
        else:
            key=string(data,"id")
        row=c.execute("SELECT * FROM jobs WHERE id=? AND owner=?",(key,me)).fetchone()
        require(row,404,"unknown_job")
        state=before=row["state"]
        if op in ("pause", "resume"):
            require(set(data) == {"id"})
        if op == "pause":
            # Let in-flight acquisition finish. Never restart a model call to simulate pause.
            if state == "running" and not row["transcript"]:
                state = "pausing"
            elif state == "queued":
                state = "paused"
            else:
                require(state in ("pausing", "paused"), 409, "not_pausable")
        if op in ("resume", "retry", "recollect") and state in ("paused", "failed", "cancelled", "done"):
            require(not storage.full(c, me), 413, "storage_limit")
        if op == "resume":
            require(state == "paused", 409, "not_paused")
            state = "queued"
        if op == "cancel":
            cancel_jobs(c, me, key)
            # A task whose captions were asked for again has its former manuscript back.
            row = c.execute("SELECT * FROM jobs WHERE id=?", (key,)).fetchone()
            state = row["state"]
        if op=="retry":
            require(state in ("failed","cancelled") or tasks.unfinished(self, c, me, row),409,"not_retryable")
            self.check_quota(c,me,now)
            if not row["transcript"]:
                tasks.remember_podcast(self, c, me, key, json.loads(row["payload"]))
            tasks.agree(self, c, me, key, data.get("model"))
            require(state != "done" or tasks.agreed(self, c, me, key), 409, "terms_changed")
            # A member asks for another try, and was told what it may send. Automatic recovery goes on with what is left.
            if row["transcript"]:
                c.execute("DELETE FROM job_budget WHERE job=?", (key,))
            state="queued"
        if op == "recollect":
            require(tasks.recollectable(self, row), 409, "not_recollectable")
            self.check_quota(c, me, now)
            tasks.agree(self, c, me, key, data.get("model"))
            tasks.recollect(self, c, key)
            row = c.execute("SELECT * FROM jobs WHERE id=?", (key,)).fetchone()
            state = before = "queued"
            # It costs the same as a retry, and counts as one.
            emit(c, me, "retry", key)
            created = True
        if state != before:
            if op != "cancel":
                c.execute("UPDATE jobs SET state=?,error=NULL WHERE id=?",(state,key))
            emit(c,me,op,key)
        result=dict(id=key,state=state,video=json.loads(row["payload"])["video"],stage="summarize" if row["transcript"] else "collect")
        from .reading import has_text
        result["execution"] = tasks.waiting(self, c, me, key, now, tasks.execution(self, state, result["stage"], row["error"],
            self.remaining(c, me, now), has_text(row["transcript"]) or has_text(row["summary"])))
        result.update(tasks.progress(self, key))
        result["canRecollect"] = tasks.recollectable(self, {**row, "state": state})
        result["canSummarize"] = state == "done" and tasks.unfinished(self, c, me, {**row, "state": state})
        result.update(tasks.asking(c, tasks.chosen(self, c, me), dict(id=key, state=state, error=row["error"],
            collected=bool(row["transcript"]), summarized=bool(row["summary"]))))
        result["revision"] = tasks.revision(c, key)
        if created or state != before:
            from . import continuity
            continuity.record_activity(c, me, "task", "job", key, result["revision"], 0, now, device_label)
        title = c.execute("SELECT title FROM job_titles WHERE job=?", (key,)).fetchone()
        if title:
            result["title"] = title[0]
        if state=="failed":
            result["error"]=row["error"]
        if row["transcript"] and state in ("failed","done"):
            result.update({k:row[k] for k in ("transcript","summary","source","highlights")})
            tasks.add_caption(c, result)
        return result

    def remaining(self,c,me,now):
        count=c.execute("SELECT count(*) FROM audit WHERE actor=? AND action IN ('submit','retry') AND at>?",(me,now-86400)).fetchone()[0]
        return max(0, self.quota - count)

    def check_quota(self,c,me,now):
        require(self.remaining(c,me,now)>0,429,"quota_exhausted")

    def rotate_owner(self, key):
        """Replace the owner credential. Only the holder of the state directory may do this, never a request."""
        with self.transaction() as c:
            replacement = new_credential(c, key)
            c.execute("INSERT OR IGNORE INTO retired_tokens SELECT token FROM members WHERE id='owner'")
            c.execute("UPDATE members SET token=? WHERE id='owner'", (replacement,))
            # Whoever held the old credential may have paired a device or kept an invitation.
            self.clear_devices(c, "owner")
            c.execute("UPDATE invites SET closed=1 WHERE NOT closed")
            emit(c, "owner", "rotate", "owner")

    def owner_uses(self, key):
        with self.transaction() as c:
            return bool(c.execute("SELECT 1 FROM members WHERE id='owner' AND token=?", (fingerprint(key),)).fetchone())

    def recover(self, only=None):
        # Only the exclusive service owner may recover interrupted jobs. `only` names those of one consumer.
        from . import articles, continuity, digests, tasks
        with self.transaction() as c:
            articles.recover(c, only)
            digests.recover(c, only)
            affected = [row for row in c.execute(
                "SELECT id, owner, state, transcript FROM jobs WHERE state IN ('running','pausing','cancelling')"
            ).fetchall() if only is None or row["id"] in only]
            now = int(time.time())
            for item in affected:
                state, error = {"pausing": ("paused", None), "cancelling": ("cancelled", None)}.get(
                    item["state"], ("failed", "interrupted"))
                if state == "failed" and self.own_models and (item["transcript"] or not tasks.listens(c, item["id"])):
                    # What was paid for is saved step by step. Only recognition starts over, so it waits for its member.
                    state, error = "queued", None
                if state == "cancelled":
                    c.execute(f"UPDATE jobs SET state={tasks.ENDED.format(state)} WHERE id=?", (item["id"],))
                else:
                    c.execute("UPDATE jobs SET state=?,error=? WHERE id=?", (state, error, item["id"]))
                continuity.record_activity(c, item["owner"], "task", "job", item["id"],
                                           tasks.revision(c, item["id"]), 0, now, None)

    def step(self, execute, lane=None, claimed=None):
        from . import articles, digests, tasks
        episodes = lambda: tasks.step(self, execute, lane, claimed)
        if not self.own_models or lane not in (None, "summarize"):
            return episodes()
        # Articles and episodes take turns, so that neither waits for a long list of the other.
        self.articles_first = not self.articles_first
        def writing():
            # Summaries and articles take turns as well.
            self.digests_first = not self.digests_first
            first, second = (digests.step, articles.step) if self.digests_first else (articles.step, digests.step)
            return first(self, execute, claimed) or second(self, execute, claimed)
        work = [writing, episodes]
        first, second = work if self.articles_first else work[::-1]
        return first() or second()

    def write(self, c, me, row, data, now):
        """Store one checked article. The caller keeps the receipt."""
        from . import assets, library, reading, reports, subscription_history
        key, rev = data["id"], row["rev"] if row else 0
        require(not c.execute("SELECT 1 FROM trash WHERE doc=?", (key,)).fetchone(), 409, "revision_conflict")
        base = data.get("base")
        require(type(base) is int and base == rev, 409, "revision_conflict")
        require(not row or not reports.closed(c, key, me, False, now), 404, "not_found")
        title, body = string(data, "title", 500), string(data, "body", 8_000_000)
        if "attachments" in data:
            assets.save(c, key, data["attachments"])
        reading.text_replaced(c, key, me, row["body"] if row else "", body, base + 1)
        subscription_history.remember_link(c, key, body)
        # New revisions are private. A previous grant never exposes new edits.
        c.execute("INSERT OR REPLACE INTO docs VALUES(?,?,?,?,?,0)", (key, me, title, body, base + 1))
        c.execute("DELETE FROM grants WHERE doc=?", (key,))
        library.label(c, key, data)
        emit(c, me, "put", fingerprint(key))
        return {"id": key, "rev": base + 1}

    def documents(self,c,op,user,data,now):
        from . import assets, reports
        me,role=user["id"],user["role"]
        def archived(key):
            return bool(c.execute("SELECT 1 FROM trash WHERE doc=?", (key,)).fetchone())
        def visible(row):
            return allowed(row) and not reports.closed(c, row["id"], me, role=="guest", now)
        def allowed(row):
            if row["owner"]==me:
                return True
            if archived(row["id"]) or not self.member(c,row["owner"],now):
                return False
            if role!="guest" and row["team"]:
                return True
            return bool(c.execute("SELECT 1 FROM grants WHERE doc=? AND member=? AND expires>?",
                                  (row["id"],me,now)).fetchone())

        def view(row):
            result={k:row[k] for k in ("id","title","rev","owner")}
            if op=="read":
                result["body"]=row["body"]
                result["attachments"]=assets.read(c,row["id"])
                result["shared"]=bool(row["team"] or c.execute(
                    "SELECT 1 FROM grants WHERE doc=? AND expires>?",(row["id"],now)).fetchone())
            # What a summary is about, so that a client does not take it for an article. The name of a source is the owner's alone.
            about=row["owner"]==me and c.execute("SELECT kind,category,source FROM digest_pages WHERE doc=?",(row["id"],)).fetchone()
            if about:
                result["digest"]=dict(about)
            result["archived"]=archived(row["id"])
            return result

        if op=="versions":
            ids = data.get("ids")
            require(type(ids) is list and 0 < len(ids) <= 500)
            require(all(type(item) is str and 0 < len(item) <= 128 for item in ids))
            marks = ",".join("?" for _ in ids)
            rows = c.execute(f"SELECT id,owner,rev,team FROM docs WHERE id IN ({marks})", ids)
            return {row["id"]: row["rev"] for row in rows if not archived(row["id"]) and visible(row)}
        if op in ("search","pull"):
            query=data.get("query","")
            require(isinstance(query,str) and len(query)<=500)
            after=data.get("after","")
            require(isinstance(after,str))
            # Full visible-ID reconciliation also drops expired or revoked shares.
            docs=[]
            from .reading import CANDIDATES
            fields, index, words = "id,owner,rev,team,title", "INDEXED BY docs_listed", query.casefold()
            if query:
                fields, index = fields+",body", ""
            for row in c.execute(f"SELECT {fields} FROM docs {index} WHERE id>:after AND id IN {CANDIDATES} ORDER BY id",
                                 dict(after=after,me=me,guest=role=="guest")):
                if ((not words or words in (row["title"]+"\n"+row["body"]).casefold())
                        and (op=="pull" or not archived(row["id"])) and visible(row)):
                    docs.append(view(row))
                    if len(docs)==101:
                        break
            return {"items":docs[:100],"next":docs[99]["id"] if len(docs)>100 else None}
        key=string(data,"id")
        row=c.execute("SELECT * FROM docs WHERE id=?",(key,)).fetchone()
        if op=="read":
            require(row and visible(row),404,"not_found")
            return view(row)
        require(role!="guest",403,"read_only")
        if op=="sharing":
            require(row and row["owner"]==me and not archived(key),404,"not_found")
            # A recipient who asked for deletion can come back within the term, so the share still counts.
            people=[dict(id=grant["member"],expires=min(grant["expires"],person["expires"] or grant["expires"]),
                         **({} if self.member(c,grant["member"],now) else {"suspended":True}))
                    for grant in c.execute("SELECT member,expires FROM grants WHERE doc=? AND expires>? ORDER BY member",(key,now)).fetchall()
                    if (person:=self.identity_member(c,grant["member"],now))]
            return dict(id=key,rev=row["rev"],scope="team" if row["team"] else "member" if people else "private",members=people)
        if op in ("archive","restore"):
            require(row and row["owner"]==me,404,"not_found")
            check_revision(row, data)
            require((op=="restore")==archived(key),409,"invalid_state")
            if op=="archive":
                c.execute("INSERT INTO trash VALUES(?)", (key,))
            else:
                c.execute("DELETE FROM trash WHERE doc=?", (key,))
            c.execute("UPDATE docs SET rev=rev+1,team=0 WHERE id=?", (key,))
            # A summary that nobody changed stays so through the trash and back.
            c.execute("UPDATE digest_pages SET rev=rev+1 WHERE doc=? AND rev=?", (key, row["rev"]))
            c.execute("DELETE FROM grants WHERE doc=?", (key,))
            emit(c,me,op,fingerprint(key))
            return dict(id=key, rev=row["rev"]+1, archived=op=="archive")
        if op=="put":
            req=string(data,"request")
            digest=fingerprint(json.dumps(data,sort_keys=True))
            prev=c.execute("SELECT * FROM writes WHERE owner=? AND request=?",(me,req)).fetchone()
            if prev:
                require(digest==prev["hash"],409,"request_changed")
                return json.loads(prev["result"])
            require(not row or row["owner"]==me,403,"not_owner")
            require(set(data)-{"attachments","category","source"}=={"id","base","title","body","request"})
            result=self.write(c,me,row,data,now)
            c.execute("INSERT INTO writes VALUES(?,?,?,?)",(me,req,digest,json.dumps(result)))
            return result
        require(row and row["owner"]==me,403,"not_owner")
        require(not archived(key),409,"revision_conflict")
        check_revision(row, data)
        scope=data.get("scope")
        require(scope in ("private","team","member"))
        require(scope!="team" or self.mode=="team")
        c.execute("UPDATE docs SET team=?,rev=rev+1 WHERE id=?",(scope=="team",key))
        c.execute("DELETE FROM grants WHERE doc=?",(key,))
        if scope=="member":
            targets = data.get("members", [data.get("member")])
            require(type(targets) is list and 0 < len(targets) <= 100)
            require(all(isinstance(x,str) and x!=me and self.member(c,x,now) for x in targets))
            ttl=data.get("seconds",3600)
            require(type(ttl) is int and 0<ttl<=604800)
            c.executemany("INSERT INTO grants VALUES(?,?,?)", [(key,x,now+ttl) for x in set(targets)])
        emit(c,me,"share_"+scope,fingerprint(key))
        return {"id":key,"scope":scope,"rev":row["rev"]+1}
