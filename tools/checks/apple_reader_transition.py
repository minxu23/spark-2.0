"""Verify fixed-orientation native window captures from the isolated article probe."""
import argparse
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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("captures", nargs="+", type=Path)
    for capture in parser.parse_args().captures:
        print(capture.name, check(capture), "frames, stable insets and restored shelf")
