"""Check the isolated six-page probe on Duo, or iPhone and iPad with both rail states."""
import argparse
from pathlib import Path

from PIL import Image, ImageChops, ImageStat

PAGES = ("today", "shelf", "review", "mine", "focus", "read")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def load(path, size):
    with Image.open(path) as image:
        require(image.size == size, f"{path.name}: unexpected size {image.size}")
        return image.convert("L")


def check_column(image, name, scale, rail, margin):
    # Find an inset separator or the straight sides of a filled control.
    # Omit the top bar, rail separator and home indicator. The fixture contains
    # at least one full-width divider in each of the six content columns.
    width = image.width - rail * scale
    inset = margin * scale
    line = image.crop((0, 60 * scale, width - 4, image.height - 35 * scale))
    for y in range(line.height):
        row = line.crop((0, y, line.width, y + 1)).tobytes()
        if abs(row[inset + 36] - row[0]) < 3:
            continue
        center = row[inset + 36 : -inset - 36]
        if max(center) - min(center) > 4:
            continue
        marked = row.translate(bytes(int(abs(i - row[0]) >= 3) for i in range(256)))
        if (marked.find(1), width - 1 - marked.rfind(1)) == (inset, inset):
            return
    raise ValueError(f"{name}: no content span with two {margin} pt margins")


def check_shelf_rules(image, form, scale, rail, margin, recent=None):
    """Fixed five-article fixture, default type size, unscrolled shelf."""
    # The active tab covers part of the category rule; sample its middle.
    width = image.width - rail * scale
    inset = margin * scale
    top = {"duo": 161, "phone": 206, "pad": 259}[form] * scale
    color = image.getpixel((width // 2, top))
    paper = image.getpixel((0, top))
    require(abs(color - paper) >= 3, "category rule missing")

    # A second line above the first article used to merge with the tab rule.
    for y in range(top + scale, top + 10 * scale):
        require(abs(image.getpixel((width // 2, y)) - paper) <= 2, "extra line above first article")
    check_rules(image, top + 10 * scale, scale, width, inset, color)
    if recent is not None:
        # The scrolled "Today" sample shows its recent articles below 350 pt.
        check_rules(recent, 350 * scale, scale, width, inset, color)


def check_rules(image, start, scale, width, inset, color):
    ink = bytes(int(abs(i - color) <= 2) for i in range(256))
    rows = []
    for y in range(start, image.height - 85 * scale):
        row = image.crop((0, y, width, y + 1)).tobytes()
        if row[width // 3:width * 2 // 3].strip(bytes([color])):
            continue
        marks = row.translate(ink)
        edges = (marks.find(1), width - marks.rfind(1) - 1)
        require(edges == (inset, inset), f"incorrect article divider at {y}px: {edges}")
        if not rows or y != rows[-1][-1] + 1:
            rows.append([])
        rows[-1].append(y)
    require(len(rows) >= 2, "missing separators between articles")
    require(all(len(row) == scale for row in rows), "article divider is not one point thick")


def check_pop(folder, route, start, target, size, scale, rail):
    # Full-size images use the native scale. The time series is captured at 1x. The very
    # first sample can still be the outgoing page before UIKit commits the pop.
    end = load(folder / f"{route}-returned.png", target.size)
    width = (size[0] - rail) * scale
    diff = ImageChops.difference(target, end).crop((0, 0, width - 3, end.height))
    require(diff.getextrema()[1] <= 12, f"{route}: main column changed after return")
    frames = sorted(folder.glob(f"{route}-return-*.png"))
    require(len(frames) == 21, f"{route}: expected 21 samples")
    final = load(frames[-1], size)
    rect = (0, 0, size[0] - rail - 1, size[1])
    outgoing = start.resize(size)
    for index, path in enumerate(frames):
        require(path.stem == f"{route}-return-{index:02}", f"{route}: skipped frame")
        frame = load(path, size)
        delta = ImageChops.difference(frame, final).crop(rect)
        if delta.getextrema()[1] <= 12:
            continue
        if index == 0:
            previous = ImageChops.difference(frame, outgoing).crop(rect)
            if ImageStat.Stat(previous).mean[0] < 3:
                print(f"{route}: first sample still shows the outgoing page")
                continue
        raise ValueError(f"{path.name}: unstable return in the main column")
    # Also guard against a delayed jump after the entire burst.
    restored = ImageChops.difference(final, end.resize(size)).crop(rect)
    require(ImageStat.Stat(restored).mean[0] < 3, f"{route}: last sample differs from restored page")


def check(folder, size, margin, rail, form, *, shelf_rules=False):
    scale = 2 if form == "pad" else 3
    log = (folder / "result.txt").read_text().splitlines()
    require("seeded87" in log and log[-1] == "complete87", "incomplete isolated run")
    for theme, style in (("light", 1), ("dark", 2)):
        images = {}
        for page in PAGES:
            name = f"{theme}-{page}"
            require(any(s.startswith(f"{name} {size[0]}x{size[1]} ") and
                        s.endswith(f"scale={scale}.0 form={form} style={style}") for s in log), f"missing {name}")
            images[page] = load(folder / f"{name}.png", (size[0] * scale, size[1] * scale))
            check_column(images[page], name, scale, rail, margin)
        if shelf_rules:
            recent = load(folder / f"{theme}-recent.png", images["shelf"].size) if form == "duo" else None
            check_shelf_rules(images["shelf"], form, scale, rail, margin, recent)
        for source, target in (("read", "shelf"), ("focus", "today")):
            check_pop(folder, f"{theme}-{source}", images[source], images[target], size, scale, rail)
        print(f"{folder.name} {theme}: 6 columns aligned, 42 return samples checked")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--shelf-rules", action="store_true", help="Check first and interior shelf rules")
    parser.add_argument("--phone-pad", action="store_true",
                        help="iPhone, portrait open/closed, landscape open/closed")
    parser.add_argument("folders", nargs="+", type=Path)
    args = parser.parse_args()
    # Measured baselines are deliberately independent of the app's formula.
    cases = [
        ((390, 844), 24, 0, "phone"),
        ((834, 1210), 31, 324, "pad"),
        ((834, 1210), 50, 0, "pad"),
        ((1210, 834), 52, 324, "pad"),
        ((1210, 834), 52, 0, "pad"),
    ] if args.phone_pad else [
        ((466, 678), 24, 84, "duo"),
        ((951, 669), 52, 84, "duo"),
    ]
    if len(args.folders) != len(cases):
        parser.error(f"expected {len(cases)} capture folders")
    for folder, case in zip(args.folders, cases):
        check(folder, *case, shelf_rules=args.shelf_rules)
