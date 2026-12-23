"""Start a throwaway Team with a phone entry and synthetic articles, for client checks.

It writes link, wrong (a false fingerprint), owner and page to the given file, then serves until stopped.
Commands on standard input: `allow` and `deny` answer the waiting phone, `link` writes a fresh link,
`state` prints a digest of everything a phone could have changed.
"""
import base64
import hashlib
import json
import struct
import sys
import tempfile
import threading
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from servers import service  # noqa: E402



def picture(width=600, height=300):
    """A blue and paper-coloured PNG, large enough to see."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    rows = b"".join(b"\0" + b"".join(bytes((21, 91, 215)) if x * height < y * width else bytes((230, 228, 222))
                                     for x in range(width)) for y in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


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


def seed(session, count):
    data = picture()
    session("put", id="article", title="合成文章：手机怎样认出自己的电脑", body=ARTICLE, base=0, request="article",
            category="剪藏", source="合成周刊",
            attachments=[dict(name="图.png", data=base64.b64encode(data).decode(), sha256=hashlib.sha256(data).hexdigest())])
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


def fingerprint(session):
    """Digest of documents, reading state, personal state and tasks. Reading must leave it unchanged."""
    digest = hashlib.sha256()
    with session.workspace.transaction() as c:
        tables = [r[0] for r in c.execute("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")]
        # Pairing itself writes these.
        for table in sorted(set(tables) - {"pair_requests", "pairing", "devices", "retired_tokens", "audit"}):
            digest.update(table.encode())
            for row in c.execute(f"SELECT * FROM {table} ORDER BY rowid"):
                digest.update(repr(tuple(row)).encode())
    return digest.hexdigest()


def main():
    output, port = Path(sys.argv[1]), int(sys.argv[2]) if len(sys.argv) > 2 else 0
    with tempfile.TemporaryDirectory(prefix="spark-pairing-live-") as root:
        with service.service(Path(root) / "state", "team", initialize=True) as session, \
                service.listener(session.workspace, 0) as local, \
                service.phone_listener(session.workspace, Path(root) / "state", port, local) as phones:
            seed(session, 120)
            threading.Thread(target=local.serve_forever, daemon=True).start()

            def link(certificate=None):
                ticket = session("pair", confirm=True)
                entry = local.phone_entry()
                content = dict(spark=1, service="team", at=entry["at"], cert=certificate or entry["cert"], code=ticket["pairing"])
                text = base64.urlsafe_b64encode(json.dumps(content).encode()).decode().rstrip("=")
                return "spark2://pair?d=" + text

            def write():
                wrong = link("0" * 64)
                output.write_text(json.dumps(dict(wrong=wrong, link=link(), owner=session.token,
                                                  page=f"http://127.0.0.1:{local.server_address[1]}")))

            write()
            print("ready", phones.server_address[1], fingerprint(session), flush=True)
            for line in sys.stdin:
                command = line.strip()
                if command in ("allow", "deny"):
                    waiting = session("devices")["requests"]
                    for request in waiting:
                        session("pair_" + command, id=request["id"])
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
                elif command == "stop":
                    break
            local.shutdown()


if __name__ == "__main__":
    main()
