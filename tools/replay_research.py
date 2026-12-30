"""Reconstruct passage delivery from read-only experiment artifacts. Prints counts and anonymous IDs only."""
import argparse
import hashlib
import json
import re
from pathlib import Path


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def order_by_evidence(windows, contexts):
    """Resolve the actual reader identifiers, independent of file or window order."""
    indexed = {}
    for text in contexts:
        headers = list(re.finditer(r"(?m)^\[E([1-9]\d*)\] 资料\d+", text))
        for pos, header in enumerate(headers):
            end = headers[pos+1].start() if pos+1 < len(headers) else len(text)
            row = text[header.end():end]
            matches = [pair for pair in windows if pair[1] in row]
            number = int(header[1])
            if len(matches) != 1 or number in indexed:
                raise ValueError("duplicate, truncated or ambiguous evidence")
            indexed[number] = matches[0]
    if set(indexed) != set(range(1,len(windows)+1)) or set(indexed.values()) != set(windows):
        raise ValueError("incomplete reader inputs")
    return [indexed[i] for i in sorted(indexed)]


def replay(root, history):
    base = root / "selection"
    for rel, expected in load(root / "eval/locked.json").items():
        file = (root / rel).resolve()
        if not file.is_relative_to(root.resolve()) or hashlib.sha256(file.read_bytes()).hexdigest() != expected:
            raise ValueError("frozen source mismatch")
    rows = load(base / "rows.json")
    rounds = load(base / "rounds.json")
    windows = [(row["id"], w["text"]) for row in rows for w in row["windows"]]
    ids = set(range(1, len(windows)+1))
    if len({w for _, w in windows if w}) != len(windows):
        raise ValueError("ambiguous window identity")
    hits = {k for r in rounds for route in r["routes"] for k in route}
    candidates = {k for r in rounds for k in r["candidates"]}
    selected = {row["id"] for row in rows}
    allowed = {"local:"+k for k in load(root/"allowed.json")}
    mapping = load(history/"v42-migration/library-mapped.json")
    prior = load(history/"v32/selection/rows.json")
    sample = []
    for target in load(history/"v35/recall.json"):
        doc, = (d for d in prior if d["title"] == target["title"])
        sample.append("local:"+mapping[doc["id"].removeprefix("local:")])
    output = root/"recheck"
    windows = order_by_evidence(windows, [load(output / f"R{i}.in")[2] for i in range(1,6)])
    final = load(output/"versions.json")["versions"][-1]
    cited = {e for chapter in final["sections"] for item in chapter["items"] for e in item["evidence"]}
    read = {e for i in range(1,6) for e in load(output/f"R{i}.out")}
    if not cited <= ids or not read <= ids:
        raise ValueError("invalid reference")
    cited_docs = {windows[e-1][0] for e in cited}

    def loss(k):
        if k not in allowed:
            return "restricted"
        if k not in hits:
            return "miss"
        if k not in candidates:
            return "notShown"
        if k not in selected:
            return "notSelected"
        return "cited" if k in cited_docs else "selected"

    deliveries = {}
    for i in range(1,12):
        context = load(output/f"R{i}.in")[2]
        full = {e for e, (_, w) in enumerate(windows,1) if w in context}
        mentions = {int(n) for n in re.findall(r"\[E([1-9]\d*)\]",context)}
        deliveries[i] = {"full":sorted(full), "mentionOnly":sorted(mentions-full)}
    chapters = [set(deliveries[i]["full"]) for i in (9,10,11)]
    shared = [set(deliveries[i]["full"]) for i in (6,7,8)]
    return dict(hits=len(hits), candidates=len(candidates), selected=len(selected), windows=len(ids),
                read=len(read), shared=list(map(len,shared)), identical=shared[0]==shared[1]==shared[2],
                chapters=list(map(len,chapters)), union=len(set.union(*chapters)),
                cited=len(cited), historical=[loss(k) for k in sample], deliveries=deliveries,
                counterexamples={str(e): dict(chapters=[i for i,s in enumerate(chapters,1) if e in s],
                                  cited=e in cited, decision="unknown") for e in (49,67)})


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("snapshot", type=Path)
    parser.add_argument("history", type=Path)
    opts = parser.parse_args()
    result = replay(opts.snapshot,opts.history)
    print(json.dumps(result, ensure_ascii=False, indent=2))

