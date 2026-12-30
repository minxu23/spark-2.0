"""Offline diagnostics of local, trusted comparison directories. Never read .in or .out."""
from collections import defaultdict
from hashlib import sha256
from itertools import combinations
import json
from pathlib import Path
from statistics import median
import sys


def describe(trace):
    """Events are not tokens. Time between CLI events includes unobservable work."""
    if not trace:
        return None
    def first(kind):
        return next((e["seconds"] for e in trace if e["kind"] == kind), None)
    def has(e, flag):
        return flag in e.get("flags", ())
    jumps = [(b["seconds"]-a["seconds"], a["kind"], b["kind"])
             for a, b in zip(trace, trace[1:])]
    if any(gap < 0 for gap, _, _ in jumps):
        raise ValueError("non-monotonic trace")
    gap, a, b = max(jumps, default=(0, None, None))
    done = first("turn.completed")
    end = next((e["seconds"] for e in trace if e["kind"] in ("exit", "timeout")), None)
    return dict(turn=first("turn.started"), answer=first("answer.complete"), receipt=done,
                first_drop=next((e["seconds"] for e in trace if has(e,"stream disconnected")), None),
                reconnects=sum(e["kind"] == "error" and has(e,"reconnect") for e in trace),
                longest_gap=round(gap,3), gap_between=[a,b],
                after_receipt=round(end-done,3) if None not in (end, done) else None,
                clock_gap=round(max((abs(e["wall"]-e["seconds"]) for e in trace if "wall" in e),
                                    default=0),3))


def elapsed(rows):
    """Union of successful intervals. Excludes inter-call breaks and missing receipts."""
    end = total = 0
    for r in sorted(rows, key=lambda x:x["start"]):
        stop = r["start"]+r["duration"]
        total += max(0, stop-max(end, r["start"]))
        end = max(end, stop)
    return round(total,3)


def pairs(rows):
    buckets = defaultdict(list)
    for r in rows:
        key = tuple(r.get(k) for k in ("model","hash","schema"))
        if all(key) and r["duration"] > 0:
            buckets[key].append(r)
    matches = []
    for items in buckets.values():
        for a,b in combinations(sorted(items, key=lambda x:x["duration"]), 2):
            if a["source"] == b["source"]:
                continue
            matches.append(dict(fast=a["source"]+"/"+a["id"],slow=b["source"]+"/"+b["id"],
                                seconds=[a["duration"],b["duration"]],
                                factor=round(b["duration"]/a["duration"],2)))
    return sorted(matches, key=lambda p: -p["factor"])


def groups(rows):
    bins = {"unknown":[], "no_drop":[], "dropped":[]}
    for r in rows:
        flags = r.get("flags")
        if flags is None:
            key = "unknown"
        else:
            key = "dropped" if set(flags) & {"stream disconnected","reconnect"} else "no_drop"
        bins[key].append(r["duration"])
    return {k: dict(n=len(v), seconds=round(sum(v),3), median=round(median(v),3) if v else None,
                    max=max(v, default=None), slow=sum(s>=300 for s in v))
            for k,v in bins.items()}


def read(folder):
    for f in sorted(folder.glob("*/*.usage")):
        u = json.loads(f.read_text())
        start = u["started"]
        captures = [t for t in f.parent.glob(f.stem+".*.timing")
                    if abs(int(t.name.split(".")[1])/1e9-start)<3]
        if len(captures)>1:
            raise ValueError("ambiguous trace")
        trace = json.loads(captures[0].read_text()) if captures else []
        transport = f.with_name(f.stem+"."+str(int(start))+".transport")
        flags = None
        if transport.exists():
            flags = json.loads(transport.read_text())["flags"]
        elif trace and trace[-1]["kind"] in ("exit","timeout"):
            flags = sorted({flag for e in trace for flag in e["flags"]})
        schema = f.with_suffix(".schema")
        digest = sha256(schema.read_bytes()).hexdigest() if schema.exists() else None
        yield dict(source=f.parent.name, id=f.stem, model=u["model"], hash=u["inputHash"],
                   schema=digest, start=start, duration=u["seconds"], flags=flags,
                   trace=describe(trace))


def report(rows):
    return dict(groups=groups(rows), paired=pairs(rows), elapsed=elapsed(rows),
                traces={r["source"]+"/"+r["id"]:r["trace"] for r in rows if r.get("trace")})


if __name__ == "__main__":
    print(json.dumps(report(list(read(Path(sys.argv[1])))), ensure_ascii=False, indent=2))

