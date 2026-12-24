#!/usr/bin/env python3
"""多账号压力测试。在临时目录里启动一个 Spark Cloud，用合成成员和资料发请求，统计每种操作的等待时间。

不连接任何现有服务，结束后删除全部数据。例：
  python3 tools/stress-cloud.py --members 20 --active 10 --seconds 20 --cores 2
"""
import argparse
import http.client
import json
import os
import random
import re
import signal
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from collections import defaultdict
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT))
from packages.foundation.workspace import Workspace, fingerprint  # noqa: E402

WORDS = "公司 发布 模型 服务 数据 用户 研究 团队 系统 训练 芯片 能源 市场 工程 设计 语言 图像 方法 结果 问题 成本 时间 计划 测试".split()
OWNER = "owner-" + "o" * 40


def token(number):
    return f"member-{number:04d}-" + "t" * 40


def text(rng, size):
    """Chinese prose of about this many characters, in paragraphs."""
    parts, length = [], 0
    while length < size:
        part = "，".join("".join(rng.choices(WORDS, k=rng.randint(3, 8))) for _ in range(rng.randint(3, 9))) + "。"
        parts.append(part)
        length += len(part) + 2
    return "\n\n".join(parts)


def seed(path, options):
    """Members with a library. The first one has collected ten times as much as the others."""
    rng, now = random.Random(7), int(time.time())
    Workspace(path, "cloud", OWNER)
    db = sqlite3.connect(path)
    # Enough different texts that no cache can answer for all of them.
    articles, transcripts = [text(rng, 5000) for _ in range(60)], [text(rng, 40_000) for _ in range(12)]
    shelves = {}
    for number in range(options.members):
        me, scale = f"member{number:04d}", 10 if number == 0 else 1
        db.execute("INSERT INTO members VALUES(?,?,?,0,1)", (me, "member", fingerprint(token(number))))
        docs = [f"{me}-doc-{index}" for index in range(options.docs * scale)]
        jobs = [f"{me}-job-{index}" for index in range(options.jobs * scale)]
        for index, key in enumerate(docs):
            at = now - rng.randint(0, 90 * 86400)
            db.execute("INSERT INTO docs VALUES(?,?,?,?,1,0)", (key, me, f"文章 {index}", f"第 {index} 篇\n\n" + rng.choice(articles)))
            db.execute("INSERT INTO audit(actor,action,target,at) VALUES(?,'put',?,?)", (me, fingerprint(key), at))
            db.execute("INSERT INTO material_labels VALUES('doc',?,'信息',?)", (key, f"来源 {index % 20}"))
            if index % 3 == 0:
                db.execute("INSERT INTO personal_state(member,kind,resource,version,fields,confirmed_at) VALUES(?,'doc',?,1,?,?)",
                           (me, key, json.dumps(dict(read=True)), at))
        for index, key in enumerate(jobs):
            at = now - rng.randint(0, 90 * 86400)
            payload = json.dumps(dict(video=f"{number:04d}{index:07d}"))
            db.execute("INSERT INTO jobs(id,owner,request,payload,state,transcript,summary,created) VALUES(?,?,?,?,'done',?,?,?)",
                       (key, me, key, payload, rng.choice(transcripts), rng.choice(articles)[:1500], at))
            db.execute("INSERT INTO audit(actor,action,target,at) VALUES(?,'done',?,?)", (me, key, at))
            db.execute("INSERT INTO job_titles VALUES(?,?)", (key, f"节目 {index}"))
        for index in range(options.sources * scale):
            source = f"{me}-source-{index}"
            db.execute("INSERT INTO subscription_sources(id,owner,name,kind,url,group_name) VALUES(?,?,?,'info',?,'信息')",
                       (source, me, f"来源 {index}", f"https://example.com/{source}"))
            db.execute("INSERT INTO feed_checks VALUES(?,?,'',1)", (source, now))
            for item in range(50):
                url = f"https://example.com/{source}/{item}"
                day = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - rng.randint(0, 90 * 86400)))
                db.execute("INSERT INTO feed_items VALUES(?,?,'',?,?,?,'','backlog')",
                           (source, "url:" + fingerprint(url), f"条目 {item}", url, day))
        shelves[number] = (docs, jobs)
    db.commit()
    db.close()
    Workspace(path, "cloud")  # Fills the tables that are derived from the texts, as an upgrade does.
    return shelves


class Client:
    """One device: a page that is open, asking one thing after the other over its own connections."""

    def __init__(self, port, number):
        self.port, self.token, self.number = port, token(number), number

    def ask(self, op, data):
        start = time.perf_counter()
        try:
            connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=35)
            connection.request("POST", "/v1/" + op, json.dumps(data), {
                "Authorization": "Bearer " + self.token, "Content-Type": "application/json"})
            response = connection.getresponse()
            body = json.loads(response.read())
            connection.close()
            status = response.status
        except (OSError, http.client.HTTPException) as problem:
            status, body = 0, {"error": type(problem).__name__}
        return time.perf_counter() - start, status, body


# How often each is asked. Taken from what the web page and the phone send while somebody reads.
MIX = (("reader", 30), ("shelf", 14), ("capabilities", 8), ("jobs", 10), ("shelf_facets", 5), ("brief", 5),
       ("subscription_inbox", 4), ("continuity_list", 3), ("search", 4), ("personal_get", 10), ("personal_patch", 8), ("put", 4), ("versions", 2))


class Person(threading.Thread):
    def __init__(self, port, number, shelf, until, pause, record):
        super().__init__(daemon=True)
        self.client, self.shelf, self.until, self.pause, self.record = Client(port, number), shelf, until, pause, record
        self.rng, self.count, self.name = random.Random(number), 0, f"{number:04d}-{id(self):x}"

    def data(self, op):
        docs, jobs = self.shelf
        doc = self.rng.choice(docs)
        self.count += 1
        if op == "reader":
            return dict(kind="job", id=self.rng.choice(jobs)) if jobs and self.rng.random() < 0.3 else dict(kind="doc", id=doc)
        if op == "brief":
            return dict(today=int(time.time()) - 86400)
        if op == "search":
            return dict(query=self.rng.choice(WORDS))
        if op == "personal_get":
            return dict(target=dict(kind="doc", id=doc))
        if op == "continuity_list":
            return dict(type=self.rng.choice(("reading", "task")))
        if op == "put":
            return dict(id=f"new-{self.name}-{self.count}", base=0, title="新文章", body=self.name + "\n\n正文" * 500,
                        request=f"put-{self.name}-{self.count}")
        if op == "versions":
            return dict(ids=docs[:500])
        return {}

    def run(self):
        ops, weights = zip(*MIX)
        while time.monotonic() < self.until:
            op = self.rng.choices(ops, weights)[0]
            if op == "personal_patch":
                self.patch()
            else:
                self.send(op, self.data(op))
            time.sleep(self.rng.expovariate(1 / self.pause) if self.pause else 0)

    def send(self, op, data):
        taken, status, body = self.client.ask(op, data)
        self.record(self.client.number, op, taken, status, body)
        return body

    def patch(self):
        item = dict(target=dict(kind="doc", id=self.rng.choice(self.shelf[0])))
        now = self.send("personal_get", item)
        if "version" in now:
            self.count += 1
            self.send("personal_patch", dict(item, baseVersion=now["version"], sourceRev=now["rev"],
                                             request=f"patch-{self.name}-{self.count}", set=dict(starred=self.rng.random() < 0.5)))


def percentile(values, share):
    return sorted(values)[min(len(values) - 1, int(len(values) * share))]


def table(title, records):
    print(f"\n{title}")
    print(f"{'操作':<18}{'次数':>7}{'中位':>10}{'95%':>10}{'最长':>10}{'失败':>7}  （毫秒）")
    groups = defaultdict(list)
    for _, op, taken, status, body in records:
        groups[op].append((taken * 1000, status, body))
    for op, rows in sorted(groups.items(), key=lambda pair: -percentile([row[0] for row in pair[1]], .95)):
        times = [row[0] for row in rows]
        bad = defaultdict(int)
        for _, status, body in rows:
            # Two devices of one member may change the same article, which the service must refuse.
            if status != 200 and body.get("error") != "revision_conflict":
                bad[f"{status} {body.get('error')}"] += 1
        print(f"{op:<20}{len(rows):>7}{statistics.median(times):>12.0f}{percentile(times, .95):>12.0f}{max(times):>12.0f}"
              f"{sum(bad.values()):>8}  {dict(bad) or ''}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--members", type=int, default=20)
    parser.add_argument("--docs", type=int, default=300, help="每位成员的文章数，第一位是十倍")
    parser.add_argument("--jobs", type=int, default=30, help="每位成员整理好的节目数，第一位是十倍")
    parser.add_argument("--sources", type=int, default=14, help="每位成员的订阅来源数，第一位是十倍")
    parser.add_argument("--active", type=int, default=10, help="同时在用的设备数，按成员轮流分配")
    parser.add_argument("--pause", type=float, default=1.0, help="每台设备两次操作之间平均停几秒")
    parser.add_argument("--seconds", type=int, default=20)
    parser.add_argument("--cores", type=int, default=2, help="服务可用的处理器数，仅 Linux")
    parser.add_argument("--alone", action="store_true", help="只测每种操作单独做要多久")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="spark-stress-") as folder:
        state = Path(folder) / "state"
        state.mkdir(mode=0o700)
        start = time.monotonic()
        shelves = seed(state / "service.sqlite", options)
        (state / "owner.token").touch(mode=0o600)
        (state / "owner.token").write_text(OWNER)
        size = (state / "service.sqlite").stat().st_size
        print(f"{options.members} 位成员，资料 {size / 1e6:.0f} MB，准备用时 {time.monotonic() - start:.0f} 秒")
        pin = (lambda: os.sched_setaffinity(0, range(options.cores))) if hasattr(os, "sched_setaffinity") else None
        service = subprocess.Popen([sys.executable, "-m", "servers.cloud", "--state", state], cwd=PROJECT,
                                   stdout=subprocess.PIPE, text=True, preexec_fn=pin)
        try:
            port = int(re.search(r"(\d+)\)", service.stdout.readline())[1])
            records = []
            for number, name in ((0, "资料最多的成员"), (1, "普通成员")):
                person = Person(port, number, shelves[number], 0, 0, lambda *row: records.append(row))
                for op, _ in MIX:
                    for _ in range(5):
                        person.patch() if op == "personal_patch" else person.send(op, person.data(op))
                table(f"单独使用，{name}", records)
                records.clear()
            if options.alone:
                return
            until = time.monotonic() + options.seconds
            people = [Person(port, index % options.members, shelves[index % options.members], until, options.pause,
                             lambda *row: records.append(row)) for index in range(options.active)]
            for person in people:
                person.start()
            for person in people:
                person.join()
            table(f"{options.active} 台设备同时使用 {options.seconds} 秒，共 {len(records) / options.seconds:.1f} 次/秒", records)
        finally:
            service.send_signal(signal.SIGINT)
            try:
                service.wait(40)
            except subprocess.TimeoutExpired:
                service.kill()


if __name__ == "__main__":
    main()
