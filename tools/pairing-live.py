"""Start a throwaway Team with a phone entry and synthetic articles, for client checks.

It writes link, wrong (a false fingerprint), owner and page to the given file, then serves until stopped.
Commands on standard input: `allow` and `deny` answer the waiting phone, `link` writes a fresh link,
`state` prints a digest of everything a phone could have changed, `docs` and `jobs` what is there.
`lose`, `cut` and `away` act on the next writes until `normal`: the reply is dropped, the request is dropped, or nobody
answers at all. `terms` offers episodes that cost money. `other` makes a link for another member. Two research projects are
there, one of them empty. No episode is ever processed. `research` turns on research that the service does by itself, with a
stand-in for the model that costs nothing and takes two seconds for a step, and `research-off` turns it off again.
"""
import base64
import hashlib
import io
import json
import struct
import sys
import tempfile
import threading
import time
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from packages.foundation import assets, research_tasks, tasks  # noqa: E402
from servers import service  # noqa: E402



def picture(width=600, height=300):
    """A blue and paper-coloured PNG, large enough to see."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    rows = b"".join(b"\0" + b"".join(bytes((21, 91, 215)) if x * height < y * width else bytes((230, 228, 222))
                                     for x in range(width)) for y in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def pages(count=6):
    """A PDF whose pages show their number."""
    kids = " ".join(f"{4 + 2 * i} 0 R" for i in range(count))
    parts = ["<</Type/Catalog/Pages 2 0 R>>", f"<</Type/Pages/Count {count}/Kids[{kids}]>>",
             "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"]
    for i in range(count):
        text = f"BT /F1 60 Tf 180 420 Td (Page {i + 1}) Tj ET"
        parts += [f"<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]/Resources<</Font<</F1 3 0 R>>>>/Contents {5 + 2 * i} 0 R>>",
                  f"<</Length {len(text)}>>stream\n{text}\nendstream"]
    out, places = "%PDF-1.4\n", []
    for number, part in enumerate(parts, 1):
        places.append(len(out))
        out += f"{number} 0 obj{part}endobj\n"
    table = "".join(f"{place:010d} 00000 n \n" for place in places)
    return (f"{out}xref\n0 {len(parts) + 1}\n0000000000 65535 f \n{table}"
            f"trailer<</Size {len(parts) + 1}/Root 1 0 R>>\nstartxref\n{len(out)}\n%%EOF").encode()


ARTICLE = """## 为什么要核对指纹

手机第一次连接时，只认二维码里写明的**那一张证书**。换了证书就要重新配对。

> 这是一段引用，用来检查引用的样式。

- 第一项：[公开链接](https://example.com)
- 第二项：`行内代码`

1. 先扫码
2. 再核对数字

| 平台 | 入口 | 状态 |
|---|---|---|
| iPhone | 扫码 | 可用 |
| Android | 扫码 | 可用 |

![[图.png]]

```python
def pair(code):
    return code.strip()
```

### 小节标题

最后一段含有中英文混排 mixed text，还有 ~~删除线~~ 和 *强调*。
"""


TYPESETTING = r"""## 公式

行内公式 $E=mc^2$ 与文字同一条基线，分式 $\frac{a}{b}$、求和 $\sum_{i=1}^{n} x_i$ 和下标 $x_1$ 也一样。花了 $5 和 $6 不是公式。

$$
\begin{align}
a &= b + c \\
d &= \int_0^1 f(x)\,dx
\end{align}
$$

$$\undefinedmacro{x}$$

## 脚注与强调

这句话有脚注[^1]，另一句也有[^注]。还有**加粗**、==标记==和 `行内代码`。

## 表格与引用

| 平台 | 说明 |
|---|---|
| 手机 | 单元格里的字也能划线 |
| 平板 | 能量是 $E=mc^2$ |

> 引用里的第一段，用来划线。
>
> 引用里的第二段。

- 列表第一项
- 列表第二项

## 图片和附件

![[图.png]]

![合成的 PDF](附件.pdf)

## 长文
"""


def long_text(count, every=20):
    """Numbered paragraphs of different lengths, with a heading now and then."""
    parts = []
    for i in range(1, count + 1):
        if i % every == 1:
            parts.append(f"### 第 {i // every + 1} 节")
        parts.append(f"【{i}】" + "这一段是合成的，长短不一，用来检查换版式以后是否还停在原处。" * (1 + i * 7 % 5))
    return "\n\n".join(parts)


def attached(name, data):
    return dict(name=name, data=base64.b64encode(data).decode(), sha256=hashlib.sha256(data).hexdigest())


def seed(session, count):
    data = picture()
    session("put", id="typesetting", title="合成排版：公式、脚注和长文",
            body=TYPESETTING + "\n" + long_text(240) + "\n\n[^1]: 第一条脚注的内容。\n[^注]: 第二条脚注。",
            base=0, request="typesetting", category="论文", source="合成周刊",
            attachments=[attached("图.png", data), attached("附件.pdf", pages())])
    session("put", id="huge", title="合成长文：四千段", body=long_text(4000, 100), base=0, request="huge", category="信息")
    guest = service.Session(session.workspace, session.workspace.call("join", session("invite", role="member")["invitation"], {})["token"])
    theirs = guest("put", id="theirs", title="别人的合成文章", body="别人写的第一段，只该在屏幕上出现。\n\n" + long_text(30),
                   base=0, request="theirs", category="信息")
    guest("share", id="theirs", rev=theirs["rev"], scope="member", seconds=604800, members=[session("capabilities")["member"]])
    session("put", id="article", title="合成文章：手机怎样认出自己的电脑", body=ARTICLE, base=0, request="article",
            category="剪藏", source="合成周刊",
            attachments=[attached("图.png", data)])
    for i in range(count):
        category = ("信息", "论文", "会议", "随手记", "")[i % 5]
        session("put", id=f"doc-{i:03d}", title=f"合成资料 {i:03d}", body=f"第 {i} 篇的正文。\n\n关键词 能源{i % 7}。",
                base=0, request=f"doc-{i}", category=category, source=f"合成来源 {i % 3}" if category else "")
    session("put", id="report", title="合成报告：本周复盘", body="这周的笔记里，有一个反复出现的问题。", base=0, request="report", category="报告")
    for key, field in (("article", "starred"), ("doc-000", "later"), ("doc-001", "read")):
        if key == "article" or count > 1:
            target = dict(kind="doc", id=key)
            session("personal_patch", target=target, sourceRev=session("reader", **target)["rev"], baseVersion=0,
                    request="state-" + key, set={field: True})
    page = session("reader", kind="doc", id="article")
    session("reading_save", kind="doc", id="article", rev=page["rev"], version=page["version"], section="body", paragraph=2,
            marks=[dict(section="body", paragraph=1, note="合成批注")])
    # The quote is one paragraph as the service counts them.
    session("review_save", target=dict(kind="session", id="review"), baseVersion=0, request="review",
            sources=[dict(kind="doc", id="article", rev=page["rev"], section="body", paragraph=2,
                          quote="> 这是一段引用，用来检查引用的样式。")],
            content=dict(title="合成讨论：为什么核对指纹", messages=[
                dict(id="q", role="user", text="为什么要核对指纹？", sourceIndices=[]),
                dict(id="a", role="assistant", text="因为手机只认二维码里写明的那一张证书。", sourceIndices=[0])]))
    with session.workspace.transaction() as c:
        transcript = "\n\n".join(f"**主持人**：这是整理稿的第 {i} 段，内容是合成的，用来检查长文阅读。" for i in range(1, 61))
        c.execute("INSERT INTO jobs(id,owner,request,payload,state,transcript,summary,highlights,source,created) "
                  "VALUES('episode','owner','episode',?,'done',?,?,'','youtube',?)",
                  (json.dumps(dict(video="dQw4w9WgXcQ", allowAudio=False)), transcript,
                   "## 三个要点\n\n1. 小结第一点\n2. 小结第二点\n3. 小结第三点", 1_790_000_000))
        c.execute("INSERT INTO job_titles VALUES('episode','合成节目：小结和整理稿')")
        for key, state, error in (("waits", "queued", None), ("runs", "running", None), ("rests", "paused", None), ("fails", "failed", "no_captions")):
            c.execute("INSERT INTO jobs(id,owner,request,payload,state,error,created) VALUES(?,'owner',?,?,?,?,?)",
                      (key, key, json.dumps(dict(video="dQw4w9WgXcQ", allowAudio=False)), state, error, 1_790_000_100))
            c.execute("INSERT INTO job_titles VALUES(?,?)", (key, "合成任务：" + key))
    return guest


def study(session, guest):
    """A project that both take part in, with something to review, and one that is empty."""
    made = session("investment_create", request="study", kind="competition", data=dict(name="合成项目：供应链重组", timezone="Asia/Shanghai"))
    me, other = session("capabilities")["member"], guest("capabilities")["member"]
    session("investment_members", id=made["id"], rev=made["rev"], request="study-members",
            members=[dict(member=me, name="甲", access="lead", duties=[]), dict(member=other, name="乙", access="edit", duties=[])])
    article = session("reader", kind="doc", id="article")

    def add(*changes, **more):
        session("investment_write", id=made["id"], request=f"study-{changes[0][1]}-{changes[0][2]}",
                changes=[dict(type=kind, id=key, base=base, data=data) for kind, key, base, data in changes], **more)

    thesis = dict(statement="主要客户会在一年内引入第三家供应商", status="pending", owner=me, nextReview="2026-01-05")
    add(("thesis", "supplier", 0, thesis), ("thesis", "share", 0, dict(statement="现有供应商的份额会降到五成以下", status="pending", owner=other, nextReview="2026-01-20")))
    add(("thesis", "supplier", 1, dict(thesis, status="partial", reason="两家客户已经开始认证。")))
    add(("evidence", "quote", 0, dict(material="weekly", position=dict(section="body", paragraph=1), nature="third")),
        ("link", "quote-link", 0, dict(evidence="quote", target=dict(type="thesis", id="supplier"), relation="supports")),
        ("evidence", "contrary", 0, dict(material="weekly", position=dict(section="body", paragraph=9), nature="third")),
        ("link", "contrary-link", 0, dict(evidence="contrary", target=dict(type="thesis", id="supplier"), relation="opposes")),
        material=dict(id="weekly", source=dict(kind="doc", id="article", rev=article["rev"])))
    add(("task", "cycle", 0, dict(question="新供应商的认证周期有多长？", owner=me, blocking=False, state="open", due="2026-01-03")),
        ("task", "stop", 0, dict(question="名单由谁确认？", owner=other, blocking=True, state="open")),
        ("event", "list", 0, dict(title="客户公布年度供应商名单", date="2027-06-14", status="expected")),
        ("metric", "part", 0, dict(name="第一大供应商份额", unit="%", scope="consolidated", span="single")))
    for number, value in ((2, "61.5"), (3, "58")):
        end = {2: "2026-06-30", 3: "2026-09-30"}[number]
        add(("observation", f"part-{number}", 0, dict(metric="part", period=dict(type="quarter", year=2026, n=number, end=end), kind="actual", value=value, confirmed=number == 2)))
    add(("decision", "diary", 0, dict(kind="diary", action="track", reason="等年度名单公布后再看一次。")))
    session("investment_create", request="study-empty", kind="security", data=dict(name="合成项目：空白", timezone="Asia/Shanghai"))


def fingerprint(session):
    """Digest of documents, reading state, personal state and tasks. Reading must leave it unchanged."""
    digest = hashlib.sha256()
    with session.workspace.transaction() as c:
        tables = [r[0] for r in c.execute("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")]
        # Pairing itself writes these.
        for table in sorted(set(tables) - {"pair_requests", "pairing", "devices", "retired_tokens", "audit"}):
            digest.update(table.encode())
            # Some tables have no rowid.
            for row in sorted(repr(tuple(row)) for row in c.execute(f"SELECT * FROM {table}")):
                digest.update(row.encode())
    return digest.hexdigest()


class Model:
    """Stands in for the process that asks a model. Nothing leaves this computer."""
    def run(self, task, cancelled, note=lambda line: None):
        for _ in range(4):
            time.sleep(.5)
            if cancelled():
                return dict(error="cancelled")
        return dict(text="合成回答：资料里提到了这个问题。[1]", sourceIndices=[0], usage=[1000, 200])


def research(session, stop):
    """As the administrator and the member would set it up."""
    space = session.workspace
    space.own_models, space.worker = True, Model()
    space.research = dict(daily=3_000_000, price=(5, 25), stated=True)
    session("model_save", provider="openrouter", model="synthetic/model", base="", automatic=False, key="sk-synthetic-key-0001")

    def work():
        while not stop.wait(.2):
            while research_tasks.tick(space, stop=stop):
                pass
    threading.Thread(target=work, daemon=True).start()


class Phones(service.Handler):
    """Answers like the service, except where a test asks for trouble."""
    trouble = ""

    def do_POST(self):
        operation = self.path.rpartition("/")[2]
        if self.trouble == "away" or self.trouble == "cut" and operation in ("put", "submit"):
            self.close_connection = True
            return self.connection.close()
        if self.trouble == "lose" and operation in ("put", "submit", "pause", "resume", "cancel", "retry"):
            answer, self.wfile = self.wfile, io.BytesIO()
            super().do_POST()
            self.wfile, self.close_connection = answer, True
            return self.connection.close()
        super().do_POST()


def main():
    output, port = Path(sys.argv[1]), int(sys.argv[2]) if len(sys.argv) > 2 else 0
    with tempfile.TemporaryDirectory(prefix="spark-pairing-live-") as root:
        with service.service(Path(root) / "state", "team", initialize=True) as session, \
                service.listener(session.workspace, 0) as local, \
                service.phone_listener(session.workspace, Path(root) / "state", port, local) as phones:
            guest = seed(session, 120)
            study(session, guest)
            # Tasks can be started and stopped, but nothing here takes them on.
            session.workspace.enabled = True
            studying = threading.Event()
            phones.RequestHandlerClass, usual = Phones, tasks.episode_terms
            threading.Thread(target=local.serve_forever, daemon=True).start()

            def link(certificate=None, member=session):
                ticket = member("pair", confirm=True)
                entry = local.phone_entry()
                content = dict(spark=1, service="team", at=entry["at"], cert=certificate or entry["cert"], code=ticket["pairing"])
                text = base64.urlsafe_b64encode(json.dumps(content).encode()).decode().rstrip("=")
                return "spark2://pair?d=" + text

            def write():
                wrong = link("0" * 64)
                output.write_text(json.dumps(dict(wrong=wrong, link=link(), other=link(member=guest), owner=session.token,
                                                  page=f"http://127.0.0.1:{local.server_address[1]}")))

            write()
            print("ready", phones.server_address[1], fingerprint(session), flush=True)
            for line in sys.stdin:
                command = line.strip()
                if command in ("allow", "deny"):
                    waiting = []
                    for member in (session, guest):
                        for request in member("devices")["requests"]:
                            waiting.append(request)
                            member("pair_" + command, id=request["id"])
                    print(command, [r["digits"] for r in waiting], flush=True)
                elif command == "link":
                    write()
                    print("link", flush=True)
                elif command == "devices":
                    print(json.dumps(session("devices"), ensure_ascii=False), flush=True)
                elif command == "revoke":
                    for device in session("devices")["items"]:
                        session("unpair", id=device["id"])
                    print("revoke", flush=True)
                elif command == "state":
                    print("state", fingerprint(session), flush=True)
                elif command in ("lose", "cut", "away", "normal"):
                    Phones.trouble = "" if command == "normal" else command
                    if command == "normal":
                        tasks.episode_terms = usual
                    print(command, flush=True)
                elif command == "terms":
                    tasks.episode_terms = lambda: dict(usual(), paidModel=True, modelCost=5)
                    print("terms", flush=True)
                elif command in ("docs", "jobs"):
                    with session.workspace.transaction() as c:
                        if command == "jobs":
                            found = [dict(r) for r in c.execute("SELECT id,owner,request,state,payload FROM jobs ORDER BY rowid")]
                        else:
                            found = [dict(r) for r in c.execute("SELECT id,owner,title,body,rev,team FROM docs WHERE id LIKE '%-%-%-%-%' ORDER BY rowid")]
                            for item in found:
                                item["files"] = [(a["name"], len(a["data"])) for a in assets.read(c, item["id"])]
                                label = c.execute("SELECT category,source FROM material_labels WHERE kind='doc' AND id=?", (item["id"],)).fetchone()
                                item["label"] = tuple(label) if label else None
                    print(json.dumps(found, ensure_ascii=False), flush=True)
                elif command == "research":
                    research(session, studying)
                    print("research", flush=True)
                elif command == "research-off":
                    session.workspace.research = None
                    print("research-off", flush=True)
                elif command == "stop":
                    break
            studying.set()
            # There is no process of a real model to end.
            session.workspace.own_models = False
            local.shutdown()


if __name__ == "__main__":
    main()
