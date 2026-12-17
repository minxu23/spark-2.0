"""One database per workspace. Transactions recheck the caller on every operation."""
import hashlib
import json
import secrets
import re
import sqlite3
import time
import uuid
from contextlib import contextmanager


DEFAULT_QUOTA = 100


class Problem(Exception):
    def __init__(self, code, reason):
        self.code, self.reason = code, reason
        super().__init__(reason)


def require(ok, code=400, reason="invalid_request"):
    if not ok:
        raise Problem(code, reason)


def fingerprint(s):
    return hashlib.sha256(s.encode()).hexdigest()


def uid():
    return uuid.uuid4().hex


def string(data, key, size=128):
    v = data.get(key)
    require(isinstance(v, str) and 0 < len(v) <= size and v.strip())
    return v


def check_revision(row, data):
    revision = data.get("rev")
    require(type(revision) is int and revision == row["rev"], 409, "revision_conflict")


def emit(c, who, action, target):
    c.execute("INSERT INTO audit(actor,action,target,at) VALUES(?,?,?,?)",
              (who, action, target, int(time.time())))


class Workspace:
    def __init__(self, path, mode, owner=None, quota=DEFAULT_QUOTA, enabled=False):
        self.enabled = enabled
        require(mode in ("local","team", "cloud") and quota > 0)
        self.path, self.mode, self.quota = path, mode, quota
        with self.transaction() as c:
            c.executescript("""
            CREATE TABLE IF NOT EXISTS identity(id TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS space(mode TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS members(id TEXT PRIMARY KEY, role TEXT, token TEXT UNIQUE, expires INTEGER, active INTEGER);
            CREATE TABLE IF NOT EXISTS invites(secret TEXT PRIMARY KEY,role TEXT,expires INTEGER);
            CREATE TABLE IF NOT EXISTS audit(seq INTEGER PRIMARY KEY,actor TEXT,action TEXT,target TEXT,at INTEGER);
            CREATE INDEX IF NOT EXISTS usage_by_actor ON audit(actor,at);
            CREATE INDEX IF NOT EXISTS activity_by_target ON audit(actor,target,at);
            CREATE TABLE IF NOT EXISTS jobs(
              id TEXT PRIMARY KEY,owner TEXT,request TEXT,payload TEXT,state TEXT,
              transcript TEXT,summary TEXT,highlights TEXT,source TEXT,error TEXT,created INTEGER,
              UNIQUE(owner,request));
            CREATE TABLE IF NOT EXISTS docs(
              id TEXT PRIMARY KEY,owner TEXT,title TEXT,body TEXT,rev INTEGER,team INTEGER);
            CREATE TABLE IF NOT EXISTS assets(doc TEXT,name TEXT,body BLOB,digest TEXT,PRIMARY KEY(doc,name));
            CREATE TABLE IF NOT EXISTS trash(doc TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS grants(doc TEXT,member TEXT,expires INTEGER,PRIMARY KEY(doc,member));
            CREATE TABLE IF NOT EXISTS writes(owner TEXT,request TEXT,hash TEXT,result TEXT,PRIMARY KEY(owner,request));
            """)
            from . import devices
            devices.initialize(c)
            c.execute("BEGIN IMMEDIATE")
            if owner is not None:
                require(len(owner) >= 32 and not c.execute("SELECT 1 FROM space").fetchone(),409,"already_initialized")
                c.execute("INSERT INTO identity VALUES(?)",(uid(),))
                c.execute("INSERT INTO space VALUES(?)",(mode,))
                c.execute("INSERT INTO members VALUES('owner','owner',?,0,1)",(fingerprint(owner),))
            require(c.execute("SELECT 1 FROM space WHERE mode=?",(mode,)).fetchone(),409,"workspace_mismatch")

    @contextmanager
    def transaction(self):
        c = sqlite3.connect(self.path, timeout=10)
        c.row_factory = sqlite3.Row
        try:
            c.execute("BEGIN IMMEDIATE")
            yield c
            c.commit()
        finally:
            c.close()

    @staticmethod
    def member(c, who):
        return c.execute("SELECT * FROM members WHERE id=? AND active AND (expires=0 OR expires>?)",
                         (who,int(time.time()))).fetchone()

    def call(self, op, token, data):
        require(type(data) is dict)
        require(isinstance(token,str) and token,403,"access_denied")
        with self.transaction() as c:
            now = int(time.time())
            from . import devices
            if self.mode=="local":
                require(op not in ("invite","join","share","revoke","pair","redeem","devices","unpair"),403,"local_only")
            if op == "redeem":
                return devices.redeem(c, token, data, now, self.member)
            if op == "join":
                invite = c.execute("SELECT * FROM invites WHERE secret=? AND expires>?",(fingerprint(token),now)).fetchone()
                require(invite,403,"invalid_invitation")
                new, key = uid(), secrets.token_urlsafe(32)
                expires = invite["expires"] if invite["role"]=="guest" else 0
                c.execute("INSERT INTO members VALUES(?,?,?,?,1)",(new,invite["role"],fingerprint(key),expires))
                c.execute("DELETE FROM invites WHERE secret=?",(fingerprint(token),))
                emit(c,new,"join",new)
                return {"id":new,"token":key}
            row = c.execute("SELECT id FROM members WHERE token=?",(fingerprint(token),)).fetchone()
            paired = row is None
            if paired:
                row = c.execute("SELECT member FROM devices WHERE secret=? AND expires>?",
                                (fingerprint(token), now)).fetchone()
            user = self.member(c,row[0]) if row else None
            require(user,403,"access_denied")
            me, role = user["id"], user["role"]
            if paired:
                require(op in ("capabilities","read","search","versions","pull","put","archive","restore","preview","submit","jobs","status","cancel","retry"),
                        403, "primary_only")
            if op in ("pair","devices","unpair"):
                require(role!="guest",403,"read_only")
                return devices.manage(c, op, me, data, now)
            if op == "rotate":
                require(role=="member",403,"member_only")
                # The caller keeps the new random credential before committing the rotation.
                # A lost reply can be reconciled using capabilities with that credential.
                key = string(data, "next")
                require(re.fullmatch(r"[a-zA-Z0-9_-]{43,128}",key) and key!=token)
                digest = fingerprint(key)
                for table, column in (("members","token"),("devices","secret"),("invites","secret"),("pairing","secret")):
                    require(not c.execute(f"SELECT 1 FROM {table} WHERE {column}=?", (digest,)).fetchone(),409,"invalid_credential")
                c.execute("UPDATE members SET token=? WHERE id=?", (digest, me))
                c.execute("DELETE FROM devices WHERE member=?", (me,))
                c.execute("DELETE FROM pairing WHERE member=?", (me,))
                emit(c,me,op,me)
                return {"rotated":True}
            if op=="capabilities":
                return dict(version=1,service=self.mode,member=me,role=role,paired=paired,workspace=c.execute("SELECT id FROM identity").fetchone()[0],
                            episode=self.enabled and role!="guest",quota=self.quota,remaining=self.remaining(c,me,now))
            if op in ("invite","revoke","audit","members","withdraw"):
                require(role=="owner",403,"owner_only")
                if op=="members":
                    return {"items":[dict(x) for x in c.execute("SELECT id,role,expires,active FROM members")]}
                if op=="withdraw":
                    key = string(data,"id")
                    require(c.execute("DELETE FROM invites WHERE secret=?",(key,)).rowcount,404,"not_found")
                    emit(c,me,op,key)
                    return {"withdrawn":True}
                if op=="audit":
                    return {"events":[dict(x) for x in c.execute("SELECT * FROM audit ORDER BY seq DESC LIMIT 200")]}
                if op=="invite":
                    target = data.get("role")
                    ttl = data.get("seconds",86400)
                    require(target in ("member","guest") and type(ttl) is int and 0<ttl<=604800)
                    key = secrets.token_urlsafe(32)
                    c.execute("INSERT INTO invites VALUES(?,?,?)",(fingerprint(key),target,now+ttl))
                    emit(c,me,op,target)
                    return {"invitation":key,"id":fingerprint(key)}
                target=string(data,"id")
                require(target!=me and self.member(c,target),404,"unknown_member")
                c.execute("DELETE FROM devices WHERE member=?", (target,))
                c.execute("DELETE FROM pairing WHERE member=?", (target,))
                c.execute("DELETE FROM grants WHERE member=?", (target,))
                c.execute("UPDATE members SET active=0 WHERE id=?",(target,))
                c.execute("UPDATE jobs SET state=CASE WHEN state='queued' THEN 'cancelled' ELSE 'cancelling' END WHERE owner=? AND state IN ('queued','running','cancelling')",(target,))
                emit(c,me,op,target)
                return {"revoked":True}
            if op in ("preview","jobs","submit","status","cancel","retry"):
                require(role!="guest",403,"read_only")
                require(self.enabled or op in ("jobs","status","cancel"),503,"worker_disabled")
                return self.job(c,op,me,data,now)
            if op in ("search","versions","pull","read","put","share","archive","restore"):
                return self.documents(c,op,user,data,now)
            raise Problem(404,"unknown_operation")

    def job(self,c,op,me,data,now):
        from . import tasks
        if op=="jobs":
            return tasks.recent(c, me)
        if op=="preview":
            return tasks.preview(self.mode, data, self.remaining(c,me,now))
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
                emit(c,me,"submit",key)
        else:
            key=string(data,"id")
        row=c.execute("SELECT * FROM jobs WHERE id=? AND owner=?",(key,me)).fetchone()
        require(row,404,"unknown_job")
        state=row["state"]
        if op=="cancel" and state in ("queued","running"):
            state="cancelling" if state=="running" else "cancelled"
        if op=="retry":
            require(state in ("failed","cancelled"),409,"not_retryable")
            self.check_quota(c,me,now)
            state="queued"
        if state!=row["state"]:
            c.execute("UPDATE jobs SET state=?,error=NULL WHERE id=?",(state,key))
            emit(c,me,op,key)
        result=dict(id=key,state=state,video=json.loads(row["payload"])["video"],stage="summarize" if row["transcript"] else "collect")
        if state=="failed":
            result["error"]=row["error"]
        if row["transcript"] and state in ("failed","done"):
            result.update({k:row[k] for k in ("transcript","summary","source","highlights")})
        return result

    def remaining(self,c,me,now):
        count=c.execute("SELECT count(*) FROM audit WHERE actor=? AND action IN ('submit','retry') AND at>?",(me,now-86400)).fetchone()[0]
        return max(0, self.quota - count)

    def check_quota(self,c,me,now):
        require(self.remaining(c,me,now)>0,429,"quota_exhausted")

    def recover(self):
        # Only the exclusive service owner may recover interrupted jobs.
        with self.transaction() as c:
            c.execute("UPDATE jobs SET state='failed',error='interrupted' WHERE state='running'")
            c.execute("UPDATE jobs SET state='cancelled' WHERE state='cancelling'")

    def step(self, execute):
        # Release the database before running any external command.
        with self.transaction() as c:
            row=c.execute("SELECT * FROM jobs WHERE state='queued' ORDER BY created,id LIMIT 1").fetchone()
            if not row:
                return False
            key, me = row["id"],row["owner"]
            if not self.member(c,me):
                c.execute("UPDATE jobs SET state='cancelled' WHERE id=?",(key,))
                return True
            c.execute("UPDATE jobs SET state='running' WHERE id=?",(key,))
            stage="summarize" if row["transcript"] else "collect"
            emit(c,me,stage,key)
        payload=json.loads(row["payload"])
        try:
            def cancelled():
                with self.transaction() as db:
                    current = db.execute("SELECT state FROM jobs WHERE id=?", (key,)).fetchone()
                    return not current or current[0] != "running" or not self.member(db, me)

            task = dict(version=1, stage=stage, transcript=row["transcript"], **payload)
            result = execute.run(task, cancelled) if hasattr(execute, "run") else execute(task)
            require(type(result) is dict)
            error=result.get("error")
            if "error" in result:
                require(error in ("no_captions","model_unavailable","unavailable","stage_failed"))
            elif stage=="collect":
                require(result.get("source")=="youtube" or (payload["allowAudio"] and result.get("source")=="local_asr"))
                string(result,"transcript",8_000_000)
                string(result,"highlights",20000)
            else:
                string(result,"summary",10000)
        except Exception:
            error="stage_failed"
        with self.transaction() as c:
            state=c.execute("SELECT state FROM jobs WHERE id=?",(key,)).fetchone()[0]
            if state!="running" or not self.member(c,me):
                c.execute("UPDATE jobs SET state='cancelled' WHERE id=?",(key,))
                emit(c,me,"cancelled",key)
            elif error:
                c.execute("UPDATE jobs SET state='failed',error=? WHERE id=?",(error,key))
                emit(c,me,"failed",key)
            elif stage=="collect":
                c.execute("UPDATE jobs SET state='queued',transcript=?,source=?,highlights=? WHERE id=?",
                          (result["transcript"],result["source"],result["highlights"],key))
            else:
                c.execute("UPDATE jobs SET state='done',summary=? WHERE id=?",(result["summary"],key))
                emit(c,me,"done",key)
        return True

    def documents(self,c,op,user,data,now):
        from . import assets
        me,role=user["id"],user["role"]
        def archived(key):
            return bool(c.execute("SELECT 1 FROM trash WHERE doc=?", (key,)).fetchone())
        def visible(row):
            if row["owner"]==me:
                return True
            if archived(row["id"]) or not self.member(c,row["owner"]):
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
            fields = "id,owner,rev,team,title,body" if query else "id,owner,rev,team,title"
            for row in c.execute(f"SELECT {fields} FROM docs WHERE id>? ORDER BY id",(after,)):
                if (op=="pull" or not archived(row["id"])) and visible(row) and (not query or query.casefold() in (row["title"]+"\n"+row["body"]).casefold()):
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
        if op in ("archive","restore"):
            require(row and row["owner"]==me,404,"not_found")
            check_revision(row, data)
            require((op=="restore")==archived(key),409,"invalid_state")
            if op=="archive":
                c.execute("INSERT INTO trash VALUES(?)", (key,))
            else:
                c.execute("DELETE FROM trash WHERE doc=?", (key,))
            c.execute("UPDATE docs SET rev=rev+1,team=0 WHERE id=?", (key,))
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
            require(not archived(key),409,"revision_conflict")
            base=data.get("base")
            require(type(base) is int and base==(row["rev"] if row else 0),409,"revision_conflict")
            title,body=string(data,"title",500),string(data,"body",8_000_000)
            require(set(data)-{"attachments"}=={"id","base","title","body","request"})
            if "attachments" in data:
                assets.save(c, key, data["attachments"])
            # New revisions are private. A previous grant never exposes new edits.
            c.execute("INSERT OR REPLACE INTO docs VALUES(?,?,?,?,?,0)",(key,me,title,body,base+1))
            c.execute("DELETE FROM grants WHERE doc=?",(key,))
            result={"id":key,"rev":base+1}
            c.execute("INSERT INTO writes VALUES(?,?,?,?)",(me,req,digest,json.dumps(result)))
            emit(c,me,op,fingerprint(key))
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
            require(all(isinstance(x,str) and x!=me and self.member(c,x) for x in targets))
            ttl=data.get("seconds",3600)
            require(type(ttl) is int and 0<ttl<=604800)
            c.executemany("INSERT INTO grants VALUES(?,?,?)", [(key,x,now+ttl) for x in set(targets)])
        emit(c,me,"share_"+scope,fingerprint(key))
        return {"id":key,"scope":scope,"rev":row["rev"]+1}
