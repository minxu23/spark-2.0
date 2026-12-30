"""Check Duo root alignment in unscaled app-window captures (both displays required)."""
import argparse
from pathlib import Path
from statistics import median

from PIL import Image


EXPANDED = (951, 669)
RAIL_WIDTH = 84
MODES = ("light", "dark")
PAGES = ("today", "shelf", "review", "mine")


def header_mark(path, points):
    with Image.open(path) as image:
        width, height = points
        scale = image.width / width
        if scale < 1 or abs(image.height - height * scale) > 1:
            raise ValueError(f"{path.name} does not match {width} × {height} pt")
        # Search just the first rows, clear of categories, actions and the rail.
        crop = image.crop((0, 0, round(192 * scale), round(124 * scale))).convert("RGB")
    for y in range(crop.height):
        for x in range(crop.width):
            r, g, b = crop.getpixel((x, y))
            if b > 145 and b - r > 55 and b - g > 25:
                return x / scale, y / scale
    raise ValueError(f"No page mark in {path.name}")


def check(folder, points):
    width = points[0]
    margin = max(0, (width - RAIL_WIDTH - 680) / 2) + 24
    errors = []
    for mode in MODES:
        anchors = []
        for page in PAGES:
            path = folder / f"{mode}-{page}.png"
            x, y = header_mark(path, points)
            anchors.append((x, y))
            # The 20 pt mark sits inside a 44 pt row with a 14 pt top inset.
            if not (margin <= x <= margin + 20 and 25 <= y <= 31):
                errors.append(f"{path.name} mark at {x:.1f}, {y:.1f} pt")
        if any(max(axis) - min(axis) > 1 for axis in zip(*anchors)):
            errors.append(f"{width} {mode} page marks differ by more than 1 pt")
    return errors


def expanded_luma(path):
    with Image.open(path) as image:
        width, height = EXPANDED
        scale = image.width / width
        if scale < 1 or abs(image.height - height * scale) > 1:
            raise ValueError(f"{path.name} does not match {width} × {height} pt")
        return image.convert("L")


def rail_geometry(image):
    width, height = image.size
    pixels = image.load()
    rail_left = width - RAIL_WIDTH

    # Locate the vertical rule along the rail, above the navigation capsule.
    columns = {
        x: median(pixels[x, y] for y in range(280, 390))
        for x in range(rail_left - 16, rail_left + 17)
    }
    candidates = range(rail_left - 15, rail_left + 16)
    contrasts = {
        x: min(abs(columns[x] - columns[x - 1]), abs(columns[x] - columns[x + 1]))
        for x in candidates
    }
    divider = max(contrasts, key=contrasts.get)
    measured_width = width - divider if contrasts[divider] >= 6 else None

    # The capsule has a rounded lower tip. Measure its last visible row
    # against the adjacent rail fill, which works in either appearance.
    for y in range(height - 9, height - 100, -1):
        background = median(pixels[x, y] for x in range(width - 10, width - 2))
        tip = [x for x in range(rail_left + 3, width - 10) if abs(pixels[x, y] - background) >= 8]
        if len(tip) >= 5:
            return measured_width, (tip[0] + tip[-1] + 1) / 2, height - y - 1
    return measured_width, None, None


def mask_reaches_bottom(closed, opened):
    if closed.size != opened.size:
        return False
    width, height = closed.size
    before, after = closed.load(), opened.load()
    # Compare the exposed left canvas in the same appearance. The last
    # physical row catches a clear strip even in a 3× capture.
    for y in (height - 1, height - round(12 * width / EXPANDED[0])):
        for start, end in ((0.02, 0.06), (0.06, 0.10)):
            darker = median(
                before[x, y] - after[x, y]
                for x in range(round(start * width), round(end * width))
            )
            if darker < 2:
                return False
    return True


def check_device_rail(folder):
    errors = []
    for mode in MODES:
        for page in PAGES:
            path = folder / f"{mode}-{page}.png"
            image = expanded_luma(path).resize(EXPANDED, Image.Resampling.BOX)
            width, center, inset = rail_geometry(image)
            if width != RAIL_WIDTH:
                measured = f"{width} pt" if width is not None else "undetected"
                errors.append(f"{path.name} rail width {measured} (expected {RAIL_WIDTH} pt)")
            if center is None:
                errors.append(f"{path.name} navigation capsule undetected")
            elif abs(center - 909) > 1 or abs(inset - 34) > 2:
                errors.append(f"{path.name} capsule center x={center:.1f}, bottom inset={inset} pt")

        path = folder / f"{mode}-side.png"
        try:
            closed = expanded_luma(folder / f"{mode}-today.png")
            if not mask_reaches_bottom(closed, expanded_luma(path)):
                errors.append(f"{path.name} drawer scrim does not reach the bottom")
        except (OSError, ValueError) as error:
            errors.append(str(error))
    return errors


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cover", type=Path, help="466 × 678 pt capture directory")
    parser.add_argument("expanded", type=Path, help="951 × 669 pt capture directory")
    parser.add_argument(
        "--device-rail", action="store_true", help="check expanded device rail, capsule and drawer scrim"
    )
    args = parser.parse_args()
    failures = check(args.cover, (466, 678)) + check(args.expanded, EXPANDED)
    if args.device_rail:
        failures += check_device_rail(args.expanded)
    if failures:
        raise SystemExit("\n".join(failures))
    print("16 Duo home headers aligned across both displays and appearances.")
    if args.device_rail:
        print("8 expanded Duo rails and navigation capsules, 2 drawer scrims verified.")
