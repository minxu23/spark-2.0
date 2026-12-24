"""v1 loopback transport and an account-scoped outbox for explicitly selected documents."""
import http.client
import json
import sqlite3

from .assets import validated_rows
from .workspace import Problem, require, uid, string


class Connection:
    def __init__(self, port, token, *, host="127.0.0.1", tls=None):
        import ssl
        require(host == "127.0.0.1" or tls, 400, "tls_required")
        if tls:
            require(tls.check_hostname and tls.verify_mode == ssl.CERT_REQUIRED,400,"untrusted_transport")
        self.host, self.tls = host, tls
        self.port, self.token = port, token

    def __call__(self, op, **data):
        if self.tls:
            conn = http.client.HTTPSConnection(self.host, self.port, timeout=15, context=self.tls)
        else:
            conn = http.client.HTTPConnection(self.host, self.port, timeout=15)
        try:
            conn.request("POST", "/v1/" + op, json.dumps(data, ensure_ascii=False).encode(),
                         {"User-Agent": "Spark/1.0", "Content-Type": "application/json",
                          "Authorization": "Bearer " + self.token})
            response = conn.getresponse()
            result = json.loads(response.read())
            if response.status != 200:
                raise Problem(response.status, result["error"])
            return result
        finally:
            conn.close()


def pages(call, op, **data):
    after = ""
    while True:
        batch = call(op, after=after, **data)
        yield from batch["items"]
        after = batch["next"]
        if not after:
            return


def identity(call):
    info = call("capabilities")
    require(type(info.get("version")) is int and info["version"] == 1, 409, "unsupported_version")
    return info["workspace"], info["member"]


def search(connections, query):
    # Merge routes only for the same workspace and document identity.
    hits = {}
    for name, call in connections.items():
        workspace, _ = identity(call)
        for item in pages(call, "search", query=query):
            hit = hits.setdefault((workspace, item["id"]), dict(item, routes=[]))
            hit["routes"].append(name)
    return list(hits.values())


class Replica:
    """A single writer per replica. Shared content is read live and never replicated."""
    def __init__(self, path, call):
        self.call = call
        self.account = identity(call)
        self.rejected = {}
        self.db = sqlite3.connect(path)
        with self.db:
            self.db.execute("CREATE TABLE IF NOT EXISTS extras(id TEXT PRIMARY KEY, archived INTEGER, assets TEXT)")
            self.db.execute("CREATE TABLE IF NOT EXISTS account(space TEXT, member TEXT)")
            self.db.execute("CREATE TABLE IF NOT EXISTS files(id TEXT PRIMARY KEY,rev INTEGER,title TEXT,body TEXT,request TEXT)")
            current = self.db.execute("SELECT * FROM account").fetchone()
            if current is None:
                self.db.execute("INSERT INTO account VALUES(?,?)", self.account)
        if current and current != self.account:
            self.db.close()
            raise Problem(403, "wrong_account")

    def check(self):
        require(identity(self.call) == self.account, 403, "wrong_account")

    def attachments(self, key):
        self.check()
        row = self.db.execute("SELECT assets FROM extras WHERE id=?", (key,)).fetchone()
        return json.loads(row[0]) if row else []

    def edit(self, key, title, body, attachments=None):
        self.check()
        require(not self.db.execute("SELECT 1 FROM extras WHERE id=? AND archived",(key,)).fetchone(),409,"archived")
        payload = dict(id=key, title=title, body=body, base=0, request=uid())
        if attachments is not None:
            payload["attachments"] = attachments
        for field, limit in (("id",128), ("title",500), ("body",8_000_000)):
            string(payload, field, limit)
        require(len(json.dumps(payload, ensure_ascii=False).encode()) + 32 <= 16_777_216, 413, "bad_size")
        with self.db:
            if attachments is not None:
                self.db.execute("INSERT OR REPLACE INTO extras VALUES(?,0,?)",(key,json.dumps(attachments)))
            self.db.execute("""INSERT INTO files VALUES(?,0,?,?,?)
                ON CONFLICT(id) DO UPDATE SET title=excluded.title,body=excluded.body,request=excluded.request""",
                            (key, title, body, payload["request"]))

    def draft(self, key):
        self.check()
        if self.db.execute("SELECT 1 FROM extras WHERE id=? AND archived", (key,)).fetchone():
            return None
        return self.db.execute("SELECT title,body,rev FROM files WHERE id=?", (key,)).fetchone()

    def sync(self):
        self.check()
        self.rejected.clear()
        conflicts = []
        for key, base, title, body, request in self.db.execute("SELECT * FROM files WHERE request IS NOT NULL").fetchall():
            try:
                result = self.call("put", id=key, base=base, title=title, body=body, request=request, attachments=self.attachments(key))
            except Problem as exc:
                # One article that is refused, such as a report whose source was withdrawn, must not stop the others.
                if exc.code in (400, 404, 413):
                    self.rejected[key] = exc.reason
                    continue
                if exc.reason != "revision_conflict":
                    raise
                conflicts.append(key)
                continue
            with self.db:
                self.db.execute("UPDATE files SET rev=?,request=NULL WHERE request=?", (result["rev"], request))
        for item in pages(self.call, "pull"):
            if item["owner"] != self.account[1]:
                continue
            key = item["id"]
            current = self.db.execute("SELECT rev,request FROM files WHERE id=?", (key,)).fetchone()
            if current and (current[1] or current[0] >= item["rev"]):
                continue
            self.resolve(key, item["rev"], keep_local=False)
        return conflicts

    def resolve(self, key, revision, *, keep_local):
        self.check()
        remote = self.call("read", id=key)
        require(remote["owner"] == self.account[1], 403, "wrong_account")
        require(remote.get("id") == key, 409, "wrong_document")
        require(type(remote.get("rev")) is int and remote["rev"] == revision, 409, "revision_conflict")
        with self.db:
            if keep_local:
                require(self.db.execute("UPDATE files SET rev=?,request=? WHERE id=? AND request IS NOT NULL",
                                        (revision, uid(), key)).rowcount, 409, "no_draft")
            else:
                validated_rows(key, remote["attachments"])
                self.db.execute("INSERT OR REPLACE INTO extras VALUES(?,?,?)",
                                (key, remote["archived"], json.dumps(remote["attachments"])))
                self.db.execute("INSERT OR REPLACE INTO files VALUES(?,?,?,?,NULL)",
                                (key, revision, remote["title"], remote["body"]))
