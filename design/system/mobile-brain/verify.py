"""只读校验移动端设计数据及其原型来源。"""

import argparse
import base64
import gzip
import hashlib
import json
import math
from pathlib import Path
import re
import sys
import zipfile
import zlib


HERE = Path(__file__).resolve().parent
SOURCE = HERE.parents[1] / "prototypes/移动端交互重构/Brain"
FORMS = ("fold", "phone", "duo", "pad")
MODES = ("light", "dark")
LABELS = tuple(f"{form}-{mode}" for form in FORMS for mode in MODES)
SCENE_COUNT = 138


def require(condition, message):
    if not condition:
        raise ValueError(message)


def unique_object(pairs):
    obj = {}
    for key, value in pairs:
        require(key not in obj, f"JSON 键重复 {key!r}")
        obj[key] = value
    return obj


JSON = json.JSONDecoder(object_pairs_hook=unique_object)


def same_keys(actual, expected, context):
    missing, extra = sorted(set(expected) - set(actual)), sorted(set(actual) - set(expected))
    require(not missing and not extra, f"{context} 缺少 {missing}，多出 {extra}")


def text(path):
    return path.read_text(encoding="utf-8")


def source_contract(directory):
    entry = text(directory / "index.html")
    standalone = (directory / "Spark Brain.html").read_bytes()
    embedded = re.search(r"\bconst rawFrame = ", standalone.decode("utf-8"))
    require(embedded, "Spark Brain.html 缺少原型组件 rawFrame")
    page, _ = JSON.raw_decode(embedded.string, embedded.end())
    # Mirror the local single-file packager so a stale bundle cannot vouch for edited sources.
    inlined = entry
    for pattern, tag in (
        (r'<script src="([A-Za-z]+\.js)"></script>', "script"),
        (r'<link rel="stylesheet" href="([A-Za-z]+\.css)">', "style"),
    ):
        inlined = re.sub(pattern, lambda m: f"<{tag}>\n{text(directory / m[1])}\n</{tag}>", inlined)
    inlined = (inlined.replace("new URLSearchParams(location.search)",
                              "new URLSearchParams('__SPARK_PARAMS__')")
                      .replace("location.protocol", "parent.location.protocol")
                      .replace("location.origin", "parent.location.origin"))
    require(page == inlined, "单文件原型的 rawFrame 与拆分源码不一致")

    scene_table = re.search(r"^window\.SPARK_SCENES\s*=\s*(\[.*\])\s*;\s*\Z",
                            text(directory / "scenes.js"), re.M | re.S)
    require(scene_table, "scenes.js 缺少场景表")
    scenes = {}
    for key, title, group, steps in JSON.decode(scene_table[1]):
        require(key not in scenes, f"scenes.js 场景键重复 {key}")
        scenes[key] = dict(key=key, title=title, group=group, steps=steps)
    require(len(scenes) == SCENE_COUNT, f"scenes.js 有 {len(scenes)} 个场景，应为 {SCENE_COUNT}")

    raw_metrics = re.search(r'<script type="application/json" id="mobile-layout">(.*?)</script>', entry, re.S)
    raw_dims = re.search(r"\bdims\s*=\s*\{([^}]+)\}", entry)
    require(raw_metrics and raw_dims, "index.html 缺少 mobile-layout 或 dims")
    dimensions = JSON.decode("{" + re.sub(r"\b([A-Za-z]+)\s*:", r'"\1":', raw_dims[1]) + "}")
    same_keys(dimensions, FORMS, "源码机型")
    return hashlib.sha256(standalone).hexdigest(), JSON.decode(raw_metrics[1]), dimensions, scenes


def inspector_payload(path):
    code = text(path).strip()
    prefix, separator = "const tokens=", ", encoded="
    require(code.startswith(prefix), f"{path} 缺少 tokens")
    tokens, end = JSON.raw_decode(code, len(prefix))
    require(code.startswith(separator, end), f"{path} 缺少 encoded")
    encoded, end = JSON.raw_decode(code, end + len(separator))
    require(code[end:] == ";", f"{path} 存在意外的尾部内容")
    same_keys(encoded, LABELS, "layouts.js 数据组")
    return tokens, encoded


def verify_tokens(tokens, source):
    sha, metrics, dimensions, _ = source
    same_keys(tokens, ("sourceSHA256", "unit", "layout", "devices", "colors"), "tokens.json")
    require(tokens["sourceSHA256"] == sha,
            f"源 SHA-256 不符，tokens={tokens['sourceSHA256']}，当前原型={sha}")
    require(tokens["unit"] == "logical point at default font size", "标注单位不符")
    require(tokens["layout"] == metrics, "tokens.layout 与源码 mobile-layout 不一致")
    same_keys(tokens["devices"], dimensions, "tokens.devices")
    for form, device in tokens["devices"].items():
        same_keys(device, tokens["devices"]["pad"], f"tokens.devices.{form}")
        require(device.get("canvas") == dimensions[form], f"tokens.devices.{form}.canvas 与源码不一致")
        sizes = {k: f"{metrics[metric][form]}px"
                 for k, metric in (("g", "inset"), ("side", "rail"), ("tools", "toolbar"))}
        sizes.update(touch=f"{metrics['minimumTouch']}px", drawer=f"{metrics['compactDrawerMax']}px",
                     dismiss=f"{metrics['compactDismissArea']}px")
        for key, value in sizes.items():
            require(device.get(key) == value, f"tokens.devices.{form}.{key} 应为 {value}")
    same_keys(tokens["colors"], MODES, "tokens.colors")
    light, dark = (tokens["colors"][mode] for mode in MODES)
    require(light and light != dark, "浅色或深色色值缺失，或两种配色相同")
    same_keys(dark, light, "深色配色")
    for mode, palette in tokens["colors"].items():
        for key, value in palette.items():
            require(re.fullmatch(r"#(?:[\da-f]{3,4}|[\da-f]{6}|[\da-f]{8})", value, re.I),
                    f"tokens.colors.{mode}.{key} 色值无效")


def string_map(value):
    return isinstance(value, dict) and bool(value) and all(isinstance(v, str) for v in value.values())


def verify_part(label, part, scenes):
    same_keys(part, ("styles", "scenes", "icons"), label)
    styles, frames, icons = part["styles"], part["scenes"], part["icons"]
    require(isinstance(styles, list) and styles and all(map(string_map, styles)), f"{label} 样式表无效")
    for code, svg in icons.items():
        require(isinstance(svg, str) and svg.startswith("<svg") and
                code == hashlib.sha256(svg.encode("utf-8")).hexdigest()[:16],
                f"{label} 图标 {code} 的 SVG 或哈希无效")
    same_keys(frames, scenes, f"{label} 场景")
    require(list(frames) == list(scenes), f"{label} 场景顺序与源码不一致")

    used_styles, used_icons = set(), set()
    total = 0
    for key, frame in frames.items():
        context = f"{label}/{key}"
        same_keys(frame, (*scenes[key], "issues", "rows"), context)
        require(all(frame[k] == v for k, v in scenes[key].items()), f"{context} 场景元数据与源码不一致")
        require(frame["issues"] == [], f"{context} 原型几何检查报告 {frame['issues']}")
        rows = frame["rows"]
        require(isinstance(rows, list) and rows, f"{context} 缺少元素行")
        for index, row in enumerate(rows):
            location = f"{context} 元素行 {index}"
            require(all(isinstance(row.get(k), str) for k in ("role", "name", "action")) and
                    bool(row["role"]), f"{location} 缺少 role、name 或 action")
            bounds, style, parent = (row.get(k) for k in ("bounds", "style", "parent"))
            require(isinstance(bounds, list) and len(bounds) == 4 and
                    all(type(v) in (int, float) and math.isfinite(v) for v in bounds) and
                    bounds[2] > 0 and bounds[3] > 0, f"{location} bounds 无效")
            require(type(style) is int and 0 <= style < len(styles), f"{location} style 越界")
            require(type(parent) is int and -1 <= parent < index, f"{location} parent 越界")
            used_styles.add(style)
            if "icon" in row:
                require(row["icon"] in icons, f"{location} 缺少图标 {row['icon']}")
                used_icons.add(row["icon"])
        total += len(rows)
    same_keys(used_styles, range(len(styles)), f"{label} 使用的样式索引")
    same_keys(used_icons, icons, f"{label} 使用的图标")
    return total


def read_artifacts(directory, source):
    tokens = JSON.decode(text(directory / "tokens.json"))
    inspector_tokens, encoded = inspector_payload(directory / "layouts.js")
    require(tokens == inspector_tokens, "tokens.json 与 layouts.js 的 tokens 不一致")
    verify_tokens(tokens, source)
    parts, counts = {}, {}
    with zipfile.ZipFile(directory / "layouts.zip") as archive:
        members = archive.namelist()
        require(len(set(members)) == len(members), "layouts.zip 存在重复条目")
        same_keys(members, ("tokens.json", *(f"{label}.json" for label in LABELS)), "layouts.zip 条目")
        require(tokens == JSON.decode(archive.read("tokens.json").decode("utf-8")),
                "tokens.json 与 ZIP 内的 tokens.json 不一致")
        for label in LABELS:
            packed = archive.read(f"{label}.json")
            try:
                inspector = gzip.decompress(base64.b64decode(encoded[label], validate=True))
            except (ValueError, OSError, EOFError, zlib.error) as error:
                raise ValueError(f"layouts.js 的 {label} 解码失败：{error}") from error
            require(packed == inspector, f"{label} 在 ZIP 和 layouts.js 中的布局数据不一致")
            parts[label] = JSON.decode(packed.decode("utf-8"))
            counts[label] = verify_part(label, parts[label], source[3])
    return tokens, parts, counts


def compare(candidate, reference):
    tokens, parts, _ = candidate
    baseline_tokens, baseline, _ = reference
    require(tokens == baseline_tokens, "候选与基准的设计参数不一致")
    for label in LABELS:
        expected = baseline[label]
        actual = parts[label]
        for key, frame in actual["scenes"].items():
            require(frame == expected["scenes"][key], f"候选与基准不一致：{label}/{key}")
        require(actual["styles"] == expected["styles"], f"候选与基准的样式表不一致：{label}")
        require(actual["icons"] == expected["icons"], f"候选与基准的图标表不一致：{label}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-dir", type=Path, default=HERE, help="待校验产物目录")
    parser.add_argument("--source-dir", type=Path, default=SOURCE, help="Brain 原型源码目录")
    parser.add_argument("--compare-to", type=Path, help="同一源码版本的基准产物目录")
    args = parser.parse_args()
    try:
        source = source_contract(args.source_dir)
        candidate = read_artifacts(args.data_dir, source)
        if args.compare_to is not None:
            compare(candidate, read_artifacts(args.compare_to, source))
        for label, count in candidate[2].items():
            print(f"{label}  {SCENE_COUNT} 场景  {count} 元素行")
        print(f"通过  {len(LABELS)} 套 / {len(LABELS) * SCENE_COUNT} 份场景标注")
        print(f"源 SHA-256  {source[0]}")
        if args.compare_to is not None:
            print(f"与基准数据一致  {args.compare_to}")
    except (OSError, ValueError, TypeError, AttributeError, KeyError, IndexError, OverflowError,
            zipfile.BadZipFile, zlib.error) as error:
        print(f"校验失败  {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
