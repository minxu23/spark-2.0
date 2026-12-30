"""Offline planning from confirmed single-claim checks. Outputs only request ids and counts."""
import csv
import hashlib
import os
from pathlib import Path
import re
import sys

from broker import data, prepare


def inspect_one(path):
    receipt = data(path)
    raw = path.with_suffix(".in")
    if hashlib.sha256(prepare(raw)[1].encode()).hexdigest() != receipt["inputHash"]:
        raise ValueError("input digest mismatch")
    stage, task, context = data(raw)
    if not ('逐分句' in task and '"part"' in task and '"basis"' not in task):
        return None
    front, sep, _ = context.partition("\n[E")
    claim = front.split()[0]
    numbers = [int(s) for s in re.findall(r"^(\d+) ", front, re.M)]
    if not sep or not re.fullmatch(r"C[0-9]+\.[0-9]+",claim) or not numbers or numbers != list(range(1,len(numbers)+1)):
        raise ValueError("unexpected claim format")
    # Include extra headroom for citation labels and formatting lost when splitting the text.
    return (claim,len(numbers),len(context)+40*len(numbers)+200,path.stem)


def plan(calls):
    group = []
    for call in calls:
        if group and (call is None or len(group) >= 4 or call[0] in {g[0] for g in group}
                      or sum(g[1] for g in group) + call[1] > 14
                      or sum(g[2] for g in group) + call[2] > 12000):
            yield group
            group = []
        if call is not None:
            group.append(call)
    if group:
        yield group


def repeated_sources(folder, group):
    seen = {}
    count = chars = 0
    for *_,request in group:
        context = data(folder/(request+".in"))[2]
        parts = re.split(r"(?m)(?=^\[E\d+\] 资料\d+《)",context)[1:]
        if not parts:
            raise ValueError("missing evidence in verified call")
        for part in parts:
            key = part.split("]",1)[0]
            passage = part.rstrip("\n")
            if key in seen:
                if seen[key] != passage:
                    raise ValueError("source drift within group")
                count += 1
                chars += len(passage)
            seen[key] = passage
    return count,chars


def replay(root, target):
    with target.open("w",encoding="utf-8-sig",newline="") as out:
        writer = csv.writer(out)
        writer.writerow(["trial","group","original_requests","claims","clauses","estimated_size","repeated_sources","repeated_chars"])
        for name in ("B1","B2","B3"):
            lookup = {int(p.stem[1:]):p for p in (root/name).glob("R*.usage")}
            # Never group across a review packet, interruption or missing receipt.
            calls = [inspect_one(lookup[i]) if i in lookup else None for i in range(1,max(lookup)+1)]
            groups = list(plan(calls))
            if [c for g in groups for c in g] != [c for c in calls if c]:
                raise ValueError("coverage changed")
            for i,g in enumerate(groups,1):
                writer.writerow([name,i," ".join(c[3] for c in g),len(g),sum(c[1] for c in g),sum(c[2] for c in g),
                                 *repeated_sources(root/name,g)])
            print(name,sum(map(len,groups)),"requests",sum(c[1] for g in groups for c in g),"clauses",len(groups),"planned groups")


if __name__ == "__main__":
    os.umask(0o077)
    replay(Path(sys.argv[1]),Path(sys.argv[2]))
