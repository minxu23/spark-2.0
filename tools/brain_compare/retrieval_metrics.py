"""Frozen paired evaluation. No document text, URLs or filesystem IDs in the benchmark.

A query contains a pool of judged documents. 'groups' are verified relevant
observations, not carrier IDs. An explicitly empty list is a negative judgement.
A missing judgement is unknown. Replications with unknown independence should
not be labeled as independent groups.
"""
import json
import random
import re
import statistics
import sys
from collections import defaultdict
from pathlib import Path

STAGES = ("ranked", "selected", "read", "cited")
CUTOFFS = (10, 24, 80)


def tag(value):
    if not isinstance(value, str) or not re.fullmatch(r"[a-zA-Z0-9_-]{1,96}", value):
        raise ValueError("expected opaque identifiers")
    return value


def identifiers(values):
    if not isinstance(values, list) or len(set(values)) != len(values):
        raise ValueError("expected a list of distinct IDs")
    return [tag(v) for v in values]


def audit(judgments, pipeline, cutoff):
    if type(cutoff) is not int or cutoff <= 0:
        raise ValueError("invalid cutoff")
    groups = {tag(k): set(identifiers(values)) for k, values in judgments.items()}
    relevant = set().union(*groups.values())
    previous = None
    seen = None
    losses = {}
    coverage = {}
    for stage in STAGES:
        if stage not in pipeline:
            if stage == "ranked" or any(s in pipeline for s in STAGES[STAGES.index(stage)+1:]):
                raise ValueError("missing stage")
            break
        docs = identifiers(pipeline[stage])
        if previous is not None and not set(docs) <= previous:
            raise ValueError("stage is not a subset of the previous stage")
        previous = set(docs)
        if stage == "ranked":
            top = set(docs[:cutoff])
        # Measure survivorship of the original top-k pool, even when later stages add other ranks.
        kept = previous & top
        judged = kept & groups.keys()
        found = set().union(*(groups[d] for d in judged))
        lost = (relevant if seen is None else seen) - found
        losses[stage] = sorted(lost)
        seen = found
        coverage[stage] = {
            "documents": len(kept), "judged": len(judged), "unknown": len(kept - judged),
            "judged_fraction": len(judged)/len(kept) if kept else None,
            "negative": sum(not groups[d] for d in judged),
            "groups": sorted(found),
            "recall": len(found)/len(relevant) if relevant else None,
        }
    return {"eligible_groups": len(relevant), "stages": coverage, "lost": losses}


def paired(queries, cutoff, seed=61, repetitions=4000):
    """Average within a topic before bootstrapping; translated queries are not new topics."""
    changes = defaultdict(list)
    rows = {}
    for query in queries:
        name, topic = tag(query["query"]), tag(query["topic"])
        if name in rows:
            raise ValueError("duplicate query")
        a, b = (audit(query["judgments"], query[k], cutoff) for k in ("baseline", "candidate"))
        old, new = (x["stages"]["ranked"] for x in (a, b))
        rows[name] = dict(baseline=a, candidate=b,
                          gained=sorted(set(new["groups"])-set(old["groups"])),
                          lost=sorted(set(old["groups"])-set(new["groups"])))
        if old["recall"] is not None:
            changes[topic].append(new["recall"]-old["recall"])
    diffs = [statistics.mean(changes[t]) for t in sorted(changes)]
    interval = None
    if len(diffs) >= 2:
        rng = random.Random(seed)
        draws = sorted(statistics.mean(rng.choices(diffs, k=len(diffs))) for _ in range(repetitions))
        interval = [draws[int(.025*repetitions)], draws[int(.975*repetitions)]]
    return dict(topics=len(diffs), delta=statistics.mean(diffs) if diffs else None,
                paired_interval=interval, queries=rows)


def ir_check(queries, arm, cutoff):
    """Optional ir_measures cross-check at document level only, preserving unknowns."""
    import ir_measures as ir
    if arm not in ("baseline", "candidate"):
        raise ValueError("invalid arm")
    qrels, results = [], []
    for query in queries:
        audit(query["judgments"], query[arm], cutoff)
        name = tag(query["query"])
        qrels.extend(ir.Qrel(name, doc, int(bool(groups))) for doc, groups in query["judgments"].items())
        for rank, doc in enumerate(query[arm]["ranked"]):
            results.append(ir.ScoredDoc(name, doc, 1/(rank+1)))
    return {str(k): v for k, v in ir.calc_aggregate([ir.Judged@cutoff, ir.R@cutoff], qrels, results).items()}


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("--ir-measures", action="store_true")
    args = parser.parse_args()
    tasks = json.loads(args.fixture.read_text())
    result = {k:paired(tasks,k) for k in CUTOFFS}
    if args.ir_measures:
        for k in CUTOFFS:
            result[k]["document_metrics"] = {arm:ir_check(tasks,arm,k) for arm in ("baseline","candidate")}
    print(json.dumps(result, indent=2, allow_nan=False))
