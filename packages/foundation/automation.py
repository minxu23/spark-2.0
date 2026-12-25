"""Private source rules. The service holds the exclusive filesystem lock while polling."""
import threading
import time

from . import public_sources, storage
from . import subscription_history as history
from .library import label_feed
from .subscription_flow import _fetch, fetch
from .youtube_gate import on_youtube
from .workspace import emit, require, uid


def describe(db, source):
    row = db.execute("SELECT * FROM feed_rules WHERE source=?", (source,)).fetchone()
    return dict(interval=row["minutes"] if row else 0,
                autoCollect=bool(row and row["collect"]), nextCheck=row["due"] if row else 0,
                automationRevision=row["revision"] if row else 0,
                lastRun=row["outcome"] if row else "", lastQueued=row["queued"] if row else 0)


def configure(space, db, owner, data, now):
    require(set(data) == {"ids","revisions","interval","autoCollect"})
    ids, versions = data["ids"], data["revisions"]
    minutes, collect = data["interval"], data["autoCollect"]
    require(type(minutes) is int and minutes in (0, 60, 360, 1440))
    require(type(collect) is bool and (not collect or minutes > 0))
    require(not collect or space.enabled, 503, "worker_disabled")
    if collect:
        from .tasks import require_local_terms
        require_local_terms()
    require(type(ids) is list and type(versions) is list and 0 < len(ids) == len(versions) <= 500)
    require(all(type(key) is str for key in ids) and len(set(ids)) == len(ids))
    for key, version in zip(ids, versions):
        row = db.execute("SELECT kind FROM subscription_sources WHERE owner=? AND id=? AND active",
                         (owner,key)).fetchone()
        require(row, 404, "source_not_found")
        require(not collect or row["kind"] == "podcast")
        require(type(version) is int and describe(db,key)["automationRevision"] == version,
                409, "revision_conflict")
        db.execute("""INSERT INTO feed_rules(source,minutes,collect,due,revision,enabled_at)
                      VALUES(?,?,?,?,?,?) ON CONFLICT(source) DO UPDATE SET minutes=excluded.minutes,
                      collect=excluded.collect, due=excluded.due, revision=excluded.revision,
                      enabled_at=CASE WHEN feed_rules.collect AND excluded.collect
                      THEN feed_rules.enabled_at ELSE excluded.enabled_at END, outcome='', queued=0""",
                   (key,minutes,collect,now if minutes else 0,version+1,now))
        emit(db,owner,"schedule",key,at=now)


def due(db, now, served=None, source=None, youtube=None):
    """The next rule to run. Members take turns, so that one with hundreds of slow sources cannot delay the rest."""
    served = served or {}
    db.create_function("served", 1, lambda owner: served.get(owner, 0))
    db.create_function("on_youtube", 1, on_youtube)
    return db.execute("""SELECT r.*,s.owner,s.url,s.revision AS source_version,
                         coalesce(f.generation,0) AS generation, coalesce(f.checked,0) AS checked,
                         EXISTS(SELECT 1 FROM meetings WHERE source=s.id) AS meeting
                         FROM feed_rules r JOIN subscription_sources s ON s.id=r.source
                         JOIN members m ON m.id=s.owner LEFT JOIN feed_checks f ON f.source=r.source
                         WHERE r.minutes>0 AND r.due<=? AND NOT EXISTS (SELECT 1 FROM account_deletions WHERE member=m.id) AND s.active AND m.active
                         AND m.role IN ('owner','member') AND (m.expires=0 OR m.expires>?)
                         AND (? IS NULL OR r.source=?) AND (? IS NULL OR on_youtube(s.url)=?)
                         ORDER BY served(s.owner),r.due,r.source LIMIT 1""", (now,now,source,source,youtube,youtube)).fetchone()


def enqueue(space, db, rule, now, before):
    owner, source = rule["owner"], rule["source"]
    from .tasks import automatic_model
    if not space.enabled:
        return "disabled", 0
    picked = []
    # What arrives by itself is only read. Listening takes this server hours, so a member asks for it.
    automatic = dict(allowAudio=False, podcasts=True)
    for item in history.inbox(db,owner,space)["items"]:
        if item["source"] != source or not history.is_episode(item, automatic) or item["state"] != "new":
            continue
        published = history.timestamp(item["published"])
        if item["id"] in before or not published or not rule["enabled_at"] < published <= now:
            continue
        picked.append(item)
    remaining = space.remaining(db,owner,now)
    for item in picked[:remaining]:
        job = space.job(db,"submit",owner,dict(history.request(item),request="auto-"+uid(),
                                               allowAudio=False,model=automatic_model(space,db,owner)),now)
        db.execute("INSERT OR REPLACE INTO job_titles(job,title) VALUES(?,?)",(job["id"],item["title"]))
        label_feed(db,"job",job["id"],source)
    return ("quota" if len(picked)>remaining else "queued" if picked else "checked",
            min(remaining,len(picked)))


def tick(space, clock=time.time, stop=None, served=None, youtube=None):
    """Fetch one due source without holding a write lock. Publish only if its grant still matches."""
    if not space.has_room():
        return False
    started = int(clock())
    with space.transaction() as db:
        rule = due(db,started,served,youtube=youtube)
        if rule and storage.full(db, rule["owner"]):
            # Ask again at the usual time. Without a new date this rule would come up forever.
            db.execute("UPDATE feed_rules SET due=?,outcome='storage_limit',queued=0 WHERE source=?",
                       (started+rule["minutes"]*60,rule["source"]))
            return True
    if not rule:
        return False
    rows = _fetch((fetch.meeting if rule["meeting"] else fetch.discover,rule["url"]))
    now = int(clock())
    with space.transaction() as db:
        if stop and stop.is_set():
            return False
        # Another member's rule may have come due meanwhile. It must not discard this result.
        current = due(db,now,source=rule["source"])
        if served is not None:
            served[rule["owner"]] = time.monotonic()
        if current != rule:
            return True
        key = rule["source"]
        before = set()
        if rule["collect"]:
            before = {r[0] for r in db.execute("SELECT id FROM feed_items WHERE source=?", (key,))}
        history.record_check(db, dict(id=key, checked=rule["checked"],
                                      enabled_at=rule["enabled_at"] if rule["collect"] else 0), rows, started)
        error = db.execute("SELECT error FROM feed_checks WHERE source=?", (key,)).fetchone()[0]
        outcome, count = ("failed" if error else "checked"), 0
        if not error and rule["collect"]:
            outcome,count = enqueue(space,db,rule,now,before)
        db.execute("UPDATE feed_rules SET due=?,outcome=?,queued=? WHERE source=?",
                   (now+rule["minutes"]*60,outcome,count,key))
        emit(db,rule["owner"],"scheduled_check",key,"failed" if error else "success",at=now)
    return True


def start(space, stop):
    """YouTube can ask for minutes of silence, so its sources wait in a thread of their own."""
    def poll(youtube):
        served = {}
        while not stop.is_set():
            try:
                # Private rules and the public directory take turns, so neither can starve the other.
                private = tick(space,stop=stop,served=served,youtube=youtube)
                if not (public_sources.tick(space,stop=stop,youtube=youtube) or private):
                    stop.wait(5)
            except Exception as exc:
                if stop.is_set():
                    return
                # Never include feed links, bearer credentials or downloaded text in diagnostics.
                print("订阅调度异常", type(exc).__name__, flush=True)
                stop.wait(60)
    # Nobody waits for this one at shutdown. It checks the stop flag before it writes anything.
    threading.Thread(target=poll,args=(True,),name="youtube-scheduler",daemon=True).start()
    thread = threading.Thread(target=poll,args=(False,),name="subscription-scheduler",daemon=True)
    thread.start()
    return thread
