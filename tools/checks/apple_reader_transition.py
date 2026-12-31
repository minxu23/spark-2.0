"""Verify fixed-orientation native window captures from the isolated article probe."""
import argparse
import json
import re
from pathlib import Path

from PIL import Image, ImageChops


def check(folder):
    log = (folder / "result.txt").read_text(encoding="utf-8").splitlines()
    if not log or log[-1] != "finished" or not any("startup local=true" in line for line in log):
        raise ValueError("expected a complete run in the local fixture")
    frames = [line for line in log if re.match(r"^frame\d+ ms=", line)]
    if len(frames) < 10:
        raise ValueError("missing transition frames")
    names = ["shelf"] + [f"frame{i}" for i in range(len(frames))] + ["article", "back"]
    samples = [line for line in log if line.split(" ", 1)[0] in names]
    if [s.split(" ", 1)[0] for s in samples] != names:
        raise ValueError("frames missing or out of order")
    insets = []
    for name, line in zip(names, samples):
        match = re.search(r"UIEdgeInsets\(([^)]+)\)", line)
        if not match:
            raise ValueError(f"{name} lacks window geometry")
        insets.append(match.group(1))
        with Image.open(folder / (name + ".png")) as image:
            image.verify()
    if len(set(insets)) != 1:
        raise ValueError(f"window safe area changed during push: {sorted(set(insets))}")
    with Image.open(folder / "shelf.png") as before, Image.open(folder / "back.png") as after:
        if before.size != after.size or ImageChops.difference(before.convert("RGB"), after.convert("RGB")).getbbox():
            raise ValueError("return did not restore the same visible shelf")
    return len(frames)


def check_stack(folder, budget_kib):
    """Check the instrumented reader in the isolated, unoptimized arm64 build."""
    samples = json.loads((folder / "stack.json").read_text(encoding="utf-8"))
    required = {"body", "destinations", "sheets", "dressed", "textAndNotes", "article", "heading"}
    if not isinstance(samples, dict) or not required.issubset(samples):
        raise ValueError("incomplete stack trace")
    if any(type(value) is not int or value <= 0 for value in samples.values()):
        raise ValueError("invalid stack measurements")
    stage = max(samples, key=samples.get)
    peak = samples[stage]
    if peak > budget_kib * 1024:
        raise ValueError(f"{stage} used {peak} bytes, above {budget_kib} KiB budget")
    return peak


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stack-budget-kib", type=int, help="require stack.json and check sampled bytes")
    parser.add_argument("captures", nargs="+", type=Path)
    args = parser.parse_args()
    for capture in args.captures:
        if args.stack_budget_kib is not None:
            print(capture.name, check_stack(capture, args.stack_budget_kib), "peak sampled bytes")
        print(capture.name, check(capture), "frames, stable insets and restored shelf")
