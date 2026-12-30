"""Offline replay for runs with one reading pass and one independent challenge.

Orders fixed jobs on a bounded pool. No provider, changes to evidence, timeouts,
or assumptions that interrupted calls have zero cost. The estimates concern
only recorded service durations, not end-to-end latency.
"""
import json
import math
from pathlib import Path
import sys


def ordered_pool(work, lanes):
    if type(lanes) is not int or lanes<1:
        raise ValueError("positive integer worker count required")
    finish = [0.0]*lanes
    for x in work:
        slot = min(range(lanes),key=finish.__getitem__)
        finish[slot] += x
    return max(finish)


def replay(rows, lanes=2):
    durations=[]
    for row in rows:
        seconds=row["seconds"]
        if isinstance(seconds,bool) or not math.isfinite(seconds) or seconds <= 0:
            raise ValueError("invalid duration")
        durations.append(seconds)
    phases=[r["phase"] for r in rows]
    if "独立寻找反证" not in phases or "生成摘要" not in phases:
        raise ValueError("incomplete draft")
    split=phases.index("独立寻找反证")
    prefix=phases[:split]
    if (len(prefix)<2 or set(prefix)!={"精读原文"} or phases[split+1:split+2]!=["裁决未决异议"]
        or not phases[split+2:-1] or set(phases[split+2:-1])!={"分章撰写"}
        or phases[-1]!="生成摘要"):
        raise ValueError("only supports ordered draft stages with a single pair of readers")
    # The last read is research synthesis. Earlier requests independently shortlist
    # evidence. The ordering of input batches, not response order, determines merge.
    pick=durations[:split-1]
    read=durations[split-1:split+1]
    plan=durations[split+1]
    write=durations[split+2:-1]
    summary=durations[-1]
    early=ordered_pool(pick,lanes)
    both=ordered_pool(read,lanes)
    chapters=ordered_pool(write,lanes)
    base=sum(durations)
    result=dict(serial=base, readers_only=base-sum(read)+both,
                parallel_pick=base-sum(pick)+early, parallel_chapters=base-sum(write)+chapters,
                combined=early+both+plan+chapters+summary,
                notes_serial=sum(pick)+read[0], notes_combined=early+read[0],
                outline_combined=early+both+plan,
                first_chapter_combined=early+both+plan+write[0],
                authoring_combined=early+both+plan+chapters)
    return {k:round(v,3) for k,v in result.items()}


def receipt_sequence(root):
    # Local regression fixtures only. Never infer a missing response or silently skip it.
    rows=[]
    for path in sorted(Path(root).glob("R[0-9]*.usage"),key=lambda p:int(p.stem[1:])):
        if int(path.stem[1:]) != len(rows)+1:
            raise ValueError("missing draft receipt")
        row=json.loads(path.read_text())
        rows.append(row)
        if row["phase"]=="生成摘要":
            return rows
    raise ValueError("no draft receipt")


if __name__=="__main__":
    print(json.dumps([replay(receipt_sequence(p)) for p in sys.argv[1:]],indent=2))
